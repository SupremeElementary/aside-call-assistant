import Foundation
import XCTest
@testable import AsideCore

private let utc = TimeZone(identifier: "UTC")!
private let t0 = Date(timeIntervalSince1970: 1_798_142_400) // fixed instant

private func makeSegments(_ n: Int) -> [Segment] {
    (0..<n).map {
        Segment(id: $0, speaker: $0 % 2 == 0 ? .them : .me, text: "line number \($0 + 1)", time: t0.addingTimeInterval(Double($0) * 5))
    }
}

private func json(_ request: APIRequest) throws -> [String: Any] {
    try XCTUnwrap(JSONSerialization.jsonObject(with: request.data()) as? [String: Any])
}

private func userContent(_ body: [String: Any]) throws -> [[String: Any]] {
    let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
    XCTAssertEqual(messages.count, 1)
    XCTAssertEqual(messages[0]["role"] as? String, "user")
    return try XCTUnwrap(messages[0]["content"] as? [[String: Any]])
}

final class TranscriptDocumentsTests: XCTestCase {
    func testEmptyCallHasNoDocuments() {
        let docs = TranscriptDocuments(segments: [])
        XCTAssertTrue(docs.documents.isEmpty)
        XCTAssertFalse(docs.hasTranscript)
    }

    func testShortCallIsOneOpenTailWithoutCacheMark() {
        let docs = TranscriptDocuments(segments: makeSegments(5), timeZone: utc)
        XCTAssertEqual(docs.documents.count, 1)
        XCTAssertEqual(docs.documents[0].kind, .tail(firstSegment: 0, finalCount: 5))
        XCTAssertFalse(docs.documents[0].cacheBreakpoint)
        XCTAssertTrue(docs.documents[0].blocks[0].hasPrefix("L1 ["))
        XCTAssertTrue(docs.documents[0].blocks[0].hasSuffix("Them: line number 1"))
    }

    func testLongCallSealsChunksAndMarksLastSealedForCaching() {
        let docs = TranscriptDocuments(segments: makeSegments(95), timeZone: utc)
        XCTAssertEqual(docs.documents.map(\.kind), [
            .sealed(firstSegment: 0), .sealed(firstSegment: 40), .tail(firstSegment: 80, finalCount: 15),
        ])
        XCTAssertEqual(docs.documents.map(\.cacheBreakpoint), [false, true, false])
        XCTAssertEqual(docs.documents[0].blocks.count, 40)
        XCTAssertEqual(docs.documents[2].blocks.count, 15)
    }

    func testSealedChunksAreByteIdenticalAsTheCallGrows() {
        // This is what makes the cache hit: earlier documents must not change when lines are added.
        let early = TranscriptDocuments(segments: makeSegments(85), timeZone: utc)
        let later = TranscriptDocuments(segments: makeSegments(119), partialThem: "and then", timeZone: utc)
        XCTAssertEqual(early.documents[0].blocks, later.documents[0].blocks)
        XCTAssertEqual(early.documents[1].blocks, later.documents[1].blocks)
        XCTAssertEqual(early.documents[0].title, later.documents[0].title)
        XCTAssertEqual(early.documents[1].context, later.documents[1].context)
    }

    func testExactMultipleOfChunkSizeHasNoEmptyTail() {
        let docs = TranscriptDocuments(segments: makeSegments(80), timeZone: utc)
        XCTAssertEqual(docs.documents.count, 2)
        XCTAssertTrue(docs.documents.allSatisfy { !$0.blocks.isEmpty })
    }

    func testBriefAndHistoryComeFirstAndShiftDocumentIndexes() {
        let docs = TranscriptDocuments(
            segments: makeSegments(45),
            brief: "Goal: get a second meeting.\n\nThey raised $4M in March.\n\n\n",
            history: ["2026-12-01 [commitment] Me: send the deck"],
            timeZone: utc
        )
        XCTAssertEqual(docs.documents.map(\.kind), [
            .brief, .history, .sealed(firstSegment: 0), .tail(firstSegment: 40, finalCount: 5),
        ])
        XCTAssertEqual(docs.documents[0].blocks, ["Goal: get a second meeting.", "They raised $4M in March."])
        XCTAssertEqual(docs.resolve(documentIndex: 0, startBlock: 1, endBlock: 2), .brief)
        XCTAssertEqual(docs.resolve(documentIndex: 1, startBlock: 0, endBlock: 1), .history)
        XCTAssertEqual(docs.resolve(documentIndex: 2, startBlock: 3, endBlock: 5), .transcript([3, 4]))
        XCTAssertEqual(docs.resolve(documentIndex: 3, startBlock: 0, endBlock: 1), .transcript([40]))
    }

    func testBriefAloneIsTheCachePrefixBeforeAnyChunkSeals() {
        let docs = TranscriptDocuments(segments: makeSegments(3), brief: "Context", timeZone: utc)
        XCTAssertEqual(docs.documents.map(\.cacheBreakpoint), [true, false])
    }

    func testResolveHandlesSpeechStillInProgress() {
        let docs = TranscriptDocuments(segments: makeSegments(2), partialThem: "we could do", partialMe: "sure", timeZone: utc)
        XCTAssertEqual(docs.documents[0].kind, .tail(firstSegment: 0, finalCount: 2))
        XCTAssertEqual(docs.documents[0].blocks.count, 4)
        XCTAssertEqual(docs.resolve(documentIndex: 0, startBlock: 1, endBlock: 2), .transcript([1]))
        XCTAssertEqual(docs.resolve(documentIndex: 0, startBlock: 2, endBlock: 3), .live)
        // A span covering a finished line and unfinished speech reports the finished line.
        XCTAssertEqual(docs.resolve(documentIndex: 0, startBlock: 1, endBlock: 4), .transcript([1]))
    }

    func testResolveRejectsIndexesThatDoNotExist() {
        let docs = TranscriptDocuments(segments: makeSegments(5), timeZone: utc)
        XCTAssertNil(docs.resolve(documentIndex: 1, startBlock: 0, endBlock: 1))
        XCTAssertNil(docs.resolve(documentIndex: -1, startBlock: 0, endBlock: 1))
        XCTAssertNil(docs.resolve(documentIndex: 0, startBlock: 0, endBlock: 6))
        XCTAssertNil(docs.resolve(documentIndex: 0, startBlock: 2, endBlock: 2))
        XCTAssertNil(docs.resolve(documentIndex: 0, startBlock: -1, endBlock: 1))
    }
}

final class RequestTests: XCTestCase {
    func testAskRequestShape() throws {
        let docs = TranscriptDocuments(segments: makeSegments(45), brief: "Goal: second meeting", timeZone: utc)
        let prior = [
            Exchange(id: 0, question: "Who is the CFO?", answer: "Dana, per line 4.", time: t0),
            Exchange(id: 1, question: "unanswered", answer: "", time: t0),
        ]
        let request = Requests.ask(model: .opus, documents: docs, question: "What price did they quote?", prior: prior, now: t0, timeZone: utc)
        let body = try json(request)

        XCTAssertEqual(body["model"] as? String, "claude-opus-5-6")
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body["max_tokens"] as? Int, 4000)
        XCTAssertEqual((body["output_config"] as? [String: Any])?["effort"] as? String, "low")
        XCTAssertEqual(body["fallbacks"] as? String, "default")
        XCTAssertEqual(request.betas, ["server-side-fallback-2026-07-01"])
        // Parameters the current models reject must not be present.
        for banned in ["temperature", "top_p", "top_k", "thinking", "output_format", "tool_choice"] {
            XCTAssertNil(body[banned], banned)
        }
        let system = try XCTUnwrap(body["system"] as? [[String: Any]])
        XCTAssertEqual(system.first?["text"] as? String, Prompts.ask)

        let content = try userContent(body)
        XCTAssertEqual(content.count, 4) // brief, sealed chunk, tail, question
        let documents = content.dropLast()
        for doc in documents {
            XCTAssertEqual(doc["type"] as? String, "document")
            XCTAssertEqual((doc["citations"] as? [String: Any])?["enabled"] as? Bool, true)
            let source = try XCTUnwrap(doc["source"] as? [String: Any])
            XCTAssertEqual(source["type"] as? String, "content")
            let blocks = try XCTUnwrap(source["content"] as? [[String: Any]])
            XCTAssertFalse(blocks.isEmpty)
            XCTAssertTrue(blocks.allSatisfy { $0["type"] as? String == "text" && !(($0["text"] as? String) ?? "").isEmpty })
        }
        // Exactly one cache mark, on the last document that can no longer change.
        let marked = documents.filter { $0["cache_control"] != nil }
        XCTAssertEqual(marked.count, 1)
        XCTAssertEqual(marked.first?["title"] as? String, "Call transcript, lines 1 to 40")
        XCTAssertEqual((marked.first?["cache_control"] as? [String: Any])?["type"] as? String, "ephemeral")

        let question = try XCTUnwrap(content.last?["text"] as? String)
        XCTAssertEqual(content.last?["type"] as? String, "text")
        XCTAssertTrue(question.hasSuffix("Question: What price did they quote?"))
        XCTAssertTrue(question.contains("Q: Who is the CFO?\nA: Dana, per line 4."))
        XCTAssertFalse(question.contains("unanswered"))
        XCTAssertFalse(question.contains("Nothing has been said"))
    }

    func testAskBeforeAnyoneSpeaks() throws {
        let request = Requests.ask(model: .opus, documents: TranscriptDocuments(segments: []), question: "Hi?", prior: [], now: t0, timeZone: utc)
        let content = try userContent(try json(request))
        XCTAssertEqual(content.count, 1)
        XCTAssertTrue((content[0]["text"] as? String ?? "").hasPrefix("Nothing has been said on the call yet."))
    }

    func testHaikuSendsNoFallbacks() throws {
        let request = Requests.ask(model: .haiku, documents: TranscriptDocuments(segments: makeSegments(2)), question: "?", prior: [], now: t0)
        let body = try json(request)
        XCTAssertEqual(body["model"] as? String, "claude-haiku-5-5")
        XCTAssertNil(body["fallbacks"])
        XCTAssertTrue(request.betas.isEmpty)
    }

    func testLedgerRequestShape() throws {
        let segments = makeSegments(20)
        var ledger = Ledger()
        ledger.apply(
            LedgerUpdate(entries: [.init(kind: .number, speaker: .them, statement: "ARR is $1.2M", line: 3)], conflicts: []),
            range: 0..<10, segments: segments
        )
        let request = Requests.ledger(model: .haiku, ledger: ledger, segments: segments, range: 10..<20,
                                      brief: "They told investors ARR is $2M.", history: ["2026-12-01 [number] Them: ARR is $1M"], timeZone: utc)
        let body = try json(request)
        let config = try XCTUnwrap(body["output_config"] as? [String: Any])
        XCTAssertEqual(config["effort"] as? String, "low")
        let format = try XCTUnwrap(config["format"] as? [String: Any])
        XCTAssertEqual(format["type"] as? String, "json_schema")
        XCTAssertNotNil(format["schema"] as? [String: Any])

        let content = try userContent(body)
        XCTAssertEqual(content.count, 2)
        // No document blocks: citations cannot be combined with a JSON schema.
        XCTAssertTrue(content.allSatisfy { $0["type"] as? String == "text" })
        let background = try XCTUnwrap(content[0]["text"] as? String)
        XCTAssertNotNil(content[0]["cache_control"])
        XCTAssertTrue(background.contains("<brief>\nThey told investors ARR is $2M.\n</brief>"))
        XCTAssertTrue(background.contains("<previous_calls>\n2026-12-01 [number] Them: ARR is $1M\n</previous_calls>"))

        let batch = try XCTUnwrap(content[1]["text"] as? String)
        XCTAssertNil(content[1]["cache_control"])
        XCTAssertTrue(batch.contains("E1 [number] Them (L3): ARR is $1.2M"))
        XCTAssertTrue(batch.contains("<already_processed_context>\nL5 ["))
        XCTAssertTrue(batch.contains("<new_lines>\nL11 ["))
        XCTAssertTrue(batch.contains("Me: line number 20\n</new_lines>"))
        XCTAssertFalse(batch.contains("L4 ["))
    }

    func testLedgerRequestWithoutBackgroundOrContext() throws {
        let segments = makeSegments(3)
        let request = Requests.ledger(model: .haiku, ledger: Ledger(), segments: segments, range: 0..<3, brief: "  ", history: [], timeZone: utc)
        let content = try userContent(try json(request))
        XCTAssertEqual(content.count, 1)
        let text = try XCTUnwrap(content[0]["text"] as? String)
        XCTAssertTrue(text.contains("<ledger_so_far>\n(empty)\n</ledger_so_far>"))
        XCTAssertFalse(text.contains("already_processed_context"))
    }

    /// The schema must obey the structured-output rules: every object closed and every key required.
    func testLedgerSchemaIsStrict() throws {
        func check(_ node: Any, path: String) throws {
            guard let object = node as? [String: Any] else { return }
            if object["type"] as? String == "object" {
                XCTAssertEqual(object["additionalProperties"] as? Bool, false, path)
                let props = try XCTUnwrap(object["properties"] as? [String: Any], path)
                let required = try XCTUnwrap(object["required"] as? [String], path)
                XCTAssertEqual(Set(required), Set(props.keys), path)
                for (key, value) in props { try check(value, path: path + "." + key) }
            }
            if let items = object["items"] { try check(items, path: path + "[]") }
            for unsupported in ["minimum", "maximum", "minLength", "maxLength", "nullable", "minItems", "maxItems"] {
                XCTAssertNil(object[unsupported], "\(path) uses \(unsupported)")
            }
        }
        try check(LedgerUpdate.schema, path: "$")
        // It must also serialize as JSON.
        XCTAssertNoThrow(try JSONSerialization.data(withJSONObject: LedgerUpdate.schema))
    }

    /// A reply that follows the schema must decode into the Swift types, enum by enum.
    func testEverySchemaEnumValueDecodes() throws {
        for kind in LedgerEntry.Kind.allCases {
            for against in ["earlier_in_call", "previous_call", "brief"] {
                let reply = """
                {"entries":[{"kind":"\(kind.rawValue)","speaker":"Them","statement":"x","line":1}],
                 "conflicts":[{"line":1,"against":"\(against)","earlier":"a","now":"b","why":"c"}]}
                """
                let update = try LedgerUpdate.decode(reply)
                XCTAssertEqual(update.entries.first?.kind, kind)
                XCTAssertEqual(update.conflicts.first?.against.rawValue, against)
            }
        }
        XCTAssertThrowsError(try LedgerUpdate.decode("{\"entries\":[]"))
    }

    func testNotesRequestCarriesLedgerAndConflicts() throws {
        let segments = makeSegments(4)
        var ledger = Ledger()
        ledger.apply(LedgerUpdate(
            entries: [.init(kind: .date, speaker: .them, statement: "Close is March 3", line: 2)],
            conflicts: [.init(line: 4, against: .earlierInCall, earlier: "March 3 (L2)", now: "April (L4)", why: "Different close date.")]
        ), range: 0..<4, segments: segments)
        let request = Requests.notes(model: .sonnet, segments: segments, ledger: ledger, timeZone: utc)
        let body = try json(request)
        XCTAssertEqual(body["model"] as? String, "claude-sonnet-5-6")
        XCTAssertEqual(body["max_tokens"] as? Int, 16000)
        let text = try XCTUnwrap(try userContent(body)[0]["text"] as? String)
        XCTAssertTrue(text.contains("<transcript>\nL1 ["))
        XCTAssertTrue(text.contains("<ledger>\nE1 [date] Me (L2): Close is March 3\n</ledger>"))
        XCTAssertTrue(text.contains("L4 vs earlier_in_call: earlier \"March 3 (L2)\"; now \"April (L4)\". Different close date."))
    }
}

final class StreamParserTests: XCTestCase {
    func testTextDelta() {
        let line = #"data: {"type": "content_block_delta", "index": 0, "delta": {"type": "text_delta", "text": "According to..."}}"#
        XCTAssertEqual(StreamParser.parse(line: line), .text("According to..."))
    }

    func testCitationDelta() {
        let line = #"data: {"type":"content_block_delta","index":0,"delta":{"type":"citations_delta","citation":{"type":"content_block_location","cited_text":"L3 [12:00:10] Them: forty thousand","document_index":2,"document_title":"Call transcript, newest lines","start_block_index":2,"end_block_index":3}}}"#
        XCTAssertEqual(StreamParser.parse(line: line),
                       .citation(documentIndex: 2, startBlock: 2, endBlock: 3, quote: "L3 [12:00:10] Them: forty thousand"))
    }

    func testOtherCitationTypesAndThinkingAreIgnored() {
        XCTAssertNil(StreamParser.parse(line: #"data: {"type":"content_block_delta","index":0,"delta":{"type":"citations_delta","citation":{"type":"char_location","cited_text":"x","document_index":0,"start_char_index":0,"end_char_index":1}}}"#))
        XCTAssertNil(StreamParser.parse(line: #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":""}}"#))
        XCTAssertNil(StreamParser.parse(line: #"data: {"type":"content_block_delta","index":0,"delta":{"type":"signature_delta","signature":"abc"}}"#))
    }

    func testStopReasonsAndErrors() {
        XCTAssertEqual(StreamParser.parse(line: #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":12}}"#), .stop(reason: "end_turn"))
        XCTAssertEqual(StreamParser.parse(line: #"data: {"type":"message_delta","delta":{"stop_reason":"refusal"}}"#), .stop(reason: "refusal"))
        XCTAssertEqual(StreamParser.parse(line: #"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#), .error("Overloaded"))
    }

    func testNonDataLinesAndNoise() {
        for line in ["event: content_block_delta", "", ": ping", "data: [DONE]", "data: {not json", #"data: {"type":"ping"}"#,
                     #"data: {"type":"message_start","message":{"id":"msg_1"}}"#, #"data: {"type":"message_stop"}"#] {
            XCTAssertNil(StreamParser.parse(line: line), line)
        }
    }

    func testDataPrefixWithoutSpace() {
        XCTAssertEqual(StreamParser.parse(line: #"data:{"type":"content_block_delta","delta":{"type":"text_delta","text":"a"}}"#), .text("a"))
    }

    func testErrorBodyMessage() {
        XCTAssertEqual(StreamParser.errorMessage(fromBody: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#), "invalid x-api-key")
        XCTAssertEqual(StreamParser.errorMessage(fromBody: ""), "no details returned")
        XCTAssertEqual(StreamParser.errorMessage(fromBody: "<html>bad gateway</html>"), "<html>bad gateway</html>")
    }

    func testReceiptCollectorResolvesAndDedupes() {
        let docs = TranscriptDocuments(segments: makeSegments(45), timeZone: utc)
        var collector = ReceiptCollector()
        let hit = StreamEvent.citation(documentIndex: 0, startBlock: 2, endBlock: 3, quote: " L3 quote ")
        collector.add(hit, documents: docs)
        collector.add(hit, documents: docs)
        collector.add(.citation(documentIndex: 1, startBlock: 0, endBlock: 2, quote: "tail"), documents: docs)
        collector.add(.citation(documentIndex: 9, startBlock: 0, endBlock: 1, quote: "bogus"), documents: docs)
        collector.add(.text("ignored"), documents: docs)
        XCTAssertEqual(collector.receipts, [
            Receipt(id: 0, source: .transcript([2]), quote: "L3 quote"),
            Receipt(id: 1, source: .transcript([40, 41]), quote: "tail"),
        ])
    }
}

final class LedgerTests: XCTestCase {
    func testApplyAddsEntriesWithTranscriptSpeakerAndTime() {
        let segments = makeSegments(10)
        var ledger = Ledger()
        let update = LedgerUpdate(entries: [
            // The model says "Them" but line 2 (segment 1) was spoken by Me; the transcript wins.
            .init(kind: .commitment, speaker: .them, statement: " I will send the deck by Friday. ", line: 2),
        ], conflicts: [])
        ledger.apply(update, range: 0..<10, segments: segments)
        XCTAssertEqual(ledger.entries.count, 1)
        XCTAssertEqual(ledger.entries[0].speaker, .me)
        XCTAssertEqual(ledger.entries[0].segment, 1)
        XCTAssertEqual(ledger.entries[0].time, segments[1].time)
        XCTAssertEqual(ledger.entries[0].statement, "I will send the deck by Friday.")
        XCTAssertEqual(ledger.processedCount, 10)
    }

    func testApplyDropsLinesOutsideTheBatchAndDuplicates() {
        let segments = makeSegments(20)
        var ledger = Ledger()
        ledger.apply(LedgerUpdate(entries: [.init(kind: .number, speaker: .them, statement: "ARR is $1.2M", line: 3)], conflicts: []),
                     range: 0..<10, segments: segments)
        let added = ledger.apply(LedgerUpdate(entries: [
            .init(kind: .number, speaker: .them, statement: "arr is $1.2m!", line: 12),   // duplicate of an existing entry
            .init(kind: .number, speaker: .them, statement: "Burn is $90k", line: 3),      // line before the batch
            .init(kind: .number, speaker: .them, statement: "Team is 14", line: 21),       // line that does not exist
            .init(kind: .number, speaker: .them, statement: "Team is 14", line: 0),        // nonsense line
            .init(kind: .number, speaker: .them, statement: "   ", line: 12),              // empty
            .init(kind: .date, speaker: .them, statement: "Close is March 3", line: 15),   // good
        ], conflicts: [
            .init(line: 15, against: .earlierInCall, earlier: "April (L3)", now: "March 3 (L15)", why: "Different date."),
            .init(line: 15, against: .earlierInCall, earlier: "again", now: "again", why: "repeat of the same clash"),
            .init(line: 99, against: .brief, earlier: "a", now: "b", why: "bad line"),
            .init(line: 16, against: .brief, earlier: "", now: "b", why: "no earlier statement"),
        ]), range: 10..<20, segments: segments)

        XCTAssertEqual(ledger.entries.map(\.statement), ["ARR is $1.2M", "Close is March 3"])
        XCTAssertEqual(ledger.entries.map(\.id), [0, 1])
        XCTAssertEqual(added.count, 1)
        XCTAssertEqual(ledger.conflicts.count, 1)
        XCTAssertEqual(ledger.conflicts[0].segment, 14)
        XCTAssertEqual(ledger.processedCount, 20)
    }

    func testProcessedCountNeverMovesBackAndSkipAdvances() {
        var ledger = Ledger()
        let segments = makeSegments(30)
        ledger.apply(LedgerUpdate(entries: [], conflicts: []), range: 10..<20, segments: segments)
        ledger.apply(LedgerUpdate(entries: [], conflicts: []), range: 0..<5, segments: segments)
        XCTAssertEqual(ledger.processedCount, 20)
        ledger.skip(through: 25)
        XCTAssertEqual(ledger.processedCount, 25)
    }

    func testLedgerRoundTripsThroughJSON() throws {
        var ledger = Ledger()
        ledger.apply(LedgerUpdate(entries: [.init(kind: .ask, speaker: .them, statement: "Send references", line: 1)], conflicts: []),
                     range: 0..<2, segments: makeSegments(2))
        let data = try JSONEncoder().encode(ledger)
        XCTAssertEqual(try JSONDecoder().decode(Ledger.self, from: data), ledger)
    }

    func testPacerWaitsForEnoughSpeechOrTime() {
        let pacer = LedgerPacer()
        let short = [Segment(id: 0, speaker: .them, text: "Hi there", time: t0)]
        XCTAssertNil(pacer.nextBatch(segments: short, processedCount: 0, now: t0.addingTimeInterval(5)))
        XCTAssertEqual(pacer.nextBatch(segments: short, processedCount: 0, now: t0.addingTimeInterval(20)), 0..<1)
        XCTAssertEqual(pacer.nextBatch(segments: short, processedCount: 0, now: t0, force: true), 0..<1)
        XCTAssertNil(pacer.nextBatch(segments: short, processedCount: 1, now: t0.addingTimeInterval(500)))
        XCTAssertNil(pacer.nextBatch(segments: short, processedCount: 1, now: t0, force: true))
        XCTAssertNil(pacer.nextBatch(segments: [], processedCount: 0, now: t0, force: true))

        let long = [Segment(id: 0, speaker: .them, text: String(repeating: "word ", count: 60), time: t0)]
        XCTAssertEqual(pacer.nextBatch(segments: long, processedCount: 0, now: t0), 0..<1)
    }

    func testPacerCapsBatchSize() {
        let pacer = LedgerPacer()
        let segments = makeSegments(100)
        XCTAssertEqual(pacer.nextBatch(segments: segments, processedCount: 10, now: t0.addingTimeInterval(1000)), 10..<40)
        XCTAssertEqual(pacer.nextBatch(segments: segments, processedCount: 90, now: t0.addingTimeInterval(1000)), 90..<100)
    }
}

final class MemoryStoreTests: XCTestCase {
    private func tempRoot() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("aside-tests-\(UUID().uuidString)", isDirectory: true)
    }

    func testSlug() {
        XCTAssertEqual(MemoryStore.slug("Vishal Amin / Crosspoint"), "vishal-amin-crosspoint")
        XCTAssertEqual(MemoryStore.slug("  --Acme, Inc.  "), "acme-inc")
        XCTAssertEqual(MemoryStore.slug("../../etc/passwd"), "etc-passwd")
        XCTAssertEqual(MemoryStore.slug(" / "), "")
        XCTAssertEqual(MemoryStore.slug(""), "")
    }

    func testSaveLoadRoundTripInDateOrderAndPerCounterpart() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MemoryStore(root: root)
        var ledger = Ledger()
        ledger.apply(LedgerUpdate(entries: [
            .init(kind: .commitment, speaker: .them, statement: "Send the deck", line: 2),
            .init(kind: .number, speaker: .them, statement: "ARR is $1.2M", line: 1),
        ], conflicts: []), range: 0..<2, segments: makeSegments(2))

        let second = CallRecord(counterpart: "Acme Inc", startedAt: t0.addingTimeInterval(86_400), notes: "second", entries: ledger.entries, conflicts: [])
        let first = CallRecord(counterpart: "acme, inc.", startedAt: t0, notes: "first", entries: [], conflicts: [])
        let other = CallRecord(counterpart: "Beta LLC", startedAt: t0, notes: "other", entries: [], conflicts: [])
        XCTAssertNotNil(try store.save(second))
        XCTAssertNotNil(try store.save(first))
        XCTAssertNotNil(try store.save(other))
        XCTAssertNil(try store.save(CallRecord(counterpart: "  ", startedAt: t0, notes: "", entries: [], conflicts: [])))

        let loaded = store.load(counterpart: "ACME INC")
        XCTAssertEqual(loaded.map(\.notes), ["first", "second"])
        XCTAssertEqual(loaded[1], second)
        XCTAssertEqual(store.load(counterpart: "nobody"), [])
        XCTAssertEqual(store.load(counterpart: ""), [])

        XCTAssertEqual(MemoryStore.openItems(loaded).map(\.statement), ["Send the deck"])
        let day = Clock.day(second.startedAt, timeZone: utc)
        XCTAssertEqual(MemoryStore.historyLines(loaded, timeZone: utc), [
            "\(day) [commitment] Me: Send the deck",
            "\(day) [number] Them: ARR is $1.2M",
        ])
        XCTAssertEqual(MemoryStore.historyLines(loaded, limit: 1, timeZone: utc).count, 1)
    }

    func testCorruptFilesAreSkipped() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = MemoryStore(root: root)
        try store.save(CallRecord(counterpart: "Acme", startedAt: t0, notes: "ok", entries: [], conflicts: []))
        try Data("not json".utf8).write(to: root.appendingPathComponent("acme/broken.json"))
        XCTAssertEqual(store.load(counterpart: "Acme").map(\.notes), ["ok"])
    }
}

final class ExporterTests: XCTestCase {
    func testMarkdownHasEverySectionAndOneBasedLines() {
        let segments = makeSegments(3)
        var ledger = Ledger()
        ledger.apply(LedgerUpdate(
            entries: [.init(kind: .number, speaker: .them, statement: "Price is $40k", line: 1)],
            conflicts: [.init(line: 3, against: .brief, earlier: "$30k in the brief.", now: "$40k on the call.", why: "Price differs.")]
        ), range: 0..<3, segments: segments)
        let exchanges = [
            Exchange(id: 0, question: "Price?", answer: "$40k.", receipts: [Receipt(id: 0, source: .transcript([0]), quote: "L1 Them: forty")], time: t0),
            Exchange(id: 1, question: "never answered", answer: "", time: t0),
        ]
        let md = Exporter.markdown(counterpart: "Acme", startedAt: t0, notes: "## Summary\nGood call.", ledger: ledger,
                                   exchanges: exchanges, segments: segments, timeZone: utc)
        XCTAssertTrue(md.hasPrefix("# Call with Acme, "))
        for expected in ["## Notes\n\n## Summary\nGood call.", "## Conflicts", "against your brief", "## Ledger", "### Numbers",
                         "- Price is $40k (Them, line 1, ", "## Questions I asked privately", "**Price?**\n\n$40k.",
                         "> L1 Them: forty (line 1)", "## Transcript", "1. **Them** (", "3. **Them** ("] {
            XCTAssertTrue(md.contains(expected), "missing: \(expected)")
        }
        XCTAssertFalse(md.contains("never answered"))
    }

    func testDescribeSources() {
        XCTAssertEqual(Exporter.describe(.transcript([4])), "line 5")
        XCTAssertEqual(Exporter.describe(.transcript([4, 5, 6])), "lines 5 to 7")
        XCTAssertEqual(Exporter.describe(.brief), "your brief")
        XCTAssertEqual(Exporter.describe(.history), "a previous call")
        XCTAssertEqual(Exporter.describe(.live), "said just now")
    }

    func testClockUsesGivenTimeZone() {
        XCTAssertEqual(Clock.string(Date(timeIntervalSince1970: 0), timeZone: utc), "00:00:00")
        XCTAssertEqual(Clock.day(Date(timeIntervalSince1970: 0), timeZone: utc), "1970-01-01")
        XCTAssertEqual(Clock.fileStamp(Date(timeIntervalSince1970: 3660), timeZone: utc), "1970-01-01 0101")
    }
}
