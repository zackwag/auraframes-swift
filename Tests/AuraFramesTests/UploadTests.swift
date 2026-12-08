import Foundation
import HTTPTypes
import Testing

@testable import AuraFrames

@Suite("Upload")
struct UploadTests {
    @Test("SigV4 matches AWS's published GET Object example")
    func sigV4() {
        // https://docs.aws.amazon.com/AmazonS3/latest/API/sig-v4-header-based-auth.html
        let empty = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        let auth = SigV4.authorization(
            method: "GET",
            path: "/test.txt",
            headers: [
                "host": "examplebucket.s3.amazonaws.com",
                "range": "bytes=0-9",
                "x-amz-content-sha256": empty,
                "x-amz-date": "20130524T000000Z",
            ],
            payloadHash: empty,
            accessKey: "AKIAIOSFODNN7EXAMPLE",
            secretKey: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            amzDate: "20130524T000000Z"
        )
        #expect(auth == "AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, "
            + "SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, "
            + "Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41")
    }

    @Test("x-amz-date is UTC basic format")
    func amzDate() {
        #expect(S3.amzDate(Date(timeIntervalSince1970: 1_369_353_600)) == "20130524T000000Z")
    }

    @Test("uploadPhoto gets Cognito credentials, PUTs to S3, registers the asset and returns its ID")
    func uploadFlow() async throws {
        let expiry = Date().addingTimeInterval(3600).timeIntervalSince1970
        let transport = MockTransport([
            (200, #"{"IdentityId": "us-east-1:id-1"}"#),
            (200, #"{"Credentials": {"AccessKeyId": "AK", "SecretKey": "SK", "SessionToken": "ST", "Expiration": \#(expiry)}}"#),
            (200, ""),
            (200, #"{"successes": [{"id": "asset-1", "local_identifier": "photo-1"}], "ids": ["asset-1"]}"#),
            // Second upload: cached credentials, so straight to S3.
            (200, ""),
            (200, #"{"successes": [{"id": "asset-2", "local_identifier": "photo-2"}]}"#),
        ])
        let client = AuraClient(
            identity: .random(), session: AuraSession(token: "t", userId: "u"), transport: transport)
        let jpeg = Data("not really a jpeg".utf8)

        let id = try await client.uploadPhoto(jpeg, localIdentifier: "photo-1", width: 4, height: 3)
        #expect(id == "asset-1")
        #expect(try await client.uploadPhoto(jpeg, localIdentifier: "photo-2", width: 4, height: 3) == "asset-2")

        let recorded = await transport.recorded
        #expect(recorded.map(\.operationID) == [
            "cognito.GetId", "cognito.GetCredentialsForIdentity", "s3.PutObject", "batchUpdateAssets",
            "s3.PutObject", "batchUpdateAssets",
        ])

        let put = recorded[2]
        #expect(put.request.method == .put)
        let path = try #require(put.request.path)
        #expect(path.hasPrefix("/images.senseapp.co/") && path.hasSuffix(".jpg"))
        #expect(put.body == jpeg)
        #expect(put.request.headerFields[HTTPField.Name("x-amz-security-token")!] == "ST")
        #expect(put.request.headerFields[HTTPField.Name("x-amz-grant-read")!] == S3.allUsersRead)
        let auth = try #require(put.request.headerFields[.authorization])
        #expect(auth.hasPrefix("AWS4-HMAC-SHA256 Credential=AK/"))
        // The request doesn't set Host; the transport adds it, and it must match the signed value.
        #expect(auth.contains("SignedHeaders=content-md5;content-type;host;"))

        let register = try #require(recorded[3].body)
        let json = try #require(try JSONSerialization.jsonObject(with: register) as? [String: Any])
        let asset = try #require((json["assets"] as? [[String: Any]])?.first)
        let key = String(path.dropFirst("/images.senseapp.co/".count))
        #expect(asset["file_name"] as? String == key)
        #expect(asset["local_identifier"] as? String == "photo-1")
        #expect(asset["md5_hash"] as? String == put.request.headerFields[HTTPField.Name("content-md5")!])
        #expect(asset["width"] as? Int == 4)
        #expect(asset["selected"] as? Bool == true)
    }

    @Test("an S3 rejection reports the AWS error code")
    func s3Failure() async throws {
        let expiry = Date().addingTimeInterval(3600).timeIntervalSince1970
        let transport = MockTransport([
            (200, #"{"IdentityId": "id"}"#),
            (200, #"{"Credentials": {"AccessKeyId": "AK", "SecretKey": "SK", "SessionToken": "ST", "Expiration": \#(expiry)}}"#),
            (403, "<Error><Code>AccessDenied</Code></Error>"),
        ])
        let client = AuraClient(identity: .random(), transport: transport)
        await #expect(throws: AuraError.storageFailed("S3 PUT: HTTP 403 AccessDenied")) {
            try await client.uploadPhoto(Data([1]), localIdentifier: "p", width: 1, height: 1)
        }
    }

    @Test("a batch_update without a matching success is an error")
    func notRegistered() async throws {
        let expiry = Date().addingTimeInterval(3600).timeIntervalSince1970
        let transport = MockTransport([
            (200, #"{"IdentityId": "id"}"#),
            (200, #"{"Credentials": {"AccessKeyId": "AK", "SecretKey": "SK", "SessionToken": "ST", "Expiration": \#(expiry)}}"#),
            (200, ""),
            (200, #"{"successes": []}"#),
        ])
        let client = AuraClient(identity: .random(), transport: transport)
        await #expect(throws: AuraError.uploadNotRegistered) {
            try await client.uploadPhoto(Data([1]), localIdentifier: "p", width: 1, height: 1)
        }
    }
}
