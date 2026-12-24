import AVFoundation
import Foundation
import SwiftUI

enum Speaker: String {
    case me = "Me"
    case them = "Them"
}

struct Segment: Identifiable {
    let id = UUID()
    let speaker: Speaker
    let text: String
    let time: Date
}

struct Exchange: Identifiable {
    let id = UUID()
    let question: String
    var answer: String
    let time: Date
}

/// One call: captures both sides, keeps the running transcript, and talks to Claude.
@MainActor
final class CallSession: ObservableObject {
    @Published var segments: [Segment] = []
    @Published var partialMe = ""
    @Published var partialThem = ""
    @Published var exchanges: [Exchange] = []
    @Published var notes = ""
    @Published var isRunning = false
    @Published var isStarting = false
    @Published var isAsking = false
    @Published var isWritingNotes = false
    @Published var status = "Ready"
    @Published var errorMessage: String?
    @Published var startedAt: Date?
    @Published var savedFile: URL?

    private let mic = MicCapture()
    private let systemAudio = SystemAudioCapture()
    private var micTranscriber: LiveTranscriber?
    private var systemTranscriber: LiveTranscriber?

    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    // MARK: Listening

    func start() async {
        guard !isRunning, !isStarting else { return }
        isStarting = true
        errorMessage = nil
        savedFile = nil
        segments = []
        exchanges = []
        notes = ""
        partialMe = ""
        partialThem = ""
        status = "Starting (the first run downloads Apple's speech model)…"
        defer { isStarting = false }

        guard await MicCapture.requestPermission() else {
            fail(CaptureError.microphoneDenied)
            return
        }

        do {
            let me = LiveTranscriber()
            let them = LiveTranscriber()
            try await me.start(locale: .current, onResult: handler(for: .me), onError: errorHandler())
            try await them.start(locale: .current, onResult: handler(for: .them), onError: errorHandler())
            micTranscriber = me
            systemTranscriber = them

            try mic.start { buffer in me.append(buffer) }
            try systemAudio.start { buffer in them.append(buffer) }

            startedAt = Date()
            isRunning = true
            status = "Listening"
        } catch {
            await teardown()
            fail(error)
        }
    }

    func stop() async {
        guard isRunning else { return }
        status = "Stopping…"
        await teardown()
        isRunning = false
        status = "Writing notes…"
        await writeNotes()
        save()
        status = savedFile == nil ? "Stopped" : "Saved"
    }

    private func teardown() async {
        mic.stop()
        systemAudio.stop()
        await micTranscriber?.stop()
        await systemTranscriber?.stop()
        micTranscriber = nil
        systemTranscriber = nil
        flushPartials()
    }

    private func handler(for speaker: Speaker) -> @Sendable (String, Bool) -> Void {
        { [weak self] text, isFinal in
            Task { @MainActor in self?.receive(text, isFinal: isFinal, from: speaker) }
        }
    }

    private func errorHandler() -> @Sendable (Error) -> Void {
        { [weak self] error in
            Task { @MainActor in self?.fail(error) }
        }
    }

    private func receive(_ text: String, isFinal: Bool, from speaker: Speaker) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isFinal {
            if !trimmed.isEmpty {
                segments.append(Segment(speaker: speaker, text: trimmed, time: Date()))
            }
            if speaker == .me { partialMe = "" } else { partialThem = "" }
        } else {
            if speaker == .me { partialMe = trimmed } else { partialThem = trimmed }
        }
    }

    private func flushPartials() {
        if !partialMe.isEmpty { segments.append(Segment(speaker: .me, text: partialMe, time: Date())) }
        if !partialThem.isEmpty { segments.append(Segment(speaker: .them, text: partialThem, time: Date())) }
        partialMe = ""
        partialThem = ""
    }

    private func fail(_ error: Error) {
        errorMessage = error.localizedDescription
        status = "Error"
    }

    // MARK: Transcript text

    var transcriptText: String {
        var lines = segments.map { "[\(Self.clock.string(from: $0.time))] \($0.speaker.rawValue): \($0.text)" }
        if !partialThem.isEmpty { lines.append("[now, still speaking] Them: \(partialThem)") }
        if !partialMe.isEmpty { lines.append("[now, still speaking] Me: \(partialMe)") }
        return lines.joined(separator: "\n")
    }

    // MARK: Claude

    private func client() -> ClaudeClient {
        let stored = UserDefaults.standard.string(forKey: "model") ?? ClaudeModel.opus.rawValue
        return ClaudeClient(
            apiKey: Keychain.loadAPIKey() ?? "",
            model: ClaudeModel(rawValue: stored) ?? .opus
        )
    }

    private static let askSystem = """
    You are a silent aide to one person ("Me") who is on a live call right now. They type a \
    private question to you instead of interrupting the call. They can only glance at your \
    answer for a second or two, so reply in one to three short sentences, or a few short \
    bullets when they ask for a list. Lead with the answer itself.

    You receive the live transcript so far. "Me" is the person you are helping; "Them" is \
    everyone else on the call, mixed together. The transcript comes from automatic speech \
    recognition, so expect misheard words and names and read through them.

    Answer from the transcript when the answer is there, and quote the exact figure, name or \
    date that was said. When the transcript does not contain the answer, say so in a few \
    words and then answer from your own knowledge if you can, so the person knows which \
    parts were said on the call and which come from you.
    """

    func ask(_ question: String) async {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isAsking else { return }
        isAsking = true
        errorMessage = nil
        defer { isAsking = false }

        var prior = ""
        if !exchanges.isEmpty {
            prior = "\n\nEarlier private questions in this call:\n" + exchanges.suffix(6).map {
                "Q: \($0.question)\nA: \($0.answer)"
            }.joined(separator: "\n\n")
        }
        let transcript = transcriptText.isEmpty ? "(nothing has been said yet)" : transcriptText
        let user = """
        <transcript>
        \(transcript)
        </transcript>

        Current time: \(Self.clock.string(from: Date()))\(prior)

        Question: \(q)
        """

        exchanges.append(Exchange(question: q, answer: "", time: Date()))
        let index = exchanges.count - 1
        do {
            try await client().stream(system: Self.askSystem, user: user, effort: "low", maxTokens: 4000) { [weak self] piece in
                self?.exchanges[index].answer += piece
            }
        } catch {
            if exchanges[index].answer.isEmpty { exchanges[index].answer = "(no answer)" }
            fail(error)
        }
    }

    private static let notesSystem = """
    You write the notes for a call from its transcript. The reader is the person labeled "Me", \
    who was on the call and will use these notes later to remember what was agreed and to \
    follow up. "Them" is everyone else, mixed together. The transcript comes from automatic \
    speech recognition, so expect misheard words; where a name or number looks garbled, keep \
    your best reading and mark it with (?).

    Write Markdown with these sections, leaving out any that have nothing in them: \
    Summary (three sentences at most), Key points, Decisions, Action items (who owes what, \
    with dates that were said), Open questions, Numbers and names mentioned. Include only \
    what was said on the call.
    """

    func writeNotes() async {
        guard !isWritingNotes else { return }
        guard !segments.isEmpty else {
            notes = "Nothing was transcribed."
            return
        }
        isWritingNotes = true
        defer { isWritingNotes = false }
        let previous = notes
        notes = ""
        do {
            try await client().stream(
                system: Self.notesSystem,
                user: "<transcript>\n\(transcriptText)\n</transcript>\n\nWrite the notes.",
                effort: "medium",
                maxTokens: 16000
            ) { [weak self] piece in
                self?.notes += piece
            }
        } catch {
            if notes.isEmpty { notes = previous }
            fail(error)
        }
    }

    // MARK: Saving

    /// Saves notes, private Q&A and the transcript as one Markdown file. Audio is never stored.
    private func save() {
        guard !segments.isEmpty else { return }
        let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Aside", isDirectory: true)
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HHmm"
        let file = folder.appendingPathComponent("\(stamp.string(from: startedAt ?? Date())) Call.md")

        var text = "# Call \(stamp.string(from: startedAt ?? Date()))\n\n## Notes\n\n\(notes)\n"
        if !exchanges.isEmpty {
            text += "\n## Questions I asked privately\n\n"
            text += exchanges.map { "**\($0.question)**\n\n\($0.answer)" }.joined(separator: "\n\n")
            text += "\n"
        }
        text += "\n## Transcript\n\n" + segments.map {
            "**\($0.speaker.rawValue)** (\(Self.clock.string(from: $0.time))): \($0.text)"
        }.joined(separator: "\n\n") + "\n"

        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
            savedFile = file
        } catch {
            fail(error)
        }
    }
}
