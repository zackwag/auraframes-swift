import AuraFramesAPI
import CryptoKit
import Foundation
import HTTPTypes
import OpenAPIRuntime

extension AuraClient {
    /// Uploads a JPEG and registers it as an asset on the account, the way the app does: an S3 `PUT`
    /// with Cognito credentials, then `batchUpdateAssets`. Returns the new asset's ID.
    ///
    /// The asset isn't on a frame yet: add it with `api.selectFrameAssets`, sending the owner's `user_id`
    /// with the asset ID (the ID alone returns `200` and does nothing). Like the app's uploads, the S3
    /// object is publicly readable by its random key. Send an upright image: the orientation is sent as `1`.
    ///
    /// - Parameters:
    ///   - jpeg: The image bytes.
    ///   - localIdentifier: Your ID for the photo. Look the asset up by it later with `getAssetsForLocalIdentifiers`.
    ///   - width: Pixel width of `jpeg`.
    ///   - height: Pixel height of `jpeg`.
    ///   - takenAt: When the photo was taken; defaults to now.
    ///   - originalFileName: Shown in the app; optional.
    public func uploadPhoto(
        _ jpeg: Data,
        localIdentifier: String,
        width: Int,
        height: Int,
        takenAt: Date? = nil,
        originalFileName: String? = nil
    ) async throws -> String {
        let key = "\(UUID().uuidString.lowercased()).jpg"
        let md5 = Data(Insecure.MD5.hash(data: jpeg)).base64EncodedString()
        let bucket = serverURL == AuraClient.staging ? "pushd-staging-assets" : "images.senseapp.co"
        let credentials = try await cognito.current(transport: transport)
        try await S3.put(jpeg, bucket: bucket, key: key, contentMD5: md5, credentials: credentials, transport: transport)

        let now = Date()
        let asset = Components.Schemas.AssetUpload(
            localIdentifier: localIdentifier,
            fileName: key,
            md5Hash: md5,
            originalFileName: originalFileName,
            width: width,
            height: height,
            takenAt: takenAt ?? now,
            modifiedAt: now,
            selected: true,
            favorite: false,
            orientation: 1,
            uploadPriority: 0,
            isB2: false,
            isVideoB2: false
        )
        switch try await api.batchUpdateAssets(body: .json(.init(assets: [asset]))) {
        case .ok(let ok):
            let successes = try ok.body.json.successes ?? []
            guard let id = successes.first(where: { $0.localIdentifier == localIdentifier })?.id else {
                throw AuraError.uploadNotRegistered
            }
            return id
        case .default(let status, _):
            throw AuraError.unexpectedStatus(status)
        }
    }
}

/// Temporary AWS credentials from the app's unauthenticated Cognito identity pool, reused until close to expiry.
actor CognitoCredentials {
    struct Credentials: Sendable {
        let accessKey: String
        let secretKey: String
        let sessionToken: String
        let expiration: Date
    }

    static let identityPool = "us-east-1:b92826c0-8274-43db-abff-136977c13598"
    static let endpoint = URL(string: "https://cognito-identity.us-east-1.amazonaws.com")!

    private var identityID: String?
    private var cached: Credentials?

    func current(transport: any ClientTransport) async throws -> Credentials {
        if let cached, cached.expiration.timeIntervalSinceNow > 300 {
            return cached
        }
        // Reuse the identity so repeated refreshes don't mint a new one in Aura's pool each time.
        let identityID: String
        if let saved = self.identityID {
            identityID = saved
        } else {
            identityID = try await getID(transport: transport)
        }
        self.identityID = identityID
        let response: CredentialsResponse = try await call(
            "GetCredentialsForIdentity", ["IdentityId": identityID], transport: transport)
        let c = response.credentials
        let credentials = Credentials(
            accessKey: c.accessKeyID,
            secretKey: c.secretKey,
            sessionToken: c.sessionToken,
            expiration: Date(timeIntervalSince1970: c.expiration)
        )
        cached = credentials
        return credentials
    }

    private func getID(transport: any ClientTransport) async throws -> String {
        let response: IDResponse = try await call("GetId", ["IdentityPoolId": Self.identityPool], transport: transport)
        return response.identityID
    }

    private func call<T: Decodable>(_ target: String, _ body: [String: String], transport: any ClientTransport) async throws -> T {
        var request = HTTPRequest(method: .post, scheme: nil, authority: nil, path: "/")
        request.headerFields[.contentType] = "application/x-amz-json-1.1"
        request.headerFields[.amzTarget] = "AWSCognitoIdentityService.\(target)"
        let (response, responseBody) = try await transport.send(
            request,
            body: HTTPBody(try JSONEncoder().encode(body)),
            baseURL: Self.endpoint,
            operationID: "cognito.\(target)"
        )
        let data = try await collect(responseBody)
        guard response.status.code == 200 else {
            throw AuraError.storageFailed("Cognito \(target): HTTP \(response.status.code) \(awsErrorCode(data))")
        }
        return try JSONDecoder().decode(T.self, from: data)
    }
}

private struct IDResponse: Decodable {
    let identityID: String
    enum CodingKeys: String, CodingKey {
        case identityID = "IdentityId"
    }
}

private struct CredentialsResponse: Decodable {
    let credentials: CredentialsBody
    enum CodingKeys: String, CodingKey {
        case credentials = "Credentials"
    }
}

private struct CredentialsBody: Decodable {
    let accessKeyID: String
    let secretKey: String
    let sessionToken: String
    let expiration: Double
    enum CodingKeys: String, CodingKey {
        case accessKeyID = "AccessKeyId"
        case secretKey = "SecretKey"
        case sessionToken = "SessionToken"
        case expiration = "Expiration"
    }
}

// swiftlint:disable:next type_name
enum S3 {
    static let endpoint = URL(string: "https://s3.amazonaws.com")!
    static let allUsersRead = #"uri="http://acs.amazonaws.com/groups/global/AllUsers""#

    /// SigV4-signed path-style `PUT` (the bucket name has dots, so virtual-hosted style breaks TLS).
    static func put( // swiftlint:disable:this function_parameter_count
        _ body: Data,
        bucket: String,
        key: String,
        contentMD5: String,
        credentials: CognitoCredentials.Credentials,
        transport: any ClientTransport,
        now: Date = Date()
    ) async throws {
        let path = "/\(bucket)/\(key)"
        let payloadHash = hex(SHA256.hash(data: body))
        let headers = [
            "content-md5": contentMD5,
            "content-type": "image/jpeg",
            "host": "s3.amazonaws.com",
            "x-amz-content-sha256": payloadHash,
            "x-amz-date": amzDate(now),
            "x-amz-grant-read": allUsersRead,
            "x-amz-security-token": credentials.sessionToken,
        ]
        var request = HTTPRequest(method: .put, scheme: nil, authority: nil, path: path)
        for (name, value) in headers where name != "host" {
            request.headerFields[HTTPField.Name(name)!] = value
        }
        request.headerFields[.authorization] = SigV4.authorization(
            method: "PUT", path: path, headers: headers, payloadHash: payloadHash,
            accessKey: credentials.accessKey, secretKey: credentials.secretKey, amzDate: amzDate(now)
        )
        let (response, responseBody) = try await transport.send(
            request, body: HTTPBody(body), baseURL: endpoint, operationID: "s3.PutObject")
        guard response.status.code == 200 else {
            let data = try await collect(responseBody)
            throw AuraError.storageFailed("S3 PUT: HTTP \(response.status.code) \(awsErrorCode(data))")
        }
    }

    static func amzDate(_ date: Date) -> String {
        // ISO 8601 basic format (no dashes or colons), which ISO8601FormatStyle can't produce.
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withYear, .withMonth, .withDay, .withTime, .withTimeZone]
        return formatter.string(from: date)
    }
}

/// AWS Signature Version 4 for a request with no query string.
enum SigV4 {
    /// The `Authorization` header value. `headers` keys must be lowercase and include `host`.
    static func authorization( // swiftlint:disable:this function_parameter_count
        method: String,
        path: String,
        headers: [String: String],
        payloadHash: String,
        accessKey: String,
        secretKey: String,
        amzDate: String,
        region: String = "us-east-1",
        service: String = "s3"
    ) -> String {
        let datestamp = String(amzDate.prefix(8))
        let names = headers.keys.sorted()
        let signedHeaders = names.joined(separator: ";")
        let canonicalHeaders = names.map { "\($0):\(headers[$0]!.trimmingCharacters(in: .whitespaces))\n" }.joined()
        let canonical = [method, path, "", canonicalHeaders, signedHeaders, payloadHash].joined(separator: "\n")
        let scope = "\(datestamp)/\(region)/\(service)/aws4_request"
        let toSign = ["AWS4-HMAC-SHA256", amzDate, scope, hex(SHA256.hash(data: Data(canonical.utf8)))].joined(separator: "\n")
        var key = SymmetricKey(data: Data("AWS4\(secretKey)".utf8))
        for part in [datestamp, region, service, "aws4_request"] {
            key = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: Data(part.utf8), using: key)))
        }
        let signature = hex(HMAC<SHA256>.authenticationCode(for: Data(toSign.utf8), using: key))
        return "AWS4-HMAC-SHA256 Credential=\(accessKey)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)"
    }
}

private func collect(_ body: HTTPBody?) async throws -> Data {
    guard let body else {
        return Data()
    }
    return try await Data(collecting: body, upTo: 1 << 20)
}

private func hex(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
}

/// The AWS error code from a JSON (`__type`) or XML (`<Code>`) error body, or "" if there isn't one.
private func awsErrorCode(_ data: Data) -> String {
    if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let type = json["__type"] as? String {
        return type
    }
    guard let text = String(bytes: data, encoding: .utf8),
          let start = text.range(of: "<Code>"),
          let end = text.range(of: "</Code>", range: start.upperBound..<text.endIndex) else {
        return ""
    }
    return String(text[start.upperBound..<end.lowerBound])
}

extension HTTPField.Name {
    static let amzTarget = HTTPField.Name("X-Amz-Target")!
}
