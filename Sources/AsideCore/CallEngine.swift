import Foundation

/// Sends one request to the Claude API and reports the streamed events.
/// The app implements this with URLSession; tests implement it with canned replies.
public protocol ClaudeTransport: Sendable {
    func send(_ request: APIRequest, onEvent: @escaping @MainActor (StreamEvent) -> Void) async throws
}

public enum EngineError: LocalizedError, Equatable {
    case refused
    case api(String)
    case incomplete(String)

    public var errorDescription: String? {
        switch self {
        case .refused: return "Claude declined to answer this one."
        case .api(let message): return "Claude API error: \(message)"
        case .incomplete(let reason): return "Claude's reply was cut short (\(reason))."
        }
    }
}

/// Everything about one call that is not audio or UI: the transcript, private questions,
/// the ledger, notes, and memory of earlier calls. It has no Apple-only dependencies,
/// so the whole flow is tested without a Mac.
@MainActor
public final class CallEngine {
    // Set before `begin()`.
    public var counterpart = ""
    public var brief = ""
    /// The user's reference files, sent with every question. Not used by the ledger.
    public var knowledge = KnowledgeBase()
    public var askModel = ClaudeModel.opus
    public var ledgerModel = ClaudeModel.haiku

    // State the UI shows.
    public private(set) var segments: [Segment] = []
    public private(set) var partialMe = ""
    public private(set) var partialThem = ""
    public private(set) var exchanges: [Exchange] = []
    public private(set) var ledger = Ledger()
    public private(set) var notes = ""
    public private(set) var history: [String] = []
    public private(set) var openItems: [LedgerEntry] = []
    /// Conflicts the user has not dismissed yet, newest last.
    public private(set) var alerts: [Conflict] = []
    public private(set) var lastError: String?
    public private(set) var isAsking = false
    public private(set) var isWritingNotes = false
    public private(set) var isUpdatingLedger = false
    public private(set) var startedAt: Date?

    /// Called after every state change so the UI can refresh.
    public var onChange: (() -> Void)?

    private let transport: ClaudeTransport
    private let memory: MemoryStore
    private let now: @Sendable () -> Date
    private let timeZone: TimeZone
    private let pacer = LedgerPacer()
    private var ledgerFailures = 0

    public init(
        transport: ClaudeTransport,
        memory: MemoryStore,
        timeZone: TimeZone = .current,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.transport = transport
        self.memory = memory
        self.timeZone = timeZone
        self.now = now
    }

    private func changed() { onChange?() }

    // MARK: Lifecycle

    /// Starts a new call: clears the previous one and loads what is remembered about this counterpart.
    public func begin() {
        segments = []
        partialMe = ""
        partialThem = ""
        exchanges = []
        ledger = Ledger()
        notes = ""
        alerts = []
        lastError = nil
        ledgerFailures = 0
        startedAt = now()
        let past = memory.load(counterpart: counterpart)
        history = MemoryStore.historyLines(past, timeZone: timeZone)
        openItems = MemoryStore.openItems(past)
        changed()
    }

    /// What is remembered about a counterpart, for showing before the call starts.
    public func preview(counterpart name: String) -> (calls: Int, openItems: [LedgerEntry]) {
        let past = memory.load(counterpart: name)
        return (past.count, MemoryStore.openItems(past))
    }

    // MARK: Transcript

    /// Takes one speech-recognition result. Partial text replaces the previous partial
    /// for that speaker; final text becomes a numbered transcript line.
    public func receive(_ text: String, isFinal: Bool, from speaker: Speaker) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal {
            if !trimmed.isEmpty {
                segments.append(Segment(id: segments.count, speaker: speaker, text: trimmed, time: now()))
            }
            if speaker == .me { partialMe = "" } else { partialThem = "" }
        } else {
            if speaker == .me { partialMe = trimmed } else { partialThem = trimmed }
        }
        changed()
    }

    /// Turns any unfinished speech into transcript lines (used when the call stops).
    public func flushPartials() {
        if !partialThem.isEmpty { receive(partialThem, isFinal: true, from: .them) }
        if !partialMe.isEmpty { receive(partialMe, isFinal: true, from: .me) }
    }

    public func reportError(_ message: String) {
        lastError = message
        changed()
    }

    public func clearError() {
        lastError = nil
        changed()
    }

    public func dismissAlert(_ id: Int) {
        alerts.removeAll { $0.id == id }
        changed()
    }

    // MARK: Ask

    /// Answers a private question from the call so far. The answer streams into the newest
    /// exchange; receipts point at the exact lines it rests on.
    public func ask(_ question: String) async {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isAsking else { return }
        isAsking = true
        lastError = nil

        // Freeze the documents now: citations refer to this exact layout even if the call moves on.
        let documents = TranscriptDocuments(
            segments: segments, partialThem: partialThem, partialMe: partialMe,
            brief: brief, history: history, knowledge: knowledge, timeZone: timeZone
        )
        let request = Requests.ask(model: askModel, documents: documents, question: q,
                                   prior: exchanges, now: now(), timeZone: timeZone)
        let index = exchanges.count
        exchanges.append(Exchange(id: index, question: q, time: now()))
        changed()

        var collector = ReceiptCollector()
        var stop: String?
        var streamError: String?
        do {
            try await transport.send(request) { [weak self] event in
                guard let self else { return }
                switch event {
                case .text(let piece):
                    self.exchanges[index].answer += piece
                case .citation:
                    collector.add(event, documents: documents)
                    self.exchanges[index].receipts = collector.receipts
                case .stop(let reason):
                    stop = reason
                case .error(let message):
                    streamError = message
                }
                self.changed()
            }
            if let streamError { throw EngineError.api(streamError) }
            if stop == "refusal" { throw EngineError.refused }
        } catch {
            if exchanges[index].answer.isEmpty { exchanges[index].answer = "(no answer)" }
            lastError = error.localizedDescription
        }
        isAsking = false
        changed()
    }

    // MARK: Ledger

    /// Runs one ledger pass if enough new speech has built up (or `force` is set).
    /// Returns true when a pass ran and was applied.
    @discardableResult
    public func ledgerTick(force: Bool = false) async -> Bool {
        guard !isUpdatingLedger,
              let range = pacer.nextBatch(segments: segments, processedCount: ledger.processedCount, now: now(), force: force)
        else { return false }
        isUpdatingLedger = true
        changed()
        defer {
            isUpdatingLedger = false
            changed()
        }

        let snapshot = segments
        let request = Requests.ledger(model: ledgerModel, ledger: ledger, segments: snapshot, range: range,
                                      brief: brief, history: history, timeZone: timeZone)
        var json = ""
        var stop: String?
        var streamError: String?
        do {
            try await transport.send(request) { event in
                switch event {
                case .text(let piece): json += piece
                case .stop(let reason): stop = reason
                case .error(let message): streamError = message
                case .citation: break
                }
            }
            if let streamError { throw EngineError.api(streamError) }
            if stop == "refusal" { throw EngineError.refused }
            // Only a reply that ended normally is guaranteed to match the schema.
            guard stop == "end_turn" else { throw EngineError.incomplete(stop ?? "no stop reason") }
            let update = try LedgerUpdate.decode(json)
            let added = ledger.apply(update, range: range, segments: snapshot)
            alerts.append(contentsOf: added)
            ledgerFailures = 0
            return true
        } catch {
            ledgerFailures += 1
            if ledgerFailures >= 2 {
                // Do not get stuck on one batch forever: note it and move on.
                ledger.skip(through: range.upperBound)
                ledgerFailures = 0
                lastError = "Ledger skipped lines \(range.lowerBound + 1) to \(range.upperBound): \(error.localizedDescription)"
            }
            return false
        }
    }

    /// Processes every remaining line. Used when the call stops.
    public func drainLedger() async {
        var guardCount = 0
        while ledger.processedCount < segments.count, guardCount < 1000 {
            guardCount += 1
            await ledgerTick(force: true)
        }
    }

    // MARK: Notes

    public func writeNotes() async {
        guard !isWritingNotes else { return }
        guard !segments.isEmpty else {
            notes = "Nothing was transcribed."
            changed()
            return
        }
        isWritingNotes = true
        let previous = notes
        notes = ""
        changed()

        var stop: String?
        var streamError: String?
        do {
            let request = Requests.notes(model: askModel, segments: segments, ledger: ledger, timeZone: timeZone)
            try await transport.send(request) { [weak self] event in
                guard let self else { return }
                switch event {
                case .text(let piece): self.notes += piece
                case .stop(let reason): stop = reason
                case .error(let message): streamError = message
                case .citation: break
                }
                self.changed()
            }
            if let streamError { throw EngineError.api(streamError) }
            if stop == "refusal" { throw EngineError.refused }
        } catch {
            if notes.isEmpty { notes = previous }
            lastError = error.localizedDescription
        }
        isWritingNotes = false
        changed()
    }

    // MARK: Finish

    /// Ends the call: finishes the ledger, writes notes, saves the Markdown file into
    /// `folder`, and remembers the call for next time. Returns the saved file.
    @discardableResult
    public func finish(exportFolder folder: URL) async -> URL? {
        flushPartials()
        guard !segments.isEmpty else { return nil }
        await drainLedger()
        await writeNotes()

        let started = startedAt ?? now()
        let name = counterpart.trimmingCharacters(in: .whitespacesAndNewlines)
        let markdown = Exporter.markdown(counterpart: name, startedAt: started, notes: notes, ledger: ledger,
                                         exchanges: exchanges, segments: segments, timeZone: timeZone)
        let slug = MemoryStore.slug(name)
        let fileName = "\(Clock.fileStamp(started, timeZone: timeZone)) \(slug.isEmpty ? "call" : slug).md"
        let file = folder.appendingPathComponent(fileName)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try markdown.write(to: file, atomically: true, encoding: .utf8)
            try memory.save(CallRecord(counterpart: name, startedAt: started, notes: notes,
                                       entries: ledger.entries, conflicts: ledger.conflicts))
            changed()
            return file
        } catch {
            lastError = "Could not save the call: \(error.localizedDescription)"
            changed()
            return nil
        }
    }
}
