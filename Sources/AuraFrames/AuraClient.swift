import AuraFramesAPI
import Foundation
import OpenAPIRuntime
import OpenAPIURLSession

/// Errors raised by the hand-written layer. Errors from generated operations surface as their own
/// `Output` cases (for example `.badRequest` or `.undocumented`), so check those on ``AuraClient/api``.
public enum AuraError: Error, Equatable, Sendable {
    /// Login returned `475`: the email or password is wrong.
    case wrongCredentials
    /// Cognito or S3 refused part of an upload. Carries the step, HTTP status and AWS error code, never credentials.
    case storageFailed(String)
    /// `batchUpdateAssets` answered but had no `successes` entry for the uploaded photo.
    case uploadNotRegistered
    /// Login succeeded but `result.current_user` had no `auth_token` or `id`.
    case missingSession
    /// The server answered with a status the spec doesn't describe for this call.
    case unexpectedStatus(Int)
}

/// Unofficial client for the Aura Frames API.
///
/// Every operation in the spec is on ``api``. This type adds the parts the spec can't express:
/// logging in, sending the app's device and auth headers, and paging through results.
public struct AuraClient: Sendable {
    public static let production = URL(string: "https://api.pushd.com")!
    public static let staging = URL(string: "https://staging-api.pushd.com")!

    /// The generated client, with Aura's headers applied to every call.
    public let api: Client
    public let identity: DeviceIdentity
    let serverURL: URL
    let transport: any ClientTransport
    let cognito = CognitoCredentials()
    private let sessions: SessionStore
    private let locale: String

    /// - Parameters:
    ///   - serverURL: ``production`` or ``staging``.
    ///   - identity: Persist this between launches; see ``DeviceIdentity``.
    ///   - session: A saved session, to skip ``login(email:password:)``.
    ///   - locale: Sent as `Accept-Language` and in the login body.
    ///   - transport: Defaults to `URLSession`; inject one for tests.
    public init(
        serverURL: URL = AuraClient.production,
        identity: DeviceIdentity,
        session: AuraSession? = nil,
        locale: String = "en-US",
        transport: any ClientTransport = URLSessionTransport()
    ) {
        let sessions = SessionStore(session)
        self.identity = identity
        self.serverURL = serverURL
        self.transport = transport
        self.sessions = sessions
        self.locale = locale
        self.api = Client(
            serverURL: serverURL,
            configuration: Configuration(dateTranscoder: AuraDateTranscoder()),
            transport: transport,
            middlewares: [AuraHeadersMiddleware(identity: identity, sessions: sessions, locale: locale)]
        )
    }

    /// The current session, if logged in.
    public var session: AuraSession? {
        get async { await sessions.session }
    }

    /// Log in and keep the session for later calls. Persist the returned session to skip this next time.
    @discardableResult
    public func login(email: String, password: String) async throws -> AuraSession {
        let body = Components.Schemas.LoginRequest(
            value1: .init(
                appIdentifier: "com.pushd.client",
                identifierForVendor: identity.identifierForVendor,
                clientDeviceId: identity.clientDeviceId
            ),
            value2: .init(user: .init(email: email, password: password), locale: locale)
        )
        switch try await api.login(body: .json(body)) {
        case .ok(let ok):
            let user = try ok.body.json.result.currentUser.value1
            guard let token = user.value2.authToken, let userId = user.value1.id else {
                throw AuraError.missingSession
            }
            let session = AuraSession(token: token, userId: userId)
            await sessions.set(session)
            return session
        case .code475:
            throw AuraError.wrongCredentials
        case .badRequest:
            throw AuraError.unexpectedStatus(400)
        case .default(let status, _):
            throw AuraError.unexpectedStatus(status)
        }
    }

    /// Forget the session locally. Call `api.logout` first to end it on the server.
    public func clearSession() async {
        await sessions.set(nil)
    }
}
