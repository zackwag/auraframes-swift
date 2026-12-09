"""Upload a file the way the Android app does (`a5a` / `d5a`), without the AWS SDK.

1. Cognito unauthenticated identity (`GetId` + `GetCredentialsForIdentity`) on the app's identity pool.
2. SigV4-signed path-style `PUT` to S3 with `Content-MD5` and an `AllUsers` read grant, as the app sends.

Credentials never leave this module except as request headers to AWS.
"""

from __future__ import annotations

import hashlib
import hmac
import json
from datetime import datetime, timezone
from urllib.parse import quote

import requests

REGION = "us-east-1"
IDENTITY_POOL_ID = "us-east-1:b92826c0-8274-43db-abff-136977c13598"
COGNITO_URL = f"https://cognito-identity.{REGION}.amazonaws.com/"
S3_HOST = "s3.amazonaws.com"
BUCKETS = {
    "https://api.pushd.com": "images.senseapp.co",
    "https://staging-api.pushd.com": "pushd-staging-assets",
}
ALL_USERS_READ = 'uri="http://acs.amazonaws.com/groups/global/AllUsers"'


class UploadError(Exception):
    """Carries an HTTP status and AWS error code only, never credentials or bodies."""


def bucket_for(base_url: str) -> str:
    try:
        return BUCKETS[base_url.rstrip("/")]
    except KeyError:
        raise UploadError(f"No known upload bucket for {base_url}") from None


def _aws_error_code(resp: requests.Response) -> str:
    try:
        return resp.json().get("__type", "")
    except ValueError:
        pass
    text = resp.text
    start, end = text.find("<Code>"), text.find("</Code>")
    return text[start + 6:end] if start >= 0 and end > start else ""


def cognito_credentials() -> dict[str, str]:
    def call(target: str, body: dict) -> dict:
        resp = requests.post(
            COGNITO_URL,
            data=json.dumps(body),
            headers={
                "Content-Type": "application/x-amz-json-1.1",
                "X-Amz-Target": f"AWSCognitoIdentityService.{target}",
            },
            timeout=30,
        )
        if not resp.ok:
            raise UploadError(f"Cognito {target}: HTTP {resp.status_code} {_aws_error_code(resp)}")
        return resp.json()

    identity_id = call("GetId", {"IdentityPoolId": IDENTITY_POOL_ID})["IdentityId"]
    creds = call("GetCredentialsForIdentity", {"IdentityId": identity_id})["Credentials"]
    return {"access_key": creds["AccessKeyId"], "secret_key": creds["SecretKey"], "token": creds["SessionToken"]}


def _hmac(key: bytes, msg: str) -> bytes:
    return hmac.new(key, msg.encode(), hashlib.sha256).digest()


def sigv4_authorization(method: str, path: str, headers: dict[str, str], payload_hash: str, *,
                        access_key: str, secret_key: str, amz_date: str, region: str = REGION, service: str = "s3") -> str:
    """`Authorization` header for an S3 request with no query string. `headers` keys must be lowercase."""
    datestamp = amz_date[:8]
    names = sorted(headers)
    signed_headers = ";".join(names)
    canonical = "\n".join([
        method,
        path,
        "",
        "".join(f"{n}:{headers[n].strip()}\n" for n in names),
        signed_headers,
        payload_hash,
    ])
    scope = f"{datestamp}/{region}/{service}/aws4_request"
    to_sign = "\n".join(["AWS4-HMAC-SHA256", amz_date, scope, hashlib.sha256(canonical.encode()).hexdigest()])
    key = _hmac(_hmac(_hmac(_hmac(("AWS4" + secret_key).encode(), datestamp), region), service), "aws4_request")
    signature = hmac.new(key, to_sign.encode(), hashlib.sha256).hexdigest()
    return f"AWS4-HMAC-SHA256 Credential={access_key}/{scope}, SignedHeaders={signed_headers}, Signature={signature}"


def put_object(bucket: str, key: str, body: bytes, creds: dict[str, str], *, content_md5: str,
               content_type: str = "image/jpeg") -> requests.Response:
    """SigV4 `PUT https://s3.amazonaws.com/<bucket>/<key>`. Path-style because the bucket name has dots."""
    amz_date = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    payload_hash = hashlib.sha256(body).hexdigest()
    path = quote(f"/{bucket}/{key}", safe="/")
    headers = {
        "content-md5": content_md5,
        "content-type": content_type,
        "host": S3_HOST,
        "x-amz-content-sha256": payload_hash,
        "x-amz-date": amz_date,
        "x-amz-grant-read": ALL_USERS_READ,
        "x-amz-security-token": creds["token"],
    }
    headers["Authorization"] = sigv4_authorization(
        "PUT", path, headers, payload_hash,
        access_key=creds["access_key"], secret_key=creds["secret_key"], amz_date=amz_date,
    )
    resp = requests.put(f"https://{S3_HOST}{path}", data=body, headers=headers, timeout=60)
    if resp.status_code != 200:
        raise UploadError(f"S3 PUT: HTTP {resp.status_code} {_aws_error_code(resp)}")
    return resp
