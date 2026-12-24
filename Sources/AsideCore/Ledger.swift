import Foundation

/// The ledger is the running record of the hard facts of a call: every number, date,
/// commitment, ask, decision and notable claim, each tied to the line where it was said.
/// It also records conflicts: places where something said contradicts an earlier line,
/// a previous call, or the user's prep brief.
public struct LedgerEntry: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case number, date, commitment, ask, decision, claim

        public var label: String {
            switch self {
            case .number: return "Numbers"
            case .date: return "Dates"
            case .commitment: return "Commitments"
            case .ask: return "Asks"
            case .decision: return "Decisions"
            case .claim: return "Claims"
            }
        }
    }

    public let id: Int
    public let kind: Kind
    public let speaker: Speaker
    public let statement: String
    /// Segment id (0-based) of the line this came from.
    public let segment: Int
    public let time: Date
}

public struct Conflict: Identifiable, Codable, Equatable, Sendable {
    public enum Against: String, Codable, Sendable {
        case earlierInCall = "earlier_in_call"
        case previousCall = "previous_call"
        case brief

        public var label: String {
            switch self {
            case .earlierInCall: return "Earlier in this call"
            case .previousCall: return "A previous call"
            case .brief: return "Your brief"
            }
        }
    }

    public let id: Int
    /// Segment id (0-based) of the new line that conflicts.
    public let segment: Int
    public let against: Against
    public let earlier: String
    public let now: String
    public let why: String
    public let time: Date
}

/// What the ledger model returns for one batch of new lines. Line numbers are 1-based,
/// matching the "L12" labels in the prompt.
public struct LedgerUpdate: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let kind: LedgerEntry.Kind
        public let speaker: Speaker
        public let statement: String
        public let line: Int
    }

    public struct Clash: Codable, Equatable, Sendable {
        public let line: Int
        public let against: Conflict.Against
        public let earlier: String
        public let now: String
        public let why: String
    }

    public let entries: [Entry]
    public let conflicts: [Clash]

    /// The JSON schema sent to the API so the reply is guaranteed to parse.
    public static var schema: [String: Any] {
        [
            "type": "object",
            "additionalProperties": false,
            "required": ["entries", "conflicts"],
            "properties": [
                "entries": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "required": ["kind", "speaker", "statement", "line"],
                        "properties": [
                            "kind": ["type": "string", "enum": LedgerEntry.Kind.allCases.map(\.rawValue)],
                            "speaker": ["type": "string", "enum": Speaker.allCases.map(\.rawValue)],
                            "statement": ["type": "string"],
                            "line": ["type": "integer"],
                        ],
                    ],
                ],
                "conflicts": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "required": ["line", "against", "earlier", "now", "why"],
                        "properties": [
                            "line": ["type": "integer"],
                            "against": ["type": "string", "enum": ["earlier_in_call", "previous_call", "brief"]],
                            "earlier": ["type": "string"],
                            "now": ["type": "string"],
                            "why": ["type": "string"],
                        ],
                    ],
                ],
            ],
        ]
    }

    public static func decode(_ json: String) throws -> LedgerUpdate {
        try JSONDecoder().decode(LedgerUpdate.self, from: Data(json.utf8))
    }
}

public struct Ledger: Codable, Equatable, Sendable {
    public private(set) var entries: [LedgerEntry] = []
    public private(set) var conflicts: [Conflict] = []
    /// Number of transcript lines already examined.
    public private(set) var processedCount = 0

    public init() {}

    /// Applies one model update covering segments `range` (0-based, half-open).
    /// Anything pointing at a line outside the batch is dropped, since the model was only
    /// asked about those lines and a stray line number would attach a fact to the wrong words.
    /// Returns the conflicts that were added, for alerting.
    @discardableResult
    public mutating func apply(_ update: LedgerUpdate, range: Range<Int>, segments: [Segment]) -> [Conflict] {
        for item in update.entries {
            let segment = item.line - 1
            let statement = item.statement.trimmingCharacters(in: .whitespacesAndNewlines)
            guard range.contains(segment), segments.indices.contains(segment), !statement.isEmpty else { continue }
            let key = Self.normalize(statement)
            guard !entries.contains(where: { $0.kind == item.kind && Self.normalize($0.statement) == key }) else { continue }
            entries.append(LedgerEntry(
                id: entries.count,
                kind: item.kind,
                // Trust the transcript, not the model, for who spoke the line.
                speaker: segments[segment].speaker,
                statement: statement,
                segment: segment,
                time: segments[segment].time
            ))
        }

        var added: [Conflict] = []
        for item in update.conflicts {
            let segment = item.line - 1
            guard range.contains(segment), segments.indices.contains(segment) else { continue }
            guard !item.earlier.isEmpty, !item.now.isEmpty else { continue }
            guard !conflicts.contains(where: { $0.segment == segment && $0.against == item.against }) else { continue }
            let conflict = Conflict(
                id: conflicts.count,
                segment: segment,
                against: item.against,
                earlier: item.earlier,
                now: item.now,
                why: item.why,
                time: segments[segment].time
            )
            conflicts.append(conflict)
            added.append(conflict)
        }

        processedCount = max(processedCount, range.upperBound)
        return added
    }

    /// Marks lines as examined without changes (used when a batch fails for good).
    public mutating func skip(through upperBound: Int) {
        processedCount = max(processedCount, upperBound)
    }

    /// The ledger as compact text for prompts: "E3 [number] Them (L12): ARR is $1.2M".
    public var promptText: String {
        entries.map { "E\($0.id + 1) [\($0.kind.rawValue)] \($0.speaker.rawValue) (L\($0.segment + 1)): \($0.statement)" }
            .joined(separator: "\n")
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}

/// Decides when to send new lines to the ledger model: soon enough to feel live, in
/// batches large enough to keep the number of requests (and cost) low.
public struct LedgerPacer: Sendable {
    public var minCharacters = 240
    public var maxWait: TimeInterval = 20
    public var maxBatch = 30

    public init() {}

    /// Returns the half-open range of segments to process now, or nil to wait.
    public func nextBatch(segments: [Segment], processedCount: Int, now: Date, force: Bool = false) -> Range<Int>? {
        guard processedCount < segments.count else { return nil }
        let pending = segments[processedCount...]
        let upper = min(segments.count, processedCount + maxBatch)
        let range = processedCount..<upper
        if force { return range }
        let characters = pending.reduce(0) { $0 + $1.text.count }
        if characters >= minCharacters { return range }
        if let oldest = pending.first, now.timeIntervalSince(oldest.time) >= maxWait { return range }
        return nil
    }
}
