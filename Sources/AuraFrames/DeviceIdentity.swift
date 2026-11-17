import Foundation

/// The per-install IDs the Android app sends with every request.
///
/// Generate one with ``random()`` and persist it. Reusing the same identity makes repeated
/// sessions look like one client instead of a new device each time, and some lookups
/// (for example `getAssetForLocalIdentifier`) are scoped to the device that uploaded the asset.
public struct DeviceIdentity: Codable, Hashable, Sendable {
    /// Sent as `X-Device-Identifier`.
    public var deviceIdentifier: String
    /// Sent as `X-Client-Device-Id` and in the login body as `client_device_id`.
    public var clientDeviceId: String
    /// Sent in the login body as `identifier_for_vendor`.
    public var identifierForVendor: String

    public init(deviceIdentifier: String, clientDeviceId: String, identifierForVendor: String) {
        self.deviceIdentifier = deviceIdentifier
        self.clientDeviceId = clientDeviceId
        self.identifierForVendor = identifierForVendor
    }

    public static func random() -> DeviceIdentity {
        DeviceIdentity(
            deviceIdentifier: UUID().uuidString.lowercased(),
            clientDeviceId: UUID().uuidString.lowercased(),
            identifierForVendor: UUID().uuidString.lowercased()
        )
    }
}

/// An authenticated session: the `auth_token` and user `id` from `result.current_user` at login.
public struct AuraSession: Codable, Hashable, Sendable {
    public var token: String
    public var userId: String

    public init(token: String, userId: String) {
        self.token = token
        self.userId = userId
    }
}
