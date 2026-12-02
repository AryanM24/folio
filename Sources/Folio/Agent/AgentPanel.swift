import AppKit
import FolioKit
import SwiftUI

extension Notification.Name {
    /// View › Agent: toggles the panel in the window that's in front.
    static let toggleAgentPanel = Notification.Name("folio.toggleAgentPanel")
}

/// Wraps an editor with the agent panel on its right, and adds the toolbar button that opens it.
struct AgentHost<Content: View>: View {
    let url: URL?
    @ViewBuilder let content: Content
    @State private var session: AgentSession
    /// Open from the start for `FOLIO_SNAPSHOT_AGENT=1` (scripts/snapshot.sh).
    @State private var open = ProcessInfo.processInfo.environment["FOLIO_SNAPSHOT_AGENT"] == "1"
    @State private var window: NSWindow?

    init(url: URL?, @ViewBuilder content: () -> Content) {
        self.url = url
        self.content = content()
        _session = State(initialValue: AgentSession(url: url))
    }

    var body: some View {
        HStack(spacing: 0) {
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            if open {
                Rectangle().fill(Hero.separator).frame(width: 1)
                AgentPanel(session: session) { open = false }
                    .frame(width: 360)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .animation(Hero.animation, value: open)
        .background(
            WindowReader {
                window = $0
                session.window = $0
            }
        )
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    open.toggle()
                } label: {
                    Label("Agent", systemImage: "sparkles")
                }
                .help("Ask Folio to work on this file ⇧⌘A")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .toggleAgentPanel)) { note in
            if let window, note.object as? NSWindow === window { open.toggle() }
        }
    }
}

/// The panel: a short conversation about the open file, and a composer at the bottom.
struct AgentPanel: View {
    @Bindable var session: AgentSession
    let close: () -> Void
    @State private var draft = ""
    @State private var showsSettings = false
    @FocusState private var composing: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Hero.separator).frame(height: 1)
            if session.messages.isEmpty {
                empty
            } else {
                conversation
            }
            if session.changed { changedBar }
            composer
        }
        .background(Hero.surface)
        .task { await session.check() }
        .onAppear { composing = true }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Hero.accent)
            Text("Agent")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Hero.foreground)
            Spacer(minLength: 8)
            iconButton("New chat", "square.and.pencil", action: session.clear)
                .disabled(session.running || session.messages.isEmpty)
            iconButton("Agent settings", "slider.horizontal.3") { showsSettings.toggle() }
                .popover(isPresented: $showsSettings, arrowEdge: .bottom) {
                    AgentSettingsView { Task { await session.check() } }
                }
            iconButton("Close", "xmark", action: close)
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .frame(height: 44)
    }

    private func iconButton(_ label: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(label, systemImage: symbol, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true))
            .help(label)
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 24)
            Text("Ask about \(session.fileName)")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Hero.foreground)
            Text("Folio's agent reads and edits this file on your Mac, with your own model or CLI.")
                .font(.system(size: 12))
                .foregroundStyle(Hero.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 4)
            if let blocker = session.blocker {
                setup(blocker).padding(.top, 16)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(suggestions, id: \.self) { text in
                        Button {
                            session.send(text)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.turn.down.right")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Hero.muted)
                                Text(text)
                                    .font(.system(size: 13))
                                    .foregroundStyle(Hero.foreground)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .frame(height: 32)
                            .background(Hero.default, in: .rect(cornerRadius: Hero.Radius.lg))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.top, 16)
            }
            Spacer(minLength: 24)
        }
        .padding(.horizontal, 16)
        .frame(maxHeight: .infinity)
    }

    /// What it needs before it can run, with the settings to fix it right there.
    private func setup(_ blocker: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(blocker)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Hero.foreground)
                .fixedSize(horizontal: false, vertical: true)
                .padding([.horizontal, .top], 16)
            AgentSettingsView(title: false) { Task { await session.check() } }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Hero.default, in: .rect(cornerRadius: Hero.Radius.xl))
    }

    private var suggestions: [String] {
        switch session.url?.pathExtension.lowercased() ?? "" {
        case "md", "txt", "rtf", "docx", "doc", "pages":
            ["Summarize this", "Fix spelling and grammar", "Make it shorter and clearer"]
        case "tex": ["Fix the LaTeX errors", "Tighten the abstract", "Add a conclusion section"]
        case "csv", "xlsx", "xls", "numbers": ["Summarize this data", "Add a totals row", "Find anything unusual"]
        case "pdf": ["Summarize this PDF", "List the key dates and numbers", "Pull out the action items"]
        case "png", "jpg", "jpeg", "heic", "webp", "gif", "tiff": ["Describe this image", "Make a smaller copy", "Convert it to PNG"]
        default: ["Explain this file", "Find bugs", "Add comments where it's unclear"]
        }
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(session.messages) { message in
                        MessageView(message: message, working: session.running && message.id == session.messages.last?.id)
                            .id(message.id)
                    }
                }
                .padding(16)
            }
            .onChange(of: session.messages.last?.text) {
                if let last = session.messages.last { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private var changedBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color(nsColor: .systemGreen))
            Text("Changed \(session.fileName)")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Hero.foreground)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button("Undo", action: session.undo)
                .buttonStyle(.hero(.secondary, size: .sm))
                .disabled(session.running)
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(Hero.default, in: .rect(cornerRadius: Hero.Radius.lg))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Ask, or say what to change…", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(1...8)
                .focused($composing)
                .onSubmit(send)
                .disabled(session.blocker != nil)
            HStack(spacing: 6) {
                Button {
                    showsSettings = true
                } label: {
                    Text(modelLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(Hero.muted)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .help("Change the model or CLI")
                Spacer(minLength: 8)
                if session.running {
                    Button("Stop", systemImage: "stop.fill", action: session.stop)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.hero(.secondary, size: .sm, iconOnly: true))
                        .help("Stop")
                } else {
                    Button("Send", systemImage: "arrow.up", action: send)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.hero(.primary, size: .sm, iconOnly: true))
                        .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || session.blocker != nil)
                        .help("Send ⏎")
                }
            }
        }
        .padding(12)
        .background(Hero.background, in: .rect(cornerRadius: Hero.Radius.xl))
        .overlay { RoundedRectangle(cornerRadius: Hero.Radius.xl).strokeBorder(Hero.border) }
        .padding(12)
    }

    private var modelLabel: String {
        let provider = AgentProvider.current
        return provider.kind == .cli ? provider.title : "\(provider.title) · \(provider.model)"
    }

    private func send() {
        guard !session.running else { return }
        session.send(draft)
        draft = ""
    }
}

private struct MessageView: View {
    let message: AgentSession.Message
    let working: Bool

    var body: some View {
        switch message.role {
        case .user:
            HStack {
                Spacer(minLength: 40)
                Text(message.text)
                    .font(.system(size: 13))
                    .foregroundStyle(Hero.foreground)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Hero.default, in: .rect(cornerRadius: Hero.Radius.xl))
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                if !message.tools.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(message.tools.enumerated()), id: \.offset) { _, tool in
                            Label(Self.describe(tool), systemImage: Self.symbol(tool))
                                .font(.system(size: 11))
                                .foregroundStyle(Hero.muted)
                        }
                    }
                }
                if message.text.isEmpty, working {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("Working…").font(.system(size: 12)).foregroundStyle(Hero.muted)
                    }
                } else {
                    Text(Self.markdown(message.text))
                        .font(.system(size: 13))
                        .foregroundStyle(message.failed ? Color(nsColor: .systemRed) : Hero.foreground)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
    }

    /// Tool names as the person would say them.
    static func describe(_ tool: String) -> String {
        switch tool {
        case "read_file", "Read": "Read the file"
        case "edit_file", "Edit", "MultiEdit": "Edited the file"
        case "write_file", "Write": "Rewrote the file"
        case "list_folder", "Glob", "LS": "Looked at the folder"
        default: tool.hasPrefix("folio") ? "Used Folio: \(tool.replacingOccurrences(of: "folio_", with: ""))" : "Used \(tool)"
        }
    }

    static func symbol(_ tool: String) -> String {
        switch tool {
        case "read_file", "Read": "doc.text.magnifyingglass"
        case "edit_file", "Edit", "MultiEdit", "write_file", "Write": "pencil"
        case "list_folder", "Glob", "LS": "folder"
        default: "wrench.and.screwdriver"
        }
    }
}

/// The panel's settings: which provider, which model, and the API key.
struct AgentSettingsView: View {
    var title = true
    let changed: () -> Void
    @State private var provider = AgentProvider.current
    @State private var model = AgentProvider.current.model
    @State private var key = ""
    @State private var hasKey = AgentProvider.current.apiKey != nil
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if title {
                Text("Agent")
                    .font(.system(size: 13, weight: .semibold))
            }
            providerPicker
            if provider.kind != .cli {
                TextField("Model", text: $model, prompt: Text(provider.defaultModel))
                    .textFieldStyle(.roundedBorder)
                    .onChange(of: model) { provider.model = model }
            }
            if provider.kind == .key { keyRow }
            Text(problem ?? note)
                .font(.system(size: 11))
                .foregroundStyle(problem == nil ? Hero.muted : Color(nsColor: .systemRed))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: 320)
    }

    private var providerPicker: some View {
        Picker("Provider", selection: $provider) {
            section("Your API key", .key)
            section("On this Mac", .local)
            section("Your coding CLI", .cli)
        }
        .onChange(of: provider) { switchProvider() }
    }

    private func section(_ title: String, _ kind: AgentProvider.Kind) -> some View {
        Section(title) {
            ForEach(AgentProvider.allCases.filter { $0.kind == kind }) { option in
                Text(option.title).tag(option)
            }
        }
    }

    @ViewBuilder private var keyRow: some View {
        HStack(spacing: 8) {
            SecureField(hasKey ? "Key saved in your Keychain" : "\(provider.title) API key", text: $key)
                .textFieldStyle(.roundedBorder)
                .onSubmit(saveKey)
            if hasKey, key.isEmpty {
                Button("Remove", action: removeKey).buttonStyle(.hero(.secondary, size: .sm))
            } else {
                Button("Save", action: saveKey)
                    .buttonStyle(.hero(.secondary, size: .sm))
                    .disabled(key.isEmpty)
            }
        }
    }

    private func switchProvider() {
        AgentProvider.current = provider
        model = provider.model
        key = ""
        hasKey = provider.apiKey != nil
        problem = nil
        changed()
    }

    private var note: String {
        switch provider.kind {
        case .key: "Requests go straight from this Mac to \(provider.title) with your key, which stays in your Keychain."
        case .local: "Talks to \(provider.title) on this Mac. Nothing leaves your computer."
        case .cli: "Runs your \(provider.title) in the file's folder. It can edit files there, using your own account."
        }
    }

    private func saveKey() {
        do {
            try AgentProvider.keys.set(key, account: provider.rawValue)
            key = ""
            hasKey = true
            problem = nil
            changed()
        } catch {
            problem = error.localizedDescription
        }
    }

    private func removeKey() {
        AgentProvider.keys.remove(account: provider.rawValue)
        hasKey = false
        changed()
    }
}
