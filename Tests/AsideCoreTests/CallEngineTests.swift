import Foundation
import XCTest
@testable import AsideCore

private let utc = TimeZone(identifier: "UTC")!

/// Plays back canned API replies and records every request it was sent.
private final class FakeTransport: ClaudeTransport, @unchecked Sendable {
    enum Kind { case ask, ledger, notes }
    struct Failure: Error, LocalizedError { var errorDescription: String? { "network down" } }

    var askReplies: [[StreamEvent]] = []
    var ledgerReplies: [Result<[StreamEvent], Error>] = []
    var notesReply: [StreamEvent] = [.text("## Summary\nDone."), .stop(reason: "end_turn")]
    var failAsk = false
    private(set) var requests: [(kind: Kind, body: [String: Any])] = []

    func count(_ kind: Kind) -> Int { requests.filter { $0.kind == kind }.count }

    func send(_ request: APIRequest, onEvent: @escaping @MainActor (StreamEvent) -> Void) async throws {
        // Round-trip through JSON exactly as the real transport would send it.
        let body = try JSONSerialization.jsonObject(with: request.data()) as! [String: Any]
        let system = ((body["system"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        let kind: Kind = system == Prompts.ask ? .ask : (system == Prompts.ledger ? .ledger : .notes)
        requests.append((kind, body))

        let events: [StreamEvent]
        switch kind {
        case .ask:
            if failAsk { throw Failure() }
            events = askReplies.isEmpty ? [.text("ok"), .stop(reason: "end_turn")] : askReplies.removeFirst()
        case .ledger:
            let reply = ledgerReplies.isEmpty
                ? .success([.text(#"{"entries":[],"conflicts":[]}"#), .stop(reason: "end_turn")])
                : ledgerReplies.removeFirst()
            events = try reply.get()
        case .notes:
            events = notesReply
        }
        for event in events { await onEvent(event) }
    }
}

@MainActor
final class CallEngineTests: XCTestCase {
    private var root: URL!
    private var clock: TestClock!

    private final class TestClock: @unchecked Sendable {
        var date = Date(timeIntervalSince1970: 1_798_142_400)
    }

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("aside-engine-\(UUID().uuidString)", isDirectory: true)
        clock = TestClock()
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeEngine(_ transport: FakeTransport) -> CallEngine {
        let clock = self.clock!
        return CallEngine(transport: transport, memory: MemoryStore(root: root.appendingPathComponent("memory")),
                          timeZone: utc, now: { clock.date })
    }

    private func speak(_ engine: CallEngine, _ speaker: Speaker, _ text: String) {
        engine.receive(text, isFinal: true, from: speaker)
        clock.date.addTimeInterval(4)
    }

    func testReceiveBuildsNumberedLinesAndReplacesPartials() {
        let engine = makeEngine(FakeTransport())
        var changes = 0
        engine.onChange = { changes += 1 }
        engine.begin()
        engine.receive("we are at", isFinal: false, from: .them)
        engine.receive("we are at one point", isFinal: false, from: .them)
        XCTAssertEqual(engine.partialThem, "we are at one point")
        XCTAssertTrue(engine.segments.isEmpty)
        engine.receive(" We are at 1.2 million ARR. ", isFinal: true, from: .them)
        engine.receive("   ", isFinal: true, from: .me)
        engine.receive("Got it.", isFinal: true, from: .me)
        XCTAssertEqual(engine.partialThem, "")
        XCTAssertEqual(engine.segments.map(\.id), [0, 1])
        XCTAssertEqual(engine.segments.map(\.text), ["We are at 1.2 million ARR.", "Got it."])
        XCTAssertEqual(engine.segments.map(\.speaker), [.them, .me])
        XCTAssertGreaterThanOrEqual(changes, 6)

        engine.receive("and one more", isFinal: false, from: .me)
        engine.flushPartials()
        XCTAssertEqual(engine.segments.last?.text, "and one more")
        XCTAssertEqual(engine.partialMe, "")
    }

    func testAskStreamsAnswerAndResolvesReceiptsToLines() async throws {
        let transport = FakeTransport()
        let engine = makeEngine(transport)
        engine.brief = "Goal: learn their ARR."
        engine.begin()
        speak(engine, .them, "We are at 1.2 million ARR.")
        speak(engine, .me, "Got it.")
        engine.receive("and we plan", isFinal: false, from: .them)

        // Documents: 0 = brief, 1 = tail (2 finished lines + 1 unfinished).
        transport.askReplies = [[
            .text("They said "), .text("$1.2M ARR."),
            .citation(documentIndex: 1, startBlock: 0, endBlock: 1, quote: "L1 [..] Them: We are at 1.2 million ARR."),
            .citation(documentIndex: 0, startBlock: 0, endBlock: 1, quote: "Goal: learn their ARR."),
            .citation(documentIndex: 1, startBlock: 2, endBlock: 3, quote: "and we plan"),
            .citation(documentIndex: 7, startBlock: 0, endBlock: 1, quote: "does not exist"),
            .stop(reason: "end_turn"),
        ]]
        await engine.ask("  What is their ARR? ")

        XCTAssertFalse(engine.isAsking)
        XCTAssertNil(engine.lastError)
        XCTAssertEqual(engine.exchanges.count, 1)
        XCTAssertEqual(engine.exchanges[0].question, "What is their ARR?")
        XCTAssertEqual(engine.exchanges[0].answer, "They said $1.2M ARR.")
        XCTAssertEqual(engine.exchanges[0].receipts.map(\.source), [.transcript([0]), .brief, .live])

        let content = ((transport.requests[0].body["messages"] as! [[String: Any]])[0]["content"] as! [[String: Any]])
        XCTAssertEqual(content.map { $0["type"] as? String }, ["document", "document", "text"])
        XCTAssertEqual(content[0]["title"] as? String, "Prep brief")
        let tail = (content[1]["source"] as! [String: Any])["content"] as! [[String: Any]]
        XCTAssertEqual(tail.count, 3)
        XCTAssertEqual(tail[2]["text"] as? String, "[now, still speaking] Them: and we plan")
    }

    func testSecondQuestionCarriesTheFirstAnswer() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport)
        engine.begin()
        speak(engine, .them, "Hello.")
        transport.askReplies = [[.text("First answer."), .stop(reason: "end_turn")]]
        await engine.ask("One?")
        await engine.ask("Two?")
        let content = ((transport.requests[1].body["messages"] as! [[String: Any]])[0]["content"] as! [[String: Any]])
        let text = content.last?["text"] as? String ?? ""
        XCTAssertTrue(text.contains("Q: One?\nA: First answer."))
        XCTAssertTrue(text.hasSuffix("Question: Two?"))
        XCTAssertEqual(engine.exchanges.map(\.id), [0, 1])
    }

    func testAskFailureIsReportedAndDoesNotStick() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport)
        engine.begin()
        transport.failAsk = true
        await engine.ask("Anything?")
        XCTAssertEqual(engine.exchanges[0].answer, "(no answer)")
        XCTAssertEqual(engine.lastError, "network down")
        XCTAssertFalse(engine.isAsking)

        transport.failAsk = false
        await engine.ask("Again?")
        XCTAssertNil(engine.lastError)
        XCTAssertEqual(engine.exchanges[1].answer, "ok")
    }

    func testAskRefusalAndStreamErrorAndBlankQuestion() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport)
        engine.begin()
        await engine.ask("   ")
        XCTAssertTrue(engine.exchanges.isEmpty)
        XCTAssertTrue(transport.requests.isEmpty)

        transport.askReplies = [[.stop(reason: "refusal")], [.text("part"), .error("Overloaded")]]
        await engine.ask("Q1")
        XCTAssertEqual(engine.lastError, "Claude declined to answer this one.")
        XCTAssertEqual(engine.exchanges[0].answer, "(no answer)")
        await engine.ask("Q2")
        XCTAssertEqual(engine.lastError, "Claude API error: Overloaded")
        XCTAssertEqual(engine.exchanges[1].answer, "part") // keeps what arrived
    }

    func testLedgerWaitsThenRecordsEntriesAndRaisesConflictAlert() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport)
        engine.begin()
        speak(engine, .them, "ARR is 1.2 million.")
        let ranEarly = await engine.ledgerTick()
        XCTAssertFalse(ranEarly)
        XCTAssertEqual(transport.count(.ledger), 0)

        clock.date.addTimeInterval(30)
        transport.ledgerReplies = [.success([
            .text(#"{"entries":[{"kind":"number","speaker":"Them","statement":"ARR is $1.2M","line":1}],"#),
            .text(#""conflicts":[]}"#), .stop(reason: "end_turn"),
        ])]
        let ran = await engine.ledgerTick()
        XCTAssertTrue(ran)
        XCTAssertEqual(engine.ledger.entries.map(\.statement), ["ARR is $1.2M"])
        XCTAssertEqual(engine.ledger.processedCount, 1)
        XCTAssertTrue(engine.alerts.isEmpty)

        speak(engine, .them, "So with ARR around two million we are raising.")
        clock.date.addTimeInterval(30)
        transport.ledgerReplies = [.success([.text("""
        {"entries":[{"kind":"number","speaker":"Them","statement":"ARR is about $2M","line":2}],
         "conflicts":[{"line":2,"against":"earlier_in_call","earlier":"ARR is $1.2M (L1)","now":"ARR around $2M (L2)","why":"Two different ARR figures."}]}
        """), .stop(reason: "end_turn")])]
        await engine.ledgerTick()
        XCTAssertEqual(engine.ledger.entries.count, 2)
        XCTAssertEqual(engine.alerts.count, 1)
        XCTAssertEqual(engine.alerts[0].segment, 1)
        XCTAssertEqual(engine.alerts[0].against, .earlierInCall)

        // The second request showed the model the first entry and only the new line as new.
        let text = (((transport.requests.last!.body["messages"] as! [[String: Any]])[0]["content"] as! [[String: Any]]).last!["text"] as! String)
        XCTAssertTrue(text.contains("E1 [number] Them (L1): ARR is $1.2M"))
        XCTAssertTrue(text.contains("<new_lines>\nL2 ["))
        XCTAssertFalse(text.contains("<new_lines>\nL1 ["))

        engine.dismissAlert(engine.alerts[0].id)
        XCTAssertTrue(engine.alerts.isEmpty)
        XCTAssertEqual(engine.ledger.conflicts.count, 1) // dismissing an alert keeps the record
    }

    func testLedgerRetriesOnceThenSkipsABadBatch() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport)
        engine.begin()
        speak(engine, .them, "Something.")
        transport.ledgerReplies = [
            .success([.text(#"{"entries":["#), .stop(reason: "max_tokens")]),   // cut off
            .success([.text("not json"), .stop(reason: "end_turn")]),          // malformed
        ]
        let first = await engine.ledgerTick(force: true)
        XCTAssertFalse(first)
        XCTAssertEqual(engine.ledger.processedCount, 0)
        XCTAssertNil(engine.lastError)
        let second = await engine.ledgerTick(force: true)
        XCTAssertFalse(second)
        XCTAssertEqual(engine.ledger.processedCount, 1)
        XCTAssertNotNil(engine.lastError)
        XCTAssertTrue(engine.lastError!.hasPrefix("Ledger skipped lines 1 to 1"))
        XCTAssertFalse(engine.isUpdatingLedger)
    }

    func testFinishDrainsLedgerWritesNotesExportsAndRemembers() async throws {
        let transport = FakeTransport()
        let engine = makeEngine(transport)
        engine.counterpart = "Acme / Dana"
        engine.begin()
        for i in 0..<65 { speak(engine, i % 2 == 0 ? .them : .me, "Statement \(i + 1).") }
        engine.receive("trailing words", isFinal: false, from: .them)
        transport.ledgerReplies = [.success([
            .text(#"{"entries":[{"kind":"commitment","speaker":"Them","statement":"Dana will send the data room link","line":3}],"conflicts":[]}"#),
            .stop(reason: "end_turn"),
        ])]

        let folder = root.appendingPathComponent("export")
        let file = await engine.finish(exportFolder: folder)

        XCTAssertEqual(engine.segments.count, 66) // the unfinished speech became a line
        XCTAssertEqual(engine.ledger.processedCount, 66)
        XCTAssertEqual(transport.count(.ledger), 3) // batches of 30, 30, 6
        XCTAssertEqual(transport.count(.notes), 1)
        XCTAssertEqual(engine.notes, "## Summary\nDone.")
        XCTAssertNil(engine.lastError)

        let saved = try XCTUnwrap(file)
        XCTAssertTrue(saved.lastPathComponent.hasSuffix(" acme-dana.md"))
        let markdown = try String(contentsOf: saved, encoding: .utf8)
        XCTAssertTrue(markdown.contains("# Call with Acme / Dana"))
        XCTAssertTrue(markdown.contains("Dana will send the data room link (Them, line 3"))
        XCTAssertTrue(markdown.contains("66. **Them**"))

        // A later call with the same people starts with that memory.
        let nextTransport = FakeTransport()
        let next = makeEngine(nextTransport)
        XCTAssertEqual(next.preview(counterpart: "acme dana").calls, 1)
        next.counterpart = "ACME, Dana"
        next.begin()
        XCTAssertEqual(next.openItems.map(\.statement), ["Dana will send the data room link"])
        XCTAssertEqual(next.history.count, 1)
        XCTAssertTrue(next.history[0].hasSuffix("[commitment] Them: Dana will send the data room link"))
        XCTAssertTrue(next.segments.isEmpty)

        await next.ask("What did they owe me?")
        let content = ((nextTransport.requests[0].body["messages"] as! [[String: Any]])[0]["content"] as! [[String: Any]])
        XCTAssertEqual(content.first?["title"] as? String, "Earlier calls with the same people")

        // A different counterpart sees none of it.
        let other = makeEngine(FakeTransport())
        other.counterpart = "Someone Else"
        other.begin()
        XCTAssertTrue(other.history.isEmpty)
    }

    func testAskSendsKnowledgeAndResolvesReceiptsToFiles() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport)
        engine.knowledge = KnowledgeBase(files: [
            KnowledgeFile(title: "Plaud - Acme intro call.md", text: "Dana said ARR was $900k.", modified: clock.date),
        ])
        engine.begin()
        speak(engine, .them, "Our ARR is 1.2 million.")
        transport.askReplies = [[
            .text("Your Plaud notes from the intro call say $900k; today they said $1.2M."),
            .citation(documentIndex: 0, startBlock: 0, endBlock: 1, quote: "Dana said ARR was $900k."),
            .citation(documentIndex: 1, startBlock: 0, endBlock: 1, quote: "L1 Them: Our ARR is 1.2 million."),
            .stop(reason: "end_turn"),
        ]]
        await engine.ask("Has their ARR changed since we first spoke?")
        XCTAssertEqual(engine.exchanges[0].receipts.map(\.source), [.knowledge("Plaud - Acme intro call.md"), .transcript([0])])
        let content = ((transport.requests[0].body["messages"] as! [[String: Any]])[0]["content"] as! [[String: Any]])
        XCTAssertEqual(content[0]["title"] as? String, "Plaud - Acme intro call.md")
        XCTAssertEqual((content[0]["cache_control"] as? [String: Any])?["ttl"] as? String, "1h")

        // The ledger does not carry the reference files.
        await engine.ledgerTick(force: true)
        let ledgerText = "\(transport.requests[1].body)"
        XCTAssertFalse(ledgerText.contains("900k"))
    }

    func testFinishWithNothingSaidSavesNothing() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport)
        engine.counterpart = "Acme"
        engine.begin()
        let file = await engine.finish(exportFolder: root.appendingPathComponent("export"))
        XCTAssertNil(file)
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertEqual(engine.preview(counterpart: "Acme").calls, 0)
    }

    func testCallWithoutCounterpartExportsButIsNotRemembered() async throws {
        let engine = makeEngine(FakeTransport())
        engine.begin()
        speak(engine, .them, "Hello there.")
        let file = await engine.finish(exportFolder: root.appendingPathComponent("export"))
        XCTAssertTrue(try XCTUnwrap(file).lastPathComponent.hasSuffix(" call.md"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("memory").path))
    }

    func testBeginResetsEverything() async {
        let transport = FakeTransport()
        let engine = makeEngine(transport)
        engine.begin()
        speak(engine, .them, "Hello.")
        await engine.ask("Hi?")
        await engine.ledgerTick(force: true)
        engine.reportError("x")
        engine.begin()
        XCTAssertTrue(engine.segments.isEmpty)
        XCTAssertTrue(engine.exchanges.isEmpty)
        XCTAssertEqual(engine.ledger, Ledger())
        XCTAssertNil(engine.lastError)
        XCTAssertEqual(engine.notes, "")
    }
}
