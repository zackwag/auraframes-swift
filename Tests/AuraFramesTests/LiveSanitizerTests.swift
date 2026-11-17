import Foundation
import Testing

@testable import AuraFrames

/// The live suite's error reporting must never leak the session token or response values.
@Suite("Live error sanitizer")
struct LiveSanitizerTests {
    private let session = AuraSession(token: "SECRET-TOKEN-123", userId: "user-1")
    private let identity = DeviceIdentity(deviceIdentifier: "d", clientDeviceId: "c", identifierForVendor: "v")

    @Test("a decoding failure names the path, not the token or the value")
    func decodingFailure() async throws {
        let body = #"{"frames": [{"id": "frame-1", "name": 42, "secret_value": "PRIVATE-VALUE"}]}"#
        let client = AuraClient(identity: identity, session: session, transport: MockTransport([(200, body)]))
        let failure = await #expect(throws: LiveFailure.self) {
            _ = try await call("listFrames", { try await client.api.listFrames() }) { try $0.ok.body.json.frames }
        }
        let message = try #require(failure).description
        #expect(message.hasPrefix("listFrames: "))
        #expect(message.contains("frames"))
        #expect(!message.contains("SECRET-TOKEN-123"))
        #expect(!message.contains("PRIVATE-VALUE"))
    }

    @Test("a non-200 reports only the status")
    func unexpectedStatus() async throws {
        let body = #"{"message": "PRIVATE-VALUE", "error": true}"#
        let client = AuraClient(identity: identity, session: session, transport: MockTransport([(500, body)]))
        let failure = await #expect(throws: LiveFailure.self) {
            _ = try await call("listFrames", { try await client.api.listFrames() }) { try $0.ok.body.json.frames }
        }
        #expect(try #require(failure).description == "listFrames: HTTP 500")
    }
}
