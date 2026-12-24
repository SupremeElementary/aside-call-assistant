import AppKit
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var session: CallSession
    @AppStorage("alwaysOnTop") private var alwaysOnTop = true
    @State private var tab = Tab.ask
    @State private var question = ""
    @State private var showSettings = false
    @FocusState private var askFocused: Bool

    enum Tab: String, CaseIterable {
        case ask = "Ask"
        case transcript = "Transcript"
        case notes = "Notes"
    }

    private let quickPrompts = [
        "What did I miss in the last two minutes?",
        "What was I just asked?",
        "Action items so far?",
    ]

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let error = session.errorMessage {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .textSelection(.enabled)
            }
            Picker("", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)

            Group {
                switch tab {
                case .ask: askPane
                case .transcript: transcriptPane
                case .notes: notesPane
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Divider()
            askBar
        }
        .background(WindowLevel(floating: alwaysOnTop))
        .sheet(isPresented: $showSettings) { SettingsView() }
        .onAppear {
            askFocused = true
            if Keychain.loadAPIKey() == nil { showSettings = true }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    if session.isRunning {
                        await session.stop()
                    } else {
                        await session.start()
                    }
                }
            } label: {
                Label(session.isRunning ? "Stop" : "Start listening",
                      systemImage: session.isRunning ? "stop.fill" : "record.circle")
            }
            .buttonStyle(.borderedProminent)
            .tint(session.isRunning ? .red : .accentColor)
            .disabled(session.isStarting)

            if session.isStarting { ProgressView().controlSize(.small) }
            Text(session.status)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
            Toggle(isOn: $alwaysOnTop) { Image(systemName: "pin") }
                .toggleStyle(.button)
                .help("Keep this window above other windows")
            Button { showSettings = true } label: { Image(systemName: "gearshape") }
                .help("Settings")
        }
        .padding(10)
    }

    // MARK: Ask

    private var askPane: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if session.exchanges.isEmpty {
                        Text("Type a question below while the call runs. The answer comes from what has been said so far.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(session.exchanges) { exchange in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(exchange.question)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Text(exchange.answer.isEmpty ? "…" : exchange.answer)
                                .font(.title3)
                                .textSelection(.enabled)
                        }
                        .id(exchange.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .onChange(of: session.exchanges.last?.answer) {
                if let last = session.exchanges.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private var askBar: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(quickPrompts, id: \.self) { prompt in
                        Button(prompt) { send(prompt) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }
            HStack {
                TextField("Ask privately…", text: $question)
                    .textFieldStyle(.roundedBorder)
                    .focused($askFocused)
                    .onSubmit { send(question) }
                Button("Ask") { send(question) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(session.isAsking || question.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(10)
    }

    private func send(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !session.isAsking else { return }
        question = ""
        tab = .ask
        Task { await session.ask(q) }
    }

    // MARK: Transcript

    private var transcriptPane: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if session.segments.isEmpty && session.partialMe.isEmpty && session.partialThem.isEmpty {
                        Text("The transcript appears here once someone speaks.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(session.segments) { segment in
                        line(segment.speaker, segment.text, dim: false).id(segment.id)
                    }
                    if !session.partialThem.isEmpty { line(.them, session.partialThem, dim: true) }
                    if !session.partialMe.isEmpty { line(.me, session.partialMe, dim: true) }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .onChange(of: session.segments.count) { proxy.scrollTo("end", anchor: .bottom) }
        }
    }

    private func line(_ speaker: Speaker, _ text: String, dim: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(speaker.rawValue)
                .font(.caption.bold())
                .foregroundStyle(speaker == .me ? Color.accentColor : Color.orange)
                .frame(width: 38, alignment: .leading)
            Text(text)
                .foregroundStyle(dim ? .secondary : .primary)
                .textSelection(.enabled)
        }
    }

    // MARK: Notes

    private var notesPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button(session.notes.isEmpty ? "Write notes now" : "Update notes") {
                    Task { await session.writeNotes() }
                }
                .disabled(session.isWritingNotes || session.segments.isEmpty)
                if session.isWritingNotes { ProgressView().controlSize(.small) }
                Spacer()
                if let file = session.savedFile {
                    Button("Show saved file") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }
            }
            ScrollView {
                Text(session.notes.isEmpty
                     ? "Notes are written when you press Stop, and saved with the transcript in Documents/Aside."
                     : session.notes)
                    .foregroundStyle(session.notes.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding(12)
    }
}

// MARK: Settings

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("model") private var model = ClaudeModel.opus.rawValue
    @State private var apiKey = Keychain.loadAPIKey() ?? ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Settings").font(.title2.bold())

            VStack(alignment: .leading, spacing: 4) {
                Text("Claude API key")
                SecureField("sk-ant-…", text: $apiKey)
                    .textFieldStyle(.roundedBorder)
                Text("Create one at platform.claude.com under API keys. It is stored in your Mac's Keychain.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Picker("Model", selection: $model) {
                ForEach(ClaudeModel.allCases) { Text($0.label).tag($0.rawValue) }
            }

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Save") {
                    Keychain.saveAPIKey(apiKey)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }
}

// MARK: Window level

/// Keeps the window above the call window when "pin" is on.
private struct WindowLevel: NSViewRepresentable {
    var floating: Bool

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async {
            view.window?.level = floating ? .floating : .normal
        }
    }
}
