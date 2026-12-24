import Foundation

public enum Speaker: String, Codable, Sendable, CaseIterable {
    case me = "Me"
    case them = "Them"
}

/// One finished stretch of speech. `id` is its position in the call, starting at 0,
/// and is the "line number" used everywhere else (ledger, receipts, transcript).
public struct Segment: Identifiable, Codable, Equatable, Sendable {
    public let id: Int
    public let speaker: Speaker
    public let text: String
    public let time: Date

    public init(id: Int, speaker: Speaker, text: String, time: Date) {
        self.id = id
        self.speaker = speaker
        self.text = text
        self.time = time
    }
}

/// Where a cited passage came from.
public enum ReceiptSource: Equatable, Sendable {
    /// Lines of this call's transcript (segment ids).
    case transcript([Int])
    /// The prep brief the user loaded before the call.
    case brief
    /// The record of earlier calls with the same people.
    case history
    /// Speech that was still in progress when the question was asked.
    case live
    /// One of the user's reference files, by title.
    case knowledge(String)
}

/// Proof for part of an answer: the exact words Claude relied on and where they are.
public struct Receipt: Identifiable, Equatable, Sendable {
    public let id: Int
    public let source: ReceiptSource
    public let quote: String

    public init(id: Int, source: ReceiptSource, quote: String) {
        self.id = id
        self.source = source
        self.quote = quote
    }
}

public struct Exchange: Identifiable, Equatable, Sendable {
    public let id: Int
    public let question: String
    public var answer: String
    public var receipts: [Receipt]
    public let time: Date

    public init(id: Int, question: String, answer: String = "", receipts: [Receipt] = [], time: Date) {
        self.id = id
        self.question = question
        self.answer = answer
        self.receipts = receipts
        self.time = time
    }
}

public enum Clock {
    /// Wall-clock time as shown in the transcript, e.g. 14:03:27.
    public static func string(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "HH:mm:ss"
        return f.string(from: date)
    }

    public static func day(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    public static func fileStamp(_ date: Date, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        f.dateFormat = "yyyy-MM-dd HHmm"
        return f.string(from: date)
    }
}
