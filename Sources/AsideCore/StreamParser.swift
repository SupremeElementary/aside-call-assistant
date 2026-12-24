import Foundation

/// One meaningful event from the Messages API response stream.
public enum StreamEvent: Equatable, Sendable {
    case text(String)
    /// A citation into a custom-content document: which document, which blocks (half-open), and the exact words.
    case citation(documentIndex: Int, startBlock: Int, endBlock: Int, quote: String)
    case stop(reason: String)
    case error(String)
}

/// Parses the server-sent-event lines of a streaming Messages API response.
public enum StreamParser {
    /// Feed one line of the HTTP response; returns the event it carries, if any.
    public static func parse(line: String) -> StreamEvent? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        guard let data = payload.data(using: .utf8),
              let event = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = event["type"] as? String
        else { return nil }

        switch type {
        case "content_block_delta":
            guard let delta = event["delta"] as? [String: Any],
                  let deltaType = delta["type"] as? String
            else { return nil }
            if deltaType == "text_delta", let text = delta["text"] as? String {
                return .text(text)
            }
            if deltaType == "citations_delta",
               let citation = delta["citation"] as? [String: Any],
               citation["type"] as? String == "content_block_location",
               let doc = citation["document_index"] as? Int,
               let start = citation["start_block_index"] as? Int,
               let end = citation["end_block_index"] as? Int {
                return .citation(
                    documentIndex: doc,
                    startBlock: start,
                    endBlock: end,
                    quote: citation["cited_text"] as? String ?? ""
                )
            }
            return nil
        case "message_delta":
            if let delta = event["delta"] as? [String: Any],
               let reason = delta["stop_reason"] as? String {
                return .stop(reason: reason)
            }
            return nil
        case "error":
            let message = (event["error"] as? [String: Any])?["message"] as? String
            return .error(message ?? "unknown error")
        default:
            return nil
        }
    }

    /// Pulls the human-readable message out of a non-200 response body.
    public static func errorMessage(fromBody raw: String) -> String {
        if let data = raw.data(using: .utf8),
           let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let error = json["error"] as? [String: Any],
           let message = error["message"] as? String {
            return message
        }
        return raw.isEmpty ? "no details returned" : String(raw.prefix(300))
    }
}

/// Collects the receipts for one answer, dropping repeats of the same lines.
public struct ReceiptCollector: Sendable {
    public private(set) var receipts: [Receipt] = []

    public init() {}

    public mutating func add(_ event: StreamEvent, documents: TranscriptDocuments) {
        guard case .citation(let doc, let start, let end, let quote) = event,
              let source = documents.resolve(documentIndex: doc, startBlock: start, endBlock: end)
        else { return }
        let cleaned = quote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !receipts.contains(where: { $0.source == source && $0.quote == cleaned }) else { return }
        receipts.append(Receipt(id: receipts.count, source: source, quote: cleaned))
    }
}
