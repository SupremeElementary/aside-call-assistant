import Foundation

/// One reference file the user keeps for calls: research, a deck's text, or notes
/// exported from another note-taker (Plaud, Granola, Otter and so on).
public struct KnowledgeFile: Equatable, Sendable {
    public let title: String
    public let text: String
    public let modified: Date

    public init(title: String, text: String, modified: Date) {
        self.title = title
        self.text = text
        self.modified = modified
    }
}

/// The set of reference files sent with each question. Files are never cut short:
/// a file is either included whole or left out and named, so an answer is never
/// based on half a document without the user knowing.
public struct KnowledgeBase: Equatable, Sendable {
    /// About 200,000 tokens. Leaves most of Claude's context for the call itself.
    public static let defaultBudget = 800_000

    /// Included files, in title order so the request stays identical between questions (required for caching).
    public let included: [KnowledgeFile]
    /// Titles left out because the total would exceed the budget.
    public let skipped: [String]
    /// Titles with no readable text.
    public let empty: [String]

    public init(files: [KnowledgeFile] = [], budget: Int = KnowledgeBase.defaultBudget) {
        var kept: [KnowledgeFile] = []
        var skipped: [String] = []
        var empty: [String] = []
        var used = 0
        // When everything does not fit, the most recently changed files win.
        let newestFirst = files.sorted {
            $0.modified != $1.modified ? $0.modified > $1.modified : $0.title < $1.title
        }
        for file in newestFirst {
            let size = file.text.trimmingCharacters(in: .whitespacesAndNewlines).count
            if size == 0 {
                empty.append(file.title)
            } else if used + size <= budget {
                kept.append(file)
                used += size
            } else {
                skipped.append(file.title)
            }
        }
        self.included = kept.sorted { $0.title < $1.title }
        self.skipped = skipped.sorted()
        self.empty = empty.sorted()
    }

    public var characterCount: Int {
        included.reduce(0) { $0 + $1.text.count }
    }

    /// One line for the UI, e.g. "12 files loaded, 2 left out (too large): a.pdf, b.md".
    public var summary: String {
        if included.isEmpty && skipped.isEmpty && empty.isEmpty { return "No files" }
        var parts = ["\(included.count) file\(included.count == 1 ? "" : "s") loaded"]
        if !skipped.isEmpty { parts.append("\(skipped.count) left out (over the size limit): \(skipped.joined(separator: ", "))") }
        if !empty.isEmpty { parts.append("\(empty.count) with no readable text: \(empty.joined(separator: ", "))") }
        return parts.joined(separator: "; ")
    }
}

/// Splits text into the blocks Claude can cite. Smaller blocks mean a receipt shows the
/// relevant passage instead of a whole page.
public enum Chunker {
    public static let maxBlock = 1200
    static let targetBlock = 800

    public static func blocks(_ text: String) -> [String] {
        let paragraphs = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return paragraphs.flatMap { $0.count <= maxBlock ? [$0] : pack(lines(of: $0), separator: "\n") }
    }

    /// Lines of a long paragraph; a single very long line is split at sentence ends, then by length.
    private static func lines(of paragraph: String) -> [String] {
        paragraph.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .flatMap { line -> [String] in
                guard line.count > maxBlock else { return [line] }
                return pack(sentences(of: line), separator: " ")
            }
    }

    private static func sentences(of line: String) -> [String] {
        var out: [String] = []
        var current = ""
        var previous: Character = " "
        for ch in line {
            if ch == " ", ".!?".contains(previous), !current.isEmpty {
                out.append(current)
                current = ""
            } else {
                current.append(ch)
            }
            previous = ch
        }
        if !current.isEmpty { out.append(current) }
        // A "sentence" with no punctuation at all can still be too long: cut it by length.
        return out.flatMap { piece -> [String] in
            guard piece.count > maxBlock else { return [piece] }
            var parts: [String] = []
            var rest = Substring(piece)
            while !rest.isEmpty {
                parts.append(String(rest.prefix(maxBlock)))
                rest = rest.dropFirst(maxBlock)
            }
            return parts
        }
    }

    /// Joins small pieces into blocks of about `targetBlock` characters, never above `maxBlock`.
    private static func pack(_ pieces: [String], separator: String) -> [String] {
        var out: [String] = []
        var current = ""
        for piece in pieces {
            if current.isEmpty {
                current = piece
            } else if current.count + separator.count + piece.count <= targetBlock {
                current += separator + piece
            } else {
                out.append(current)
                current = piece
            }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }
}
