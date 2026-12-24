import AsideCore
import Foundation

enum TransportError: LocalizedError {
    case missingKey
    case http(Int, String)

    var errorDescription: String? {
        switch self {
        case .missingKey:
            return "No Claude API key. Open Settings (gear icon) and paste one."
        case .http(let code, let message):
            return "Claude API error \(code): \(message)"
        }
    }
}

/// Sends requests to the Claude Messages API over HTTPS and streams the reply.
/// Raw HTTP, because there is no official Swift SDK. Request bodies and reply parsing
/// live in AsideCore, where they are tested.
struct URLSessionTransport: ClaudeTransport {
    func send(_ request: APIRequest, onEvent: @escaping @MainActor (StreamEvent) -> Void) async throws {
        guard let apiKey = Keychain.loadAPIKey() else { throw TransportError.missingKey }

        var http = URLRequest(url: URL(string: APIRequest.endpoint)!)
        http.httpMethod = "POST"
        http.timeoutInterval = 300
        http.setValue("application/json", forHTTPHeaderField: "Content-Type")
        http.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        http.setValue(APIRequest.apiVersion, forHTTPHeaderField: "anthropic-version")
        if !request.betas.isEmpty {
            http.setValue(request.betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta")
        }
        http.httpBody = try request.data()

        let (bytes, response) = try await URLSession.shared.bytes(for: http)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var raw = ""
            for try await line in bytes.lines { raw += line }
            throw TransportError.http(status, StreamParser.errorMessage(fromBody: raw))
        }

        for try await line in bytes.lines {
            if let event = StreamParser.parse(line: line) {
                await onEvent(event)
            }
        }
    }
}
