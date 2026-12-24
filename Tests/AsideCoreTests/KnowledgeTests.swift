import Foundation
import XCTest
@testable import AsideCore

private let utc = TimeZone(identifier: "UTC")!
private let t0 = Date(timeIntervalSince1970: 1_798_142_400)

private func file(_ title: String, _ text: String, age: TimeInterval = 0) -> KnowledgeFile {
    KnowledgeFile(title: title, text: text, modified: t0.addingTimeInterval(-age))
}

final class ChunkerTests: XCTestCase {
    func testParagraphsBecomeBlocks() {
        XCTAssertEqual(Chunker.blocks("First para.\r\n\r\nSecond para\nwith two lines.\n\n\n\n  Third.  "),
                       ["First para.", "Second para\nwith two lines.", "Third."])
        XCTAssertEqual(Chunker.blocks("   \n\n  "), [])
        XCTAssertEqual(Chunker.blocks(""), [])
    }

    func testLongParagraphIsSplitAtLineBreaksWithoutLosingText() {
        // A transcript export: hundreds of single-newline lines and no blank lines.
        let lines = (1...200).map { "Speaker \($0 % 2): this is statement number \($0) of the meeting." }
        let blocks = Chunker.blocks(lines.joined(separator: "\n"))
        XCTAssertGreaterThan(blocks.count, 5)
        XCTAssertTrue(blocks.allSatisfy { $0.count <= Chunker.maxBlock && !$0.isEmpty })
        XCTAssertEqual(blocks.joined(separator: "\n"), lines.joined(separator: "\n"))
    }

    func testOneEnormousLineIsSplitAtSentencesThenByLength() {
        let sentence = "The shop runs three shifts and ships to Torrance weekly."
        let prose = Array(repeating: sentence, count: 100).joined(separator: " ")
        let blocks = Chunker.blocks(prose)
        XCTAssertTrue(blocks.allSatisfy { $0.count <= Chunker.maxBlock })
        XCTAssertEqual(blocks.joined(separator: " "), prose)
        XCTAssertTrue(blocks.allSatisfy { $0.hasSuffix("weekly.") })

        let noPunctuation = String(repeating: "x", count: 3000)
        let cut = Chunker.blocks(noPunctuation)
        XCTAssertEqual(cut.map(\.count), [1200, 1200, 600])
        XCTAssertEqual(cut.joined(), noPunctuation)
    }
}

final class KnowledgeBaseTests: XCTestCase {
    func testIncludesEverythingUnderBudgetInTitleOrder() {
        let base = KnowledgeBase(files: [file("b.md", "bbb"), file("a.md", "aaa", age: 100), file("blank.txt", " \n ")])
        XCTAssertEqual(base.included.map(\.title), ["a.md", "b.md"])
        XCTAssertEqual(base.skipped, [])
        XCTAssertEqual(base.empty, ["blank.txt"])
        XCTAssertEqual(base.characterCount, 6)
        XCTAssertEqual(base.summary, "2 files loaded; 1 with no readable text: blank.txt")
        XCTAssertEqual(KnowledgeBase().summary, "No files")
    }

    func testOverBudgetKeepsNewestWholeFilesAndNamesTheRest() {
        let base = KnowledgeBase(files: [
            file("old-big.md", String(repeating: "o", count: 60), age: 300),
            file("new.md", String(repeating: "n", count: 50), age: 0),
            file("mid.md", String(repeating: "m", count: 40), age: 100),
            file("old-small.md", String(repeating: "s", count: 10), age: 400),
        ], budget: 100)
        // new (50) + mid (40) fit; old-big (60) does not; old-small (10) still fits afterwards.
        XCTAssertEqual(base.included.map(\.title), ["mid.md", "new.md", "old-small.md"])
        XCTAssertEqual(base.skipped, ["old-big.md"])
        XCTAssertEqual(base.characterCount, 100)
        // Nothing is ever cut short.
        XCTAssertTrue(base.included.allSatisfy { f in [50, 40, 10].contains(f.text.count) })
        XCTAssertEqual(base.summary, "3 files loaded; 1 left out (over the size limit): old-big.md")
    }

    func testOrderDoesNotDependOnInputOrder() {
        let files = [file("c", "3"), file("a", "1"), file("b", "2")]
        XCTAssertEqual(KnowledgeBase(files: files), KnowledgeBase(files: files.reversed()))
    }
}

final class KnowledgeDocumentsTests: XCTestCase {
    private func segments(_ n: Int) -> [Segment] {
        (0..<n).map { Segment(id: $0, speaker: .them, text: "line \($0 + 1)", time: t0) }
    }

    func testKnowledgeComesFirstWithHourCacheThenCallWithShortCache() throws {
        let base = KnowledgeBase(files: [
            file("Plaud - Acme intro call.md", "Dana said ARR was $900k.\n\nThey use five-axis machines."),
            file("Manufacturing research.md", "Torrance has 40 machine shops."),
        ])
        let docs = TranscriptDocuments(segments: segments(45), brief: "Goal: pricing", knowledge: base, timeZone: utc)
        XCTAssertEqual(docs.documents.map(\.kind), [
            .knowledge(title: "Manufacturing research.md"), .knowledge(title: "Plaud - Acme intro call.md"),
            .brief, .sealed(firstSegment: 0), .tail(firstSegment: 40, finalCount: 5),
        ])
        XCTAssertEqual(docs.documents.map(\.cache), [nil, .hour, nil, .short, nil])
        XCTAssertEqual(docs.resolve(documentIndex: 1, startBlock: 1, endBlock: 2), .knowledge("Plaud - Acme intro call.md"))
        XCTAssertEqual(docs.resolve(documentIndex: 3, startBlock: 0, endBlock: 1), .transcript([0]))
        XCTAssertNil(docs.resolve(documentIndex: 1, startBlock: 2, endBlock: 3))

        let request = Requests.ask(model: .opus, documents: docs, question: "?", prior: [], now: t0, timeZone: utc)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.data()) as? [String: Any])
        let content = try XCTUnwrap((body["messages"] as? [[String: Any]])?.first?["content"] as? [[String: Any]])
        let marks = content.map { ($0["cache_control"] as? [String: Any])?["ttl"] as? String ?? (($0["cache_control"] != nil) ? "5m" : "-") }
        // The one-hour mark must come before the five-minute mark, and there are at most four marks.
        XCTAssertEqual(marks, ["-", "1h", "-", "5m", "-", "-"])
        XCTAssertTrue(content.dropLast().allSatisfy { ($0["citations"] as? [String: Any])?["enabled"] as? Bool == true })
    }

    func testKnowledgeAloneGetsOnlyTheHourMark() {
        let base = KnowledgeBase(files: [file("a.md", "alpha")])
        let docs = TranscriptDocuments(segments: segments(3), knowledge: base, timeZone: utc)
        XCTAssertEqual(docs.documents.map(\.cache), [.hour, nil])
    }

    func testKnowledgeDocumentsAreIdenticalBetweenQuestions() {
        let base = KnowledgeBase(files: [file("a.md", "alpha\n\nbeta"), file("b.md", "gamma")])
        let early = TranscriptDocuments(segments: segments(3), knowledge: base, timeZone: utc)
        let later = TranscriptDocuments(segments: segments(90), partialThem: "more", knowledge: base, timeZone: utc)
        XCTAssertEqual(Array(early.documents.prefix(2)).map(\.blocks), Array(later.documents.prefix(2)).map(\.blocks))
        XCTAssertEqual(Array(early.documents.prefix(2)).map(\.cache), [nil, .hour])
        XCTAssertEqual(Array(later.documents.prefix(2)).map(\.cache), [nil, .hour])
    }

    func testReceiptDescriptionUsesFileTitle() {
        XCTAssertEqual(Exporter.describe(.knowledge("Plaud - Acme intro call.md")), "Plaud - Acme intro call.md")
    }
}
