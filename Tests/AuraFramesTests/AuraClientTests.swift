import Foundation
import HTTPTypes
import Testing

@testable import AuraFrames

private let identity = DeviceIdentity(
    deviceIdentifier: "device-1",
    clientDeviceId: "client-1",
    identifierForVendor: "vendor-1"
)

private let loginOK = """
{"error": false, "result": {"current_user": {"id": "user-1", "auth_token": "token-1", "email": "a@example.com"}}}
"""

@Suite("AuraClient")
struct AuraClientTests {
    @Test("login stores the session and sends the app's identity")
    func loginStoresSession() async throws {
        let transport = MockTransport([(200, loginOK)])
        let client = AuraClient(identity: identity, transport: transport)

        let session = try await client.login(email: "a@example.com", password: "secret")

        #expect(session == AuraSession(token: "token-1", userId: "user-1"))
        #expect(await client.session == session)
        let request = try #require(await transport.recorded.first)
        #expect(request.request.path == "/v5/login.json")
        let body = try #require(request.body)
        let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["client_device_id"] as? String == "client-1")
        #expect(json["identifier_for_vendor"] as? String == "vendor-1")
        #expect(json["app_identifier"] as? String == "com.pushd.client")
        #expect((json["user"] as? [String: String])?["email"] == "a@example.com")
    }

    @Test("login maps 475 to wrongCredentials")
    func loginWrongPassword() async throws {
        let client = AuraClient(identity: identity, transport: MockTransport([(475, #"{"error": true}"#)]))
        await #expect(throws: AuraError.wrongCredentials) {
            try await client.login(email: "a@example.com", password: "nope")
        }
        #expect(await client.session == nil)
    }

    @Test("login without a token in current_user is an error")
    func loginMissingToken() async throws {
        let body = #"{"result": {"current_user": {"id": "user-1"}}}"#
        let client = AuraClient(identity: identity, transport: MockTransport([(200, body)]))
        await #expect(throws: AuraError.missingSession) {
            try await client.login(email: "a@example.com", password: "secret")
        }
    }

    @Test("every request carries device headers; auth headers once logged in")
    func headers() async throws {
        let transport = MockTransport([(200, loginOK), (200, #"{"frames": []}"#)])
        let client = AuraClient(identity: identity, transport: transport)

        try await client.login(email: "a@example.com", password: "secret")
        _ = try await client.api.listFrames()

        let requests = await transport.recorded.map(\.request)
        #expect(requests.count == 2)
        for request in requests {
            #expect(request.headerFields[.userAgent] == "Aura/4.7.4570 (Android 34; Client)")
            #expect(request.headerFields[.auraDeviceIdentifier] == "device-1")
            #expect(request.headerFields[.auraClientDeviceId] == "client-1")
            #expect(request.headerFields[.auraRequestId] != nil)
        }
        #expect(requests[0].headerFields[.auraTokenAuth] == nil)
        #expect(requests[1].headerFields[.auraTokenAuth] == "token-1")
        #expect(requests[1].headerFields[.auraUserId] == "user-1")
    }

    @Test("deleteAsset sends DELETE to the asset path")
    func deleteAsset() async throws {
        let transport = MockTransport([(200, "{}")])
        let client = AuraClient(identity: identity, session: AuraSession(token: "t", userId: "u"), transport: transport)
        let output = try await client.api.deleteAsset(path: .init(assetId: "asset-1"))
        _ = try output.ok
        let request = try #require(await transport.recorded.first?.request)
        #expect(request.method == .delete)
        #expect(request.path == "/v5/assets/asset-1.json")
    }

    @Test("a saved session is used without logging in")
    func savedSession() async throws {
        let transport = MockTransport([(200, #"{"frames": []}"#)])
        let client = AuraClient(identity: identity, session: AuraSession(token: "saved", userId: "user-9"), transport: transport)
        _ = try await client.api.listFrames()
        let request = try #require(await transport.recorded.first?.request)
        #expect(request.headerFields[.auraTokenAuth] == "saved")
        #expect(request.headerFields[.auraUserId] == "user-9")
    }
}

@Suite("FrameAssetPages")
struct FrameAssetPagesTests {
    @Test("skips empty pages that still carry a cursor, then stops when the cursor ends")
    func skipsEmptyPages() async throws {
        let transport = MockTransport([
            (200, #"{"assets": [], "next_page_cursor": "c1"}"#),
            (200, #"{"assets": [], "next_page_cursor": "c2"}"#),
            (200, #"{"assets": [{"id": "a1"}, {"id": "a2"}], "asset_settings": [], "next_page_cursor": "c3"}"#),
            (200, #"{"assets": [{"id": "a3"}], "next_page_cursor": null}"#),
        ])
        let client = AuraClient(identity: identity, session: AuraSession(token: "t", userId: "u"), transport: transport)

        var ids: [String] = []
        for try await page in client.frameAssets(frameId: "frame-1", filter: .selected, userId: "u") {
            ids += (page.assets ?? []).compactMap { $0.value1.id }
        }

        #expect(ids == ["a1", "a2", "a3"])
        let queries = await transport.recorded.map { $0.request.path ?? "" }
        #expect(queries.count == 4)
        #expect(queries[0].contains("filter=selected"))
        #expect(queries[0].contains("user_id=u"))
        #expect(!queries[0].contains("cursor="))
        #expect(queries[1].contains("cursor=c1"))
        #expect(queries[3].contains("cursor=c3"))
    }

    @Test("an empty frame yields no pages")
    func emptyFrame() async throws {
        let transport = MockTransport([(200, #"{"assets": []}"#)])
        let client = AuraClient(identity: identity, transport: transport)
        var count = 0
        for try await _ in client.frameAssets(frameId: "frame-1") {
            count += 1
        }
        #expect(count == 0)
    }
}

@Suite("AuraDateTranscoder")
struct AuraDateTranscoderTests {
    @Test("parses with and without fractional seconds, encodes milliseconds")
    func roundTrip() throws {
        let transcoder = AuraDateTranscoder()
        let withMillis = try transcoder.decode("2026-11-17T08:31:05.123Z")
        let without = try transcoder.decode("2026-11-17T08:31:05Z")
        #expect(abs(withMillis.timeIntervalSince(without) - 0.123) < 0.001)
        #expect(try transcoder.encode(without) == "2026-11-17T08:31:05.000Z")
        #expect(throws: DecodingError.self) { try transcoder.decode("17 Nov 2026") }
    }
}
