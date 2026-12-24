import Foundation

/// Lays the call out as documents for Claude so that (1) every answer can point at exact
/// transcript lines and (2) the part of the call that can no longer change is cached
/// between questions, which makes later questions faster and cheaper.
///
/// Order of documents in a request: reference files (optional), brief (optional),
/// history (optional), then the
/// transcript in sealed chunks of `chunkSize` lines, then one open "tail" document with
/// the newest lines and any speech still in progress. Sealed chunks never change once
/// written, so everything up to the last sealed chunk is a stable cache prefix.
public struct TranscriptDocuments: Sendable {
    public static let chunkSize = 40

    public struct Document: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            /// One of the user's reference files.
            case knowledge(title: String)
            case brief
            case history
            /// Sealed transcript chunk starting at this segment id.
            case sealed(firstSegment: Int)
            /// Open tail starting at this segment id; `finalCount` blocks are finished lines,
            /// the rest are speech still in progress.
            case tail(firstSegment: Int, finalCount: Int)
        }

        public let kind: Kind
        public let title: String
        public let context: String
        public let blocks: [String]
        public var cache: CacheMark?
    }

    /// Where the API may cache everything up to and including a document.
    public enum CacheMark: Equatable, Sendable {
        /// Kept for an hour: reference files, which are identical for the whole call.
        case hour
        /// Kept for five minutes: the part of the call that can no longer change.
        case short
    }

    public private(set) var documents: [Document] = []

    public init(
        segments: [Segment],
        partialThem: String = "",
        partialMe: String = "",
        brief: String = "",
        history: [String] = [],
        knowledge: KnowledgeBase = KnowledgeBase(),
        timeZone: TimeZone = .current
    ) {
        for file in knowledge.included {
            let blocks = Chunker.blocks(file.text)
            guard !blocks.isEmpty else { continue }
            documents.append(Document(
                kind: .knowledge(title: file.title),
                title: file.title,
                context: "One of the user's own reference files (research, or notes from earlier meetings). It was not said on this call.",
                blocks: blocks
            ))
        }
        let knowledgeEnd = documents.indices.last

        let briefBlocks = Chunker.blocks(brief)
        if !briefBlocks.isEmpty {
            documents.append(Document(
                kind: .brief,
                title: "Prep brief",
                context: "Written by the user before the call. It is their own preparation, not something said on the call.",
                blocks: briefBlocks
            ))
        }
        if !history.isEmpty {
            documents.append(Document(
                kind: .history,
                title: "Earlier calls with the same people",
                context: "Facts, commitments and asks recorded on previous calls, one per line, each with its date.",
                blocks: history
            ))
        }

        let sealedCount = (segments.count / Self.chunkSize) * Self.chunkSize
        var start = 0
        while start < sealedCount {
            let slice = segments[start..<(start + Self.chunkSize)]
            documents.append(Document(
                kind: .sealed(firstSegment: start),
                title: "Call transcript, lines \(start + 1) to \(start + Self.chunkSize)",
                context: "Live transcript of the current call from automatic speech recognition.",
                blocks: slice.map { Self.line($0, timeZone: timeZone) }
            ))
            start += Self.chunkSize
        }

        // Everything before the tail is stable. Mark the last stable document, and mark the
        // end of the reference files separately with the longer lifetime (longer marks must
        // come first in a request).
        if let lastStable = documents.indices.last {
            documents[lastStable].cache = .short
        }
        if let knowledgeEnd {
            documents[knowledgeEnd].cache = .hour
        }

        var tailBlocks = segments[sealedCount...].map { Self.line($0, timeZone: timeZone) }
        let finalCount = tailBlocks.count
        let them = partialThem.trimmingCharacters(in: .whitespacesAndNewlines)
        let me = partialMe.trimmingCharacters(in: .whitespacesAndNewlines)
        if !them.isEmpty { tailBlocks.append("[now, still speaking] Them: \(them)") }
        if !me.isEmpty { tailBlocks.append("[now, still speaking] Me: \(me)") }
        if !tailBlocks.isEmpty {
            documents.append(Document(
                kind: .tail(firstSegment: sealedCount, finalCount: finalCount),
                title: "Call transcript, newest lines",
                context: "The most recent part of the current call. Lines marked 'still speaking' are unfinished.",
                blocks: tailBlocks
            ))
        }
    }

    public var hasTranscript: Bool {
        documents.contains {
            switch $0.kind {
            case .sealed, .tail: return true
            default: return false
            }
        }
    }

    /// One transcript line as Claude sees it. The leading "L12" is the line number the
    /// ledger refers to (1-based for readability; segment id + 1).
    public static func line(_ segment: Segment, timeZone: TimeZone = .current) -> String {
        "L\(segment.id + 1) [\(Clock.string(segment.time, timeZone: timeZone))] \(segment.speaker.rawValue): \(segment.text)"
    }

    /// Maps a citation from the API (document index plus a half-open block range)
    /// back to where it came from. Returns nil when the indices do not exist.
    public func resolve(documentIndex: Int, startBlock: Int, endBlock: Int) -> ReceiptSource? {
        guard documents.indices.contains(documentIndex) else { return nil }
        let doc = documents[documentIndex]
        guard startBlock >= 0, endBlock > startBlock, endBlock <= doc.blocks.count else { return nil }
        switch doc.kind {
        case .knowledge(let title):
            return .knowledge(title)
        case .brief:
            return .brief
        case .history:
            return .history
        case .sealed(let first):
            return .transcript(Array((first + startBlock)..<(first + endBlock)))
        case .tail(let first, let finalCount):
            let lastFinal = min(endBlock, finalCount)
            if startBlock < lastFinal {
                return .transcript(Array((first + startBlock)..<(first + lastFinal)))
            }
            return .live
        }
    }
}
