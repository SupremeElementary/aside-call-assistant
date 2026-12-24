import Foundation

/// What is kept from a finished call so the next call with the same people starts informed.
public struct CallRecord: Codable, Equatable, Sendable {
    public let counterpart: String
    public let startedAt: Date
    public let notes: String
    public let entries: [LedgerEntry]
    public let conflicts: [Conflict]

    public init(counterpart: String, startedAt: Date, notes: String, entries: [LedgerEntry], conflicts: [Conflict]) {
        self.counterpart = counterpart
        self.startedAt = startedAt
        self.notes = notes
        self.entries = entries
        self.conflicts = conflicts
    }
}

/// Local, file-based memory of past calls, grouped by who the call was with.
/// Everything stays in one folder on the Mac; nothing is uploaded.
public struct MemoryStore: Sendable {
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// "Vishal Amin / Crosspoint" -> "vishal-amin-crosspoint". Empty when there is nothing usable.
    public static func slug(_ counterpart: String) -> String {
        var out = ""
        var lastDash = true
        for ch in counterpart.lowercased() {
            if ch.isLetter || ch.isNumber {
                out.append(ch)
                lastDash = false
            } else if !lastDash {
                out.append("-")
                lastDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        return out
    }

    private static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }

    private static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    /// Saves a call. Calls without a counterpart name are not remembered.
    @discardableResult
    public func save(_ record: CallRecord) throws -> URL? {
        let slug = Self.slug(record.counterpart)
        guard !slug.isEmpty else { return nil }
        let folder = root.appendingPathComponent(slug, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(Int(record.startedAt.timeIntervalSince1970)).json"
        let file = folder.appendingPathComponent(name)
        try Self.encoder().encode(record).write(to: file, options: .atomic)
        return file
    }

    /// Past calls with this counterpart, oldest first. Unreadable files are skipped.
    public func load(counterpart: String) -> [CallRecord] {
        let slug = Self.slug(counterpart)
        guard !slug.isEmpty else { return [] }
        let folder = root.appendingPathComponent(slug, isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .compactMap { try? Self.decoder().decode(CallRecord.self, from: Data(contentsOf: $0)) }
            .sorted { $0.startedAt < $1.startedAt }
    }

    /// Past calls as lines for Claude, newest calls kept when over `limit` lines.
    /// Example line: "2026-12-20 [commitment] Me: I will send the deck by Friday."
    public static func historyLines(_ records: [CallRecord], limit: Int = 300, timeZone: TimeZone = .current) -> [String] {
        let lines = records.flatMap { record in
            record.entries.map {
                "\(Clock.day(record.startedAt, timeZone: timeZone)) [\($0.kind.rawValue)] \($0.speaker.rawValue): \($0.statement)"
            }
        }
        return Array(lines.suffix(limit))
    }

    /// Commitments and asks from the most recent call: the things to check at the start of this one.
    public static func openItems(_ records: [CallRecord]) -> [LedgerEntry] {
        guard let last = records.last else { return [] }
        return last.entries.filter { $0.kind == .commitment || $0.kind == .ask }
    }
}
