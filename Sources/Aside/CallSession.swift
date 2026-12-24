import AsideCore
import AVFoundation
import Foundation
import SwiftUI

/// Connects the Mac-only parts (microphone, system audio, speech-to-text) to the
/// CallEngine, which holds the call's state and talks to Claude.
@MainActor
final class CallSession: ObservableObject {
    let engine: CallEngine

    @Published var isRunning = false
    @Published var isBusy = false
    @Published var status = "Ready"
    @Published var savedFile: URL?
    /// Set when only the other side is being transcribed.
    @Published var micUnavailable = false

    /// One-line description of the loaded reference files.
    @Published var knowledgeSummary = "Loading…"
    @Published var knowledgeFolder = KnowledgeLoader.folder()

    private let mic = MicCapture()
    private let systemAudio = SystemAudioCapture()
    private var micTranscriber: LiveTranscriber?
    private var systemTranscriber: LiveTranscriber?
    private var ledgerLoop: Task<Void, Never>?

    static let documentsFolder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Aside", isDirectory: true)
    static let memoryFolder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Aside/Memory", isDirectory: true)

    init() {
        engine = CallEngine(transport: URLSessionTransport(), memory: MemoryStore(root: Self.memoryFolder))
        engine.onChange = { [weak self] in self?.objectWillChange.send() }
    }

    /// Re-reads the knowledge folder. Called at launch, when the folder changes, and at the start of each call.
    func reloadKnowledge() async {
        let base = await KnowledgeLoader.load(from: knowledgeFolder)
        engine.knowledge = base
        knowledgeSummary = base.summary
    }

    func chooseKnowledgeFolder() async {
        guard let url = KnowledgeLoader.chooseFolder() else { return }
        knowledgeFolder = url
        await reloadKnowledge()
    }

    private func applySettings() {
        let defaults = UserDefaults.standard
        engine.askModel = ClaudeModel(rawValue: defaults.string(forKey: "model") ?? "") ?? .opus
        engine.ledgerModel = ClaudeModel(rawValue: defaults.string(forKey: "ledgerModel") ?? "") ?? .haiku
    }

    // MARK: Listening

    func start(counterpart: String, brief: String) async {
        guard !isRunning, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        savedFile = nil
        micUnavailable = false
        status = "Starting (the first run downloads Apple's speech model)…"

        applySettings()
        await reloadKnowledge()
        engine.counterpart = counterpart
        engine.brief = brief
        engine.begin()

        do {
            // The other side first: it is the part that cannot be recovered any other way.
            let them = LiveTranscriber()
            try await them.start(locale: .current, onResult: handler(for: .them), onError: errorHandler())
            systemTranscriber = them
            try systemAudio.start { buffer in them.append(buffer) }
        } catch {
            await teardown()
            engine.reportError(error.localizedDescription)
            status = "Error"
            return
        }

        // Your own side. If this part fails the call is still worth capturing.
        do {
            guard await MicCapture.requestPermission() else { throw CaptureError.microphoneDenied }
            let me = LiveTranscriber()
            try await me.start(locale: .current, onResult: handler(for: .me), onError: errorHandler())
            micTranscriber = me
            try mic.start { buffer in me.append(buffer) }
        } catch {
            mic.stop()
            await micTranscriber?.stop()
            micTranscriber = nil
            micUnavailable = true
            engine.reportError("Your own side is not being transcribed: \(error.localizedDescription)")
        }

        isRunning = true
        status = "Listening"
        ledgerLoop = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(4))
                guard let self, !Task.isCancelled else { return }
                await self.engine.ledgerTick()
            }
        }
    }

    func stop() async {
        guard isRunning, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        status = "Stopping…"
        ledgerLoop?.cancel()
        ledgerLoop = nil
        await teardown()
        isRunning = false
        status = "Finishing the ledger and writing notes…"
        savedFile = await engine.finish(exportFolder: Self.documentsFolder)
        status = savedFile == nil ? "Stopped" : "Saved"
    }

    private func teardown() async {
        mic.stop()
        systemAudio.stop()
        await micTranscriber?.stop()
        await systemTranscriber?.stop()
        micTranscriber = nil
        systemTranscriber = nil
    }

    private func handler(for speaker: Speaker) -> @Sendable (String, Bool) -> Void {
        { [weak self] text, isFinal in
            Task { @MainActor in self?.engine.receive(text, isFinal: isFinal, from: speaker) }
        }
    }

    private func errorHandler() -> @Sendable (Error) -> Void {
        { [weak self] error in
            Task { @MainActor in self?.engine.reportError(error.localizedDescription) }
        }
    }

    // MARK: Claude

    func ask(_ question: String) async {
        applySettings()
        await engine.ask(question)
    }

    func writeNotes() async {
        applySettings()
        await engine.ledgerTick(force: true)
        await engine.writeNotes()
    }
}
