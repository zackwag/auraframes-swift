import Foundation
import HTTPTypes
import OpenAPIRuntime

/// A transport that records requests and answers from a queue of canned responses.
actor MockTransport: ClientTransport {
    struct Recorded: Sendable {
        let request: HTTPRequest
        let body: Data?
        let operationID: String
    }

    private var responses: [(status: Int, json: String)]
    private(set) var recorded: [Recorded] = []

    init(_ responses: [(status: Int, json: String)]) {
        self.responses = responses
    }

    func send(
        _ request: HTTPRequest,
        body: HTTPBody?,
        baseURL: URL,
        operationID: String
    ) async throws -> (HTTPResponse, HTTPBody?) {
        var data: Data?
        if let body {
            data = try await Data(collecting: body, upTo: 1 << 20)
        }
        recorded.append(Recorded(request: request, body: data, operationID: operationID))
        guard !responses.isEmpty else {
            throw MockError.noMoreResponses
        }
        let next = responses.removeFirst()
        var response = HTTPResponse(status: .init(code: next.status))
        response.headerFields[.contentType] = "application/json"
        return (response, HTTPBody(next.json))
    }

    enum MockError: Error {
        case noMoreResponses
    }
}
