import AppKit
import AsideCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var session: CallSession
    @AppStorage("alwaysOnTop") private var alwaysOnTop = true
    @AppStorage("counterpart") private var counterpart = ""
    @AppStorage("brief") private var brief = ""
    @State private var tab = Tab.ask
    @State private var question = ""
    @State private var showSettings = false
    @State private var showBrief = false
    @State private var jumpTarget: Int?
    @FocusState private var askFocused: Bool

    enum Tab: String, CaseIterable {
        case ask = "Ask"
        case ledger = "Ledger"
        case transcript = "Transcript"
        case notes = "Notes"
    }

    private let quickPrompts = [
        "What did I miss in the last two minutes?",
        "What was I just asked?",
        "What have they committed to so far?",
    ]

    private var engine: CallEngine { session.engine }

    var body: some View {
        VStack(spacing: 0) {
            header
            if !session.isRunning { setupStrip }
            Divider()
            banners
            Picker("", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { item in
                    Text(label(for: item)).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)

            Group {
                switch tab {
                case .ask: askPane
                case .ledger: ledgerPane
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
        .sheet(isPresented: $showBrief) { BriefView(brief: $brief) }
        .onAppear {
            askFocused = true
            if Keychain.loadAPIKey() == nil { showSettings = true }
        }
        .task { await session.reloadKnowledge() }
    }

    private func label(for item: Tab) -> String {
        if item == .ledger, !engine.ledger.conflicts.isEmpty {
            return "Ledger (\(engine.ledger.conflicts.count)!)"
        }
        return item.rawValue
    }

    private func jump(to segment: Int) {
        tab = .transcript
        jumpTarget = segment
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    if session.isRunning {
                        await session.stop()
                    } else {
                        await session.start(counterpart: counterpart, brief: brief)
                    }
                }
            } label: {
                Label(session.isRunning ? "Stop" : "Start listening",
                      systemImage: session.isRunning ? "stop.fill" : "record.circle")
            }
            .buttonStyle(.borderedProminent)
            .tint(session.isRunning ? .red : .accentColor)
            .disabled(session.isBusy)

            if session.isBusy { ProgressView().controlSize(.small) }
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

    /// Shown before a call: who it is with, the prep brief, and what is remembered.
    private var setupStrip: some View {
        let memory = engine.preview(counterpart: counterpart)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                TextField("Call with (name or company, optional)", text: $counterpart)
                    .textFieldStyle(.roundedBorder)
                Button(brief.isEmpty ? "Add brief" : "Edit brief") { showBrief = true }
            }
            HStack(spacing: 6) {
                Image(systemName: "folder")
                Text("Knowledge: \(session.knowledgeSummary)")
                    .lineLimit(2)
                    .help(session.knowledgeFolder.path)
                Spacer()
                Button("Open") { NSWorkspace.shared.open(session.knowledgeFolder) }
                Button("Change") { Task { await session.chooseKnowledgeFolder() } }
                Button { Task { await session.reloadKnowledge() } } label: { Image(systemName: "arrow.clockwise") }
                    .help("Reload the files")
            }
            .font(.caption)
            .controlSize(.small)
            if memory.calls > 0 {
                Text("\(memory.calls) earlier call\(memory.calls == 1 ? "" : "s") remembered. Conflicts with what was said before will be flagged.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ForEach(memory.openItems.prefix(4)) { item in
                    Text("Open from last time: \(item.statement)")
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if !counterpart.isEmpty {
                Text("First call with this name. It will be remembered for next time.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
    }

    // MARK: Banners

    @ViewBuilder
    private var banners: some View {
        if let error = engine.lastError {
            HStack(alignment: .top) {
                Text(error)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                Spacer()
                Button { engine.clearError() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        if let alert = engine.alerts.last {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Label("Conflict with \(alert.against.label.lowercased())", systemImage: "exclamationmark.triangle.fill")
                        .font(.callout.bold())
                    Spacer()
                    Button("Show line") { jump(to: alert.segment) }
                        .controlSize(.small)
                    Button { engine.dismissAlert(alert.id) } label: { Image(systemName: "xmark") }
                        .buttonStyle(.plain)
                }
                Text("Before: \(alert.earlier)")
                Text("Now: \(alert.now)")
                if engine.alerts.count > 1 {
                    Text("\(engine.alerts.count - 1) more in the Ledger tab")
                        .font(.caption)
                }
            }
            .font(.callout)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.22))
        }
    }

    // MARK: Ask

    private var askPane: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if engine.exchanges.isEmpty {
                        Text("Type a question below, during a call or before one. Each answer shows the lines or files it is based on.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(engine.exchanges) { exchange in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(exchange.question)
                                .font(.callout)
                                .foregroundStyle(.secondary)
                            Text(exchange.answer.isEmpty ? "…" : exchange.answer)
                                .font(.title3)
                                .textSelection(.enabled)
                            ForEach(exchange.receipts) { receipt in
                                receiptRow(receipt)
                            }
                        }
                        .id(exchange.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .onChange(of: engine.exchanges.last?.answer) {
                if let last = engine.exchanges.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private func receiptRow(_ receipt: Receipt) -> some View {
        Button {
            if case .transcript(let ids) = receipt.source, let first = ids.first { jump(to: first) }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: "quote.opening")
                    .font(.caption2)
                Text(receipt.quote)
                    .font(.caption)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                Text(Exporter.describe(receipt.source))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help("Show this line in the transcript")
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
                    .disabled(engine.isAsking || question.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(10)
    }

    private func send(_ text: String) {
        let q = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !engine.isAsking else { return }
        question = ""
        tab = .ask
        Task { await session.ask(q) }
    }

    // MARK: Ledger

    private var ledgerPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if engine.ledger.entries.isEmpty && engine.ledger.conflicts.isEmpty {
                    Text("Numbers, dates, commitments, asks and decisions are recorded here as they are said, each linked to its line. Contradictions are flagged at the top.")
                        .foregroundStyle(.secondary)
                }
                if !engine.ledger.conflicts.isEmpty {
                    Text("Conflicts").font(.headline)
                    ForEach(engine.ledger.conflicts) { conflict in
                        Button { jump(to: conflict.segment) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Against \(conflict.against.label.lowercased()), line \(conflict.segment + 1)")
                                    .font(.caption.bold())
                                Text("Before: \(conflict.earlier)")
                                Text("Now: \(conflict.now)")
                                Text(conflict.why).foregroundStyle(.secondary)
                            }
                            .font(.callout)
                            .multilineTextAlignment(.leading)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.18))
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                        }
                        .buttonStyle(.plain)
                    }
                }
                ForEach(LedgerEntry.Kind.allCases, id: \.self) { kind in
                    let items = engine.ledger.entries.filter { $0.kind == kind }
                    if !items.isEmpty {
                        Text(kind.label).font(.headline)
                        ForEach(items) { entry in
                            Button { jump(to: entry.segment) } label: {
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    Text(entry.speaker.rawValue)
                                        .font(.caption.bold())
                                        .foregroundStyle(entry.speaker == .me ? Color.accentColor : Color.orange)
                                        .frame(width: 38, alignment: .leading)
                                    Text(entry.statement)
                                        .multilineTextAlignment(.leading)
                                    Spacer(minLength: 4)
                                    Text("line \(entry.segment + 1)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if !engine.openItems.isEmpty {
                    Text("Open from the last call").font(.headline)
                    ForEach(engine.openItems) { item in
                        Text("\(item.speaker.rawValue): \(item.statement)")
                            .font(.callout)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
        }
    }

    // MARK: Transcript

    private var transcriptPane: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if engine.segments.isEmpty && engine.partialMe.isEmpty && engine.partialThem.isEmpty {
                        Text("The transcript appears here once someone speaks.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(engine.segments) { segment in
                        line(number: segment.id + 1, segment.speaker, segment.text, dim: false)
                            .padding(4)
                            .background(jumpTarget == segment.id ? Color.yellow.opacity(0.3) : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                            .id(segment.id)
                    }
                    if !engine.partialThem.isEmpty { line(number: nil, .them, engine.partialThem, dim: true) }
                    if !engine.partialMe.isEmpty { line(number: nil, .me, engine.partialMe, dim: true) }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
            }
            .onAppear {
                if let target = jumpTarget {
                    proxy.scrollTo(target, anchor: .center)
                } else {
                    proxy.scrollTo("end", anchor: .bottom)
                }
            }
            .onChange(of: jumpTarget) {
                if let target = jumpTarget { proxy.scrollTo(target, anchor: .center) }
            }
            .onChange(of: engine.segments.count) {
                if jumpTarget == nil { proxy.scrollTo("end", anchor: .bottom) }
            }
            .overlay(alignment: .bottomTrailing) {
                if jumpTarget != nil {
                    Button("Back to live") { jumpTarget = nil; proxy.scrollTo("end", anchor: .bottom) }
                        .controlSize(.small)
                        .padding(10)
                }
            }
        }
    }

    private func line(number: Int?, _ speaker: Speaker, _ text: String, dim: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(number.map { "\($0)" } ?? "")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .frame(width: 26, alignment: .trailing)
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
                Button(engine.notes.isEmpty ? "Write notes now" : "Update notes") {
                    Task { await session.writeNotes() }
                }
                .disabled(engine.isWritingNotes || engine.segments.isEmpty)
                if engine.isWritingNotes { ProgressView().controlSize(.small) }
                Spacer()
                if let file = session.savedFile {
                    Button("Show saved file") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
                }
            }
            ScrollView {
                Text(engine.notes.isEmpty
                     ? "Notes are written when you press Stop, and saved with the ledger and transcript in Documents/Aside."
                     : engine.notes)
                    .foregroundStyle(engine.notes.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .padding(12)
    }
}

// MARK: Brief

struct BriefView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var brief: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Prep brief").font(.title2.bold())
            Text("Paste what you know going in: who they are, figures from their deck or emails, your goals. Aside answers from it and flags anything said on the call that contradicts it.")
                .font(.callout)
                .foregroundStyle(.secondary)
            TextEditor(text: $brief)
                .font(.body)
                .frame(minHeight: 260)
                .border(Color.secondary.opacity(0.3))
            HStack {
                Button("Clear") { brief = "" }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 480)
    }
}

// MARK: Settings

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("model") private var model = ClaudeModel.opus.rawValue
    @AppStorage("ledgerModel") private var ledgerModel = ClaudeModel.haiku.rawValue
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

            Picker("Answers and notes", selection: $model) {
                ForEach(ClaudeModel.allCases) { Text($0.label).tag($0.rawValue) }
            }
            Picker("Ledger", selection: $ledgerModel) {
                ForEach(ClaudeModel.allCases) { Text($0.label).tag($0.rawValue) }
            }
            Text("The ledger runs every few seconds during a call, so a cheaper model keeps the cost low. Pick Sonnet if it misses conflicts.")
                .font(.caption)
                .foregroundStyle(.secondary)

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
        .frame(width: 440)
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
