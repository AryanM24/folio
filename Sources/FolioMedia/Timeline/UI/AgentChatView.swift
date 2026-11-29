import FolioKit
import SwiftUI

/// The agent chat panel: a transcript of what the person's own `claude` or `codex` says and does
/// to this project, a box to talk to it, @-mentions of media and clips, and a Stop button.
struct AgentChatView: View {
    let editor: TimelineEditor
    @FocusState private var focused: Bool

    private var chat: AgentChat { editor.chat }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Hero.separator).frame(height: 1)
            if chat.available.isEmpty {
                setupHelp
            } else {
                transcript
                if chat.hasUnloadedEdits { reloadBanner }
                inputArea
            }
        }
        .frame(width: 340)
        .background(Hero.surface)
        .overlay(alignment: .leading) { Rectangle().fill(Hero.separator).frame(width: 1) }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text("Agent").font(.system(size: 13, weight: .semibold)).foregroundStyle(Hero.foreground)
            if chat.available.count > 1 {
                Picker("Agent", selection: Binding(get: { chat.cli }, set: { chat.cli = $0 })) {
                    ForEach(chat.available) { Text($0.title).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .disabled(chat.isRunning)
            } else if let only = chat.available.first {
                Text(only.title).font(.system(size: 12)).foregroundStyle(Hero.muted)
            }
            Spacer()
            Button {
                editor.addRangeToChat()
            } label: {
                Image(systemName: "arrow.left.and.right.square")
            }
            .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true))
            .help("Add the ruler range, with its words, to the message")
            .accessibilityLabel("Add range to chat")
            .disabled(editor.rangeSelection == nil)
            Button {
                chat.newChat()
            } label: {
                Image(systemName: "square.and.pencil")
            }
            .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true))
            .help("New chat")
            .accessibilityLabel("New chat")
            .disabled(chat.items.isEmpty)
            Button {
                editor.showsChat = false
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true))
            .accessibilityLabel("Close agent chat")
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
    }

    // MARK: Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if chat.items.isEmpty { intro }
                    ForEach(chat.items) { AgentChatRow(item: $0).id($0.id) }
                    if chat.isRunning { ProgressView().controlSize(.small).padding(.leading, 4) }
                }
                .padding(12)
            }
            .onChange(of: chat.items.last?.id) { if let last = chat.items.last?.id { proxy.scrollTo(last, anchor: .bottom) } }
            .onChange(of: chat.items.last?.text) { if let last = chat.items.last?.id { proxy.scrollTo(last, anchor: .bottom) } }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Ask \(chat.cli.title) to edit this project.").font(.system(size: 13, weight: .medium)).foregroundStyle(Hero.foreground)
            Text(
                "Type @ to point at media or a clip. Shift-drag the ruler to pick a range, then add it here. The project is saved before each turn and reloaded after it; ⌘Z takes an agent's edit back."
            )
            .font(.system(size: 12)).foregroundStyle(Hero.muted)
            privacyNote
        }
    }

    /// Which command runs, and that the network traffic is that tool's, not Folio's.
    private var privacyNote: some View {
        Text(
            "This runs your own \(chat.cli.rawValue) command on this Mac. Folio sends nothing itself, but \(chat.cli.rawValue) does its own networking with your account: your messages, the project path and any transcript words you add go to its provider."
        )
        .font(.system(size: 11)).foregroundStyle(Hero.muted)
    }

    private var setupHelp: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Set up an agent").font(.system(size: 13, weight: .semibold)).foregroundStyle(Hero.foreground)
            Text(
                "The chat runs Claude Code or Codex from your Mac. Neither is installed where Folio looks (your PATH, ~/.local/bin, Homebrew, npm and nvm folders)."
            )
            .font(.system(size: 12)).foregroundStyle(Hero.muted)
            ForEach(AgentCLI.allCases) { cli in
                VStack(alignment: .leading, spacing: 2) {
                    Text(cli.title).font(.system(size: 12, weight: .medium)).foregroundStyle(Hero.foreground)
                    Text(cli.installHint).font(.system(size: 11, design: .monospaced)).foregroundStyle(Hero.muted).textSelection(.enabled)
                }
            }
            Text("Then reopen this panel. Settings › Agents connects Folio's tools to these apps for use outside the editor.")
                .font(.system(size: 12)).foregroundStyle(Hero.muted)
            privacyNote
            Spacer()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var reloadBanner: some View {
        HStack {
            Text("The agent changed the file while you were editing.").font(.system(size: 12)).foregroundStyle(Hero.foreground)
            Spacer()
            Button("Reload") { chat.reload() }.buttonStyle(.hero(.primary, size: .sm))
        }
        .padding(10)
        .background(Hero.accentSoft)
    }

    // MARK: Input

    private var mentions: [AgentPrompt.Mention] {
        guard let found = AgentPrompt.trailingMention(in: chat.draft) else { return [] }
        return AgentPrompt.mentions(in: editor.project, matching: found.query)
    }

    private var inputArea: some View {
        VStack(spacing: 0) {
            let candidates = mentions
            if !candidates.isEmpty {
                VStack(spacing: 0) {
                    ForEach(candidates) { mention in
                        Button {
                            chat.draft = AgentPrompt.inserting(mention, into: chat.draft)
                            focused = true
                        } label: {
                            HStack {
                                Image(systemName: mention.kind == .media ? "film" : "rectangle.split.3x1")
                                    .foregroundStyle(Hero.muted).frame(width: 18)
                                Text(mention.title).lineLimit(1).foregroundStyle(Hero.foreground)
                                Spacer()
                                Text(mention.detail).lineLimit(1).foregroundStyle(Hero.muted)
                            }
                            .font(.system(size: 12))
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(Hero.surfaceSecondary)
                .overlay(alignment: .top) { Rectangle().fill(Hero.separator).frame(height: 1) }
            }
            Rectangle().fill(Hero.separator).frame(height: 1)
            HStack(alignment: .bottom, spacing: 6) {
                TextField("Ask for an edit, or @ a clip", text: Bindable(chat).draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .lineLimit(1...8)
                    .focused($focused)
                    .onSubmit { chat.send() }
                    .padding(8)
                    .background(Hero.field, in: .rect(cornerRadius: Hero.Radius.lg))
                    .overlay(RoundedRectangle(cornerRadius: Hero.Radius.lg).stroke(Hero.border))
                    .accessibilityLabel("Message to the agent")
                if chat.isRunning {
                    Button {
                        chat.stop()
                    } label: {
                        Image(systemName: "stop.fill")
                    }
                    .buttonStyle(.hero(.danger, size: .sm, iconOnly: true))
                    .help("Stop")
                    .accessibilityLabel("Stop the agent")
                } else {
                    Button {
                        chat.send()
                    } label: {
                        Image(systemName: "arrow.up")
                    }
                    .buttonStyle(.hero(.primary, size: .sm, iconOnly: true))
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .help("Send (Return)")
                    .accessibilityLabel("Send")
                }
            }
            .padding(10)
        }
    }
}

/// One entry of the transcript.
private struct AgentChatRow: View {
    let item: AgentChat.Item
    @State private var expanded = false

    var body: some View {
        switch item.kind {
        case .user:
            Text(item.text)
                .font(.system(size: 13)).foregroundStyle(Hero.foreground).textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Hero.accentSoft, in: .rect(cornerRadius: Hero.Radius.lg))
        case .assistant:
            Text(item.text).font(.system(size: 13)).foregroundStyle(Hero.foreground).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .thinking:
            Text(item.text).font(.system(size: 12).italic()).foregroundStyle(Hero.muted).lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .note:
            Text(item.text).font(.system(size: 11)).foregroundStyle(Hero.muted).frame(maxWidth: .infinity, alignment: .leading)
        case .error:
            Text(item.text).font(.system(size: 12)).foregroundStyle(Hero.dangerSoftForeground).textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Hero.dangerSoft, in: .rect(cornerRadius: Hero.Radius.lg))
        case .tool:
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    expanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: item.isRunning ? "gearshape" : item.isError ? "exclamationmark.triangle" : "checkmark.circle")
                            .foregroundStyle(item.isError ? Hero.danger : Hero.muted)
                        Text(item.title).font(.system(size: 12, weight: .medium, design: .monospaced)).foregroundStyle(Hero.foreground)
                        Spacer()
                        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.system(size: 9)).foregroundStyle(Hero.muted)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(item.title), \(expanded ? "hide" : "show") details")
                if expanded && !item.text.isEmpty {
                    Text(item.text).font(.system(size: 11, design: .monospaced)).foregroundStyle(Hero.muted).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(8)
            .background(Hero.surfaceSecondary, in: .rect(cornerRadius: Hero.Radius.lg))
        }
    }
}
