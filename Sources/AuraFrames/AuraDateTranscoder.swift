import Foundation
import OpenAPIRuntime

/// Parses ISO 8601 timestamps with or without fractional seconds.
///
/// The app writes dates as `yyyy-MM-dd'T'HH:mm:ss.SSS'Z'` (`PushdModel.formatDateForJSON`), but the
/// runtime's default transcoder rejects fractional seconds, so one mismatched field would fail a whole
/// response. Encoding always includes milliseconds, matching the app.
struct AuraDateTranscoder: DateTranscoder {
    func encode(_ date: Date) throws -> String {
        date.formatted(Self.fractional)
    }

    func decode(_ string: String) throws -> Date {
        if let date = try? Self.fractional.parse(string) {
            return date
        }
        if let date = try? Self.whole.parse(string) {
            return date
        }
        throw DecodingError.dataCorrupted(
            .init(codingPath: [], debugDescription: "Expected an ISO 8601 date-time, got \(string)")
        )
    }

    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let whole = Date.ISO8601FormatStyle()
}
