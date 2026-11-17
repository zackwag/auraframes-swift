import AuraFramesAPI
import Foundation
import OpenAPIRuntime
import Testing

@testable import AuraFrames

// Read-only smoke tests against the real API. Opt-in: they run only when AURA_EMAIL and
// AURA_PASSWORD are set, so CI skips them. AURA_FRAME_ID pins the frame; otherwise the first
// physical frame is used. Nothing here changes account state: notifications are listed
// without `mark_as_viewed`.
//
// Privacy: failures report the operation, HTTP status and decoding path only. Errors from
// swift-openapi-runtime (`ClientError`) describe the whole request, auth headers included,
// so they're never passed through as-is, and no response values are printed. Comparisons are
// evaluated into booleans before `#expect`, which would otherwise print both operands on failure.

// MARK: - Live context

enum LiveEnvironment {
    static var credentials: (email: String, password: String)? {
        let env = ProcessInfo.processInfo.environment
        guard let email = env["AURA_EMAIL"], !email.isEmpty, let password = env["AURA_PASSWORD"], !password.isEmpty else {
            return nil
        }
        return (email, password)
    }

    static var pinnedFrameId: String? {
        ProcessInfo.processInfo.environment["AURA_FRAME_ID"].flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Random device IDs kept at the package root (gitignored) so repeated runs look like one client.
    static func identity() throws -> DeviceIdentity {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appending(path: ".aura-swift-test-device.json")
        if let data = try? Data(contentsOf: file), let identity = try? JSONDecoder().decode(DeviceIdentity.self, from: data) {
            return identity
        }
        let identity = DeviceIdentity.random()
        try JSONEncoder().encode(identity).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        return identity
    }
}

/// One logged-in client shared by every live test.
actor LiveContext {
    static let shared = LiveContext()

    private var cached: (client: AuraClient, session: AuraSession)?

    func client() async throws -> (client: AuraClient, session: AuraSession) {
        if let cached {
            return cached
        }
        guard let credentials = LiveEnvironment.credentials else {
            throw LiveFailure("setup", "AURA_EMAIL/AURA_PASSWORD not set")
        }
        let client = AuraClient(identity: try LiveEnvironment.identity())
        let session: AuraSession
        do {
            session = try await client.login(email: credentials.email, password: credentials.password)
        } catch {
            throw LiveFailure("login", describe(error))
        }
        cached = (client, session)
        return (client, session)
    }
}

// MARK: - Sanitized calls

struct LiveFailure: Error, CustomStringConvertible {
    let description: String

    init(_ operation: String, _ detail: String) {
        description = "\(operation): \(detail)"
    }
}

/// Sends one request and extracts its `.ok` body. Non-200s and decoding failures become a
/// `LiveFailure` that names only the operation, the status and where decoding broke.
func call<Output, Body>(
    _ operation: String,
    _ send: () async throws -> Output,
    ok extract: (Output) throws -> Body
) async throws -> Body {
    let output: Output
    do {
        output = try await send()
    } catch {
        throw LiveFailure(operation, describe(error))
    }
    if let status = defaultStatus(of: output) {
        throw LiveFailure(operation, "HTTP \(status)")
    }
    do {
        return try extract(output)
    } catch {
        throw LiveFailure(operation, describe(error))
    }
}

/// The status code when a generated `Output` is its `.default(statusCode:_)` case.
func defaultStatus(of output: Any) -> Int? {
    guard let child = Mirror(reflecting: output).children.first, child.label == "default" else {
        return nil
    }
    return Mirror(reflecting: child.value).children.first?.value as? Int
}

func describe(_ error: any Error) -> String {
    switch error {
    case let error as ClientError:
        return describe(error.underlyingError)
    case let error as DecodingError:
        return describe(decoding: error)
    case let error as AuraError:
        return "\(error)"
    case let error as LiveFailure:
        return error.description
    default:
        return String(describing: type(of: error))
    }
}

private func describe(decoding error: DecodingError) -> String {
    func path(_ context: DecodingError.Context) -> String {
        let path = context.codingPath.map { key in key.intValue.map { "[\($0)]" } ?? ".\(key.stringValue)" }.joined()
        return path.isEmpty ? "$" : "$" + path
    }
    switch error {
    case .typeMismatch(let type, let context):
        return "type mismatch: expected \(type) at \(path(context))"
    case .valueNotFound(let type, let context):
        return "missing value: expected \(type) at \(path(context))"
    case .keyNotFound(let key, let context):
        return "missing key `\(key.stringValue)` at \(path(context))"
    case .dataCorrupted(let context):
        // The context's debugDescription can quote the offending value, so it's left out.
        return "unreadable value at \(path(context))"
    @unknown default:
        return "decoding error"
    }
}

// MARK: - Tests

@Suite(
    "Live API (read-only)",
    .serialized,
    .enabled(if: LiveEnvironment.credentials != nil, "Set AURA_EMAIL and AURA_PASSWORD to run")
)
struct LiveSmokeTests {
    private func frameId(_ client: AuraClient) async throws -> String {
        if let pinned = LiveEnvironment.pinnedFrameId {
            return pinned
        }
        let frames = try await call("listFrames", { try await client.api.listFrames() }) { try $0.ok.body.json.frames }
        let physical = frames.first { ($0.value2.frameType ?? "").isEmpty } ?? frames.first
        return try #require(physical?.value1.id, "account has no frames")
    }

    @Test("current user decodes and matches the session")
    func currentUser() async throws {
        let (client, session) = try await LiveContext.shared.client()
        let body = try await call("getCurrentUser", { try await client.api.getCurrentUser() }) { try $0.ok.body.json }
        let matches = body.result?.currentUser?.value1.value1.id == session.userId
        #expect(matches, "current_user.id differs from the login session's user id")
    }

    @Test("frames list decodes, with recent assets and shared albums")
    func listFrames() async throws {
        let (client, _) = try await LiveContext.shared.client()
        let query = Operations.ListFrames.Input.Query(includeRecentAssets: true, includeSharedAlbums: true)
        let frames = try await call("listFrames", { try await client.api.listFrames(query: query) }) { try $0.ok.body.json.frames }
        #expect(!frames.isEmpty, "account has no frames")
    }

    @Test("one frame decodes and its id round-trips")
    func getFrame() async throws {
        let (client, _) = try await LiveContext.shared.client()
        let id = try await frameId(client)
        let frame = try await call("getFrame", { try await client.api.getFrame(path: .init(frameId: id)) }) { try $0.ok.body.json.frame }
        let sameFrame = frame.value1.id == id
        #expect(sameFrame, "getFrame returned a different frame")
    }

    @Test("frame assets page and decode, and one asset fetches by id")
    func frameAssets() async throws {
        let (client, _) = try await LiveContext.shared.client()
        let id = try await frameId(client)
        var firstAssetId: String?
        var pages = 0
        do {
            for try await page in client.frameAssets(frameId: id, pageSize: 50) {
                firstAssetId = firstAssetId ?? page.assets?.first?.value1.id
                pages += 1
                if pages == 3 {
                    break
                }
            }
        } catch {
            throw LiveFailure("getFrameAssets", describe(error))
        }
        let assetId = try #require(firstAssetId, "frame has no assets")
        let asset = try await call("getAsset", { try await client.api.getAsset(path: .init(assetId: assetId)) }) { try $0.ok.body.json.asset }
        let sameAsset = asset?.value1.id == assetId
        #expect(sameAsset, "getAsset returned a different asset")
    }

    @Test("filtering by user follows the cursor past empty pages")
    func frameAssetsForUser() async throws {
        let (client, session) = try await LiveContext.shared.client()
        let id = try await frameId(client)
        var others = 0
        do {
            for try await page in client.frameAssets(frameId: id, filter: .all, userId: session.userId) {
                others += (page.assets ?? []).filter { $0.value1.userId != session.userId }.count
            }
        } catch {
            throw LiveFailure("getFrameAssets(user_id)", describe(error))
        }
        #expect(others == 0, "user_id filter returned other users' photos")
    }

    @Test("activity feed decodes")
    func activities() async throws {
        let (client, _) = try await LiveContext.shared.client()
        let id = try await frameId(client)
        let query = Operations.ListFrameActivities.Input.Query(eligiblePromo: "2022-12-14", limit: 10)
        _ = try await call("listFrameActivities", {
            try await client.api.listFrameActivities(path: .init(frameId: id), query: query)
        }) { try $0.ok.body.json.activities }
    }

    @Test("notifications decode without marking anything viewed")
    func notifications() async throws {
        let (client, _) = try await LiveContext.shared.client()
        let query = Operations.ListNotifications.Input.Query(excludeFrame: true, excludeActivity: true)
        _ = try await call("listNotifications", { try await client.api.listNotifications(query: query) }) { try $0.ok.body.json.notifications }
        _ = try await call("getUnviewedNotificationCounts", { try await client.api.getUnviewedNotificationCounts() }) {
            try $0.ok.body.json.inboxBadgeCount
        }
        _ = try await call("getNotificationSettings", { try await client.api.getNotificationSettings() }) { try $0.ok.body.json }
    }

    @Test("sources and member asset counts decode")
    func sourcesAndCounts() async throws {
        let (client, _) = try await LiveContext.shared.client()
        let id = try await frameId(client)
        _ = try await call("listSources", { try await client.api.listSources() }) { try $0.ok.body.json }
        _ = try await call("getFrameMemberAssetCounts", {
            try await client.api.getFrameMemberAssetCounts(path: .init(frameId: id))
        }) { try $0.ok.body.json }
    }
}
