import Foundation

/// The Claude models offered in Settings. IDs are exact API model IDs.
enum ClaudeModel: String, CaseIterable, Identifiable {
    case opus = "claude-opus-5-6"
    case sonnet = "claude-sonnet-5-6"
    case haiku = "claude-haiku-5-5"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .opus: return "Claude Opus 5.6 (best answers)"
        case .sonnet: return "Claude Sonnet 5.6 (balanced)"
        case .haiku: return "Claude Haiku 5.5 (fastest, cheapest)"
        }
    }

    /// Server-side refusal fallbacks are not offered for Haiku.
    var supportsFallbacks: Bool { self != .haiku }
}

enum ClaudeError: LocalizedError {
    case missingKey
    case http(Int, String)
    case refused
    case api(String)

    var errorDescription: String? {
        switch self {
        case .missingKey:
            return "No Claude API key. Open Settings (gear icon) and paste one."
        case .http(let code, let message):
            return "Claude API error \(code): \(message)"
        case .refused:
            return "Claude declined to answer this one."
        case .api(let message):
            return "Claude API error: \(message)"
        }
    }
}

/// Minimal streaming client for the Claude Messages API (raw HTTP; there is no official Swift SDK).
struct ClaudeClient {
    var apiKey: String
    var model: ClaudeModel

    /// Sends one request and calls `onText` with each piece of the answer as it streams in.
    func stream(
        system: String,
        user: String,
        effort: String,
        maxTokens: Int,
        onText: @escaping @MainActor (String) -> Void
    ) async throws {
        guard !apiKey.isEmpty else { throw ClaudeError.missingKey }

        var request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 300
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")

        var body: [String: Any] = [
            "model": model.rawValue,
            "max_tokens": maxTokens,
            "stream": true,
            "system": system,
            "output_config": ["effort": effort],
            "messages": [["role": "user", "content": user]],
        ]
        if model.supportsFallbacks {
            // If a safety classifier declines, the API re-runs the request on a fallback model.
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            body["fallbacks"] = "default"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (bytes, response) = try await URLSession.shared.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var raw = ""
            for try await line in bytes.lines { raw += line }
            throw ClaudeError.http(status, Self.errorMessage(from: raw))
        }

        for try await line in bytes.lines {
            guard line.hasPrefix("data:") else { continue }
            let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard let data = payload.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let type = event["type"] as? String
            else { continue }

            switch type {
            case "content_block_delta":
                if let delta = event["delta"] as? [String: Any],
                   delta["type"] as? String == "text_delta",
                   let text = delta["text"] as? String {
                    await onText(text)
                }
            case "message_delta":
                if let delta = event["delta"] as? [String: Any],
                   delta["stop_reason"] as? String == "refusal" {
                    throw ClaudeError.refused
                }
            case "error":
                let message = (event["error"] as? [String: Any])?["message"] as? String
                throw ClaudeError.api(message ?? "unknown error")
            default:
                continue
            }
        }
    }

    private static func errorMessage(from raw: String) -> String {
        if let data = raw.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = json["error"] as? [String: Any],
           let message = error["message"] as? String {
            return message
        }
        return raw.isEmpty ? "no details returned" : String(raw.prefix(300))
    }
}
