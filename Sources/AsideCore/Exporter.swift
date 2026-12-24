import Foundation

/// Writes a finished call as one Markdown file. Audio is never part of it.
public enum Exporter {
    public static func markdown(
        counterpart: String,
        startedAt: Date,
        notes: String,
        ledger: Ledger,
        exchanges: [Exchange],
        segments: [Segment],
        timeZone: TimeZone = .current
    ) -> String {
        let title = counterpart.trimmingCharacters(in: .whitespacesAndNewlines)
        var text = "# Call\(title.isEmpty ? "" : " with \(title)"), \(Clock.fileStamp(startedAt, timeZone: timeZone))\n"

        text += "\n## Notes\n\n\(notes.isEmpty ? "(no notes were written)" : notes)\n"

        if !ledger.conflicts.isEmpty {
            text += "\n## Conflicts\n\n"
            for c in ledger.conflicts {
                text += "- **Line \(c.segment + 1), \(Clock.string(c.time, timeZone: timeZone)), against \(c.against.label.lowercased()).** "
                text += "Earlier: \(c.earlier) Now: \(c.now) \(c.why)\n"
            }
        }

        if !ledger.entries.isEmpty {
            text += "\n## Ledger\n"
            for kind in LedgerEntry.Kind.allCases {
                let items = ledger.entries.filter { $0.kind == kind }
                guard !items.isEmpty else { continue }
                text += "\n### \(kind.label)\n\n"
                for e in items {
                    text += "- \(e.statement) (\(e.speaker.rawValue), line \(e.segment + 1), \(Clock.string(e.time, timeZone: timeZone)))\n"
                }
            }
        }

        let asked = exchanges.filter { !$0.answer.isEmpty }
        if !asked.isEmpty {
            text += "\n## Questions I asked privately\n"
            for x in asked {
                text += "\n**\(x.question)**\n\n\(x.answer)\n"
                for r in x.receipts {
                    text += "\n> \(r.quote.replacingOccurrences(of: "\n", with: " ")) (\(describe(r.source)))\n"
                }
            }
        }

        text += "\n## Transcript\n\n"
        text += segments.map {
            "\($0.id + 1). **\($0.speaker.rawValue)** (\(Clock.string($0.time, timeZone: timeZone))): \($0.text)"
        }.joined(separator: "\n")
        text += "\n"
        return text
    }

    public static func describe(_ source: ReceiptSource) -> String {
        switch source {
        case .transcript(let ids):
            guard let first = ids.first, let last = ids.last else { return "transcript" }
            return first == last ? "line \(first + 1)" : "lines \(first + 1) to \(last + 1)"
        case .brief: return "your brief"
        case .history: return "a previous call"
        case .live: return "said just now"
        case .knowledge(let title): return title
        }
    }
}
