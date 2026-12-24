import Foundation

/// The Claude models offered in Settings. Raw values are exact API model IDs.
public enum ClaudeModel: String, CaseIterable, Identifiable, Sendable {
    case opus = "claude-opus-5-6"
    case sonnet = "claude-sonnet-5-6"
    case haiku = "claude-haiku-5-5"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .opus: return "Claude Opus 5.6 (best)"
        case .sonnet: return "Claude Sonnet 5.6 (balanced)"
        case .haiku: return "Claude Haiku 5.5 (fastest, cheapest)"
        }
    }

    /// Server-side refusal fallbacks are not offered for Haiku.
    public var supportsFallbacks: Bool { self != .haiku }
}

/// A ready-to-send Messages API request: JSON body plus the beta headers it needs.
public struct APIRequest: @unchecked Sendable {
    public static let endpoint = "https://api.anthropic.com/v1/messages"
    public static let apiVersion = "2026-10-21"

    public var body: [String: Any]
    public var betas: [String]

    public func data() throws -> Data {
        try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }
}

/// Builds every request the app sends. Kept free of networking so the exact JSON can be tested.
public enum Requests {
    static func base(model: ClaudeModel, system: String, effort: String, maxTokens: Int, content: [[String: Any]]) -> APIRequest {
        var body: [String: Any] = [
            "model": model.rawValue,
            "max_tokens": maxTokens,
            "stream": true,
            "system": [["type": "text", "text": system]],
            "output_config": ["effort": effort],
            "messages": [["role": "user", "content": content]],
        ]
        var betas: [String] = []
        if model.supportsFallbacks {
            // If a safety classifier declines, the API re-runs the request on a fallback model.
            body["fallbacks"] = "default"
            betas.append("server-side-fallback-2026-07-01")
        }
        return APIRequest(body: body, betas: betas)
    }

    static func documentBlock(_ doc: TranscriptDocuments.Document) -> [String: Any] {
        var block: [String: Any] = [
            "type": "document",
            "source": [
                "type": "content",
                "content": doc.blocks.map { ["type": "text", "text": $0] },
            ],
            "title": doc.title,
            "context": doc.context,
            "citations": ["enabled": true],
        ]
        switch doc.cache {
        case .hour: block["cache_control"] = ["type": "ephemeral", "ttl": "1h"]
        case .short: block["cache_control"] = ["type": "ephemeral"]
        case nil: break
        }
        return block
    }

    /// A private question, answered from the call so far with citations to exact lines.
    public static func ask(
        model: ClaudeModel,
        documents: TranscriptDocuments,
        question: String,
        prior: [Exchange],
        now: Date,
        timeZone: TimeZone = .current
    ) -> APIRequest {
        var content = documents.documents.map(documentBlock)

        var text = ""
        if !documents.hasTranscript {
            text += "Nothing has been said on the call yet.\n\n"
        }
        text += "Current time: \(Clock.string(now, timeZone: timeZone))\n"
        let answered = prior.filter { !$0.answer.isEmpty }.suffix(6)
        if !answered.isEmpty {
            text += "\nEarlier private questions in this call:\n"
            text += answered.map { "Q: \($0.question)\nA: \($0.answer)" }.joined(separator: "\n\n")
            text += "\n"
        }
        text += "\nQuestion: \(question)"
        content.append(["type": "text", "text": text])

        return base(model: model, system: Prompts.ask, effort: "low", maxTokens: 4000, content: content)
    }

    /// One ledger pass over the new lines `range` (0-based, half-open).
    public static func ledger(
        model: ClaudeModel,
        ledger: Ledger,
        segments: [Segment],
        range: Range<Int>,
        brief: String,
        history: [String],
        timeZone: TimeZone = .current
    ) -> APIRequest {
        var content: [[String: Any]] = []

        // Stable for the whole call, so it goes first and is cached.
        var background = ""
        let trimmedBrief = brief.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBrief.isEmpty {
            background += "<brief>\n\(trimmedBrief)\n</brief>\n\n"
        }
        if !history.isEmpty {
            background += "<previous_calls>\n\(history.joined(separator: "\n"))\n</previous_calls>\n\n"
        }
        if !background.isEmpty {
            content.append([
                "type": "text",
                "text": background,
                "cache_control": ["type": "ephemeral"],
            ])
        }

        let contextStart = max(0, range.lowerBound - 6)
        var text = "<ledger_so_far>\n\(ledger.entries.isEmpty ? "(empty)" : ledger.promptText)\n</ledger_so_far>\n\n"
        if contextStart < range.lowerBound {
            text += "<already_processed_context>\n"
            text += segments[contextStart..<range.lowerBound]
                .map { TranscriptDocuments.line($0, timeZone: timeZone) }.joined(separator: "\n")
            text += "\n</already_processed_context>\n\n"
        }
        text += "<new_lines>\n"
        text += segments[range].map { TranscriptDocuments.line($0, timeZone: timeZone) }.joined(separator: "\n")
        text += "\n</new_lines>\n\nReturn what the new lines add to the ledger."
        content.append(["type": "text", "text": text])

        var request = base(model: model, system: Prompts.ledger, effort: "low", maxTokens: 4000, content: content)
        var config = request.body["output_config"] as? [String: Any] ?? [:]
        config["format"] = ["type": "json_schema", "schema": LedgerUpdate.schema]
        request.body["output_config"] = config
        return request
    }

    /// End-of-call notes.
    public static func notes(
        model: ClaudeModel,
        segments: [Segment],
        ledger: Ledger,
        timeZone: TimeZone = .current
    ) -> APIRequest {
        var text = "<transcript>\n"
        text += segments.map { TranscriptDocuments.line($0, timeZone: timeZone) }.joined(separator: "\n")
        text += "\n</transcript>\n\n"
        if !ledger.entries.isEmpty {
            text += "<ledger>\n\(ledger.promptText)\n</ledger>\n\n"
        }
        if !ledger.conflicts.isEmpty {
            text += "<conflicts>\n"
            text += ledger.conflicts.map {
                "L\($0.segment + 1) vs \($0.against.rawValue): earlier \"\($0.earlier)\"; now \"\($0.now)\". \($0.why)"
            }.joined(separator: "\n")
            text += "\n</conflicts>\n\n"
        }
        text += "Write the notes."
        return base(model: model, system: Prompts.notes, effort: "medium", maxTokens: 16000,
                    content: [["type": "text", "text": text]])
    }
}
