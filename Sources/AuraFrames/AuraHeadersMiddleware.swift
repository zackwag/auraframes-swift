import Foundation
import HTTPTypes
import OpenAPIRuntime

/// Holds the current session so the middleware can read it and ``AuraClient/login(email:password:)`` can set it.
actor SessionStore {
    private(set) var session: AuraSession?

    init(_ session: AuraSession?) {
        self.session = session
    }

    func set(_ session: AuraSession?) {
        self.session = session
    }
}

/// Adds the headers the Android app's `CommonHeaderInterceptor` and `AuthInterceptor` send.
///
/// The server rejects requests without `X-Token-Auth` and `X-User-Id` with `400` (not `401`), and
/// ignores the legacy `auth_token` query parameter on its own, so headers are the only auth used here.
struct AuraHeadersMiddleware: ClientMiddleware {
    static let appVersion = "4.7.4570"

    let identity: DeviceIdentity
    let sessions: SessionStore
    let locale: String

    func intercept(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String,
        next: @Sendable (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var request = request
        request.headerFields[.userAgent] = "Aura/\(Self.appVersion) (Android 34; Client)"
        request.headerFields[.acceptLanguage] = locale
        request.headerFields[.auraDeviceIdentifier] = identity.deviceIdentifier
        request.headerFields[.auraClientDeviceId] = identity.clientDeviceId
        request.headerFields[.auraRequestId] = UUID().uuidString.lowercased()
        if let session = await sessions.session {
            request.headerFields[.auraTokenAuth] = session.token
            request.headerFields[.auraUserId] = session.userId
        }
        return try await next(request, body, baseURL)
    }
}

extension HTTPField.Name {
    // Force-unwrapping is safe: these are valid, constant header names.
    static let auraDeviceIdentifier = HTTPField.Name("X-Device-Identifier")!
    static let auraClientDeviceId = HTTPField.Name("X-Client-Device-Id")!
    static let auraRequestId = HTTPField.Name("X-Request-Id")!
    static let auraTokenAuth = HTTPField.Name("X-Token-Auth")!
    static let auraUserId = HTTPField.Name("X-User-Id")!
}
