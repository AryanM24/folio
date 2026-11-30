import FolioAgent
import FolioKit
import SwiftUI

/// The files a batch rename works on, for `.sheet(item:)`.
struct RenameBatch: Identifiable {
    let id = UUID()
    let urls: [URL]
}

/// Rename several files at once: a token template, find and replace, and a live before and
/// after list. Nothing moves until Rename; conflicts are shown and skipped, never overwritten,
/// and the whole batch is one Undo. The plan comes from `BatchRename`, the same code the
/// `folio_rename` agent tool uses.
struct RenameSheet: View {
    /// Smart names from another module (on-device intelligence), keyed by file. While this is
    /// `nil` the "Suggest names" button is hidden. Set it once at launch.
    static var suggestNames: (@MainActor ([URL]) async throws -> [URL: String])?

    let urls: [URL]
    let apply: ([RenameItem]) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var rule = RenameRule()
    @State private var suggestions: [URL: String] = [:]
    @State private var plan: [RenameItem] = []
    @State private var suggesting = false
    @State private var suggestError: String?

    init(urls: [URL], rule: RenameRule = RenameRule(), apply: @escaping ([RenameItem]) -> Void) {
        self.urls = urls
        self.apply = apply
        _rule = State(initialValue: rule)
    }

    private struct PreviewKey: Hashable {
        var rule: RenameRule
        var suggestions: [URL: String]
    }

    private var renameCount: Int { plan.count { $0.status == .rename } }
    private var problemCount: Int { plan.count { $0.status == .conflict || $0.status == .invalid } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Rename \(urls.count) items")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Hero.foreground)
                .padding([.horizontal, .top], 20)
            fields.padding(20)
            Rectangle().fill(Hero.separator).frame(height: 1)
            preview
            Rectangle().fill(Hero.separator).frame(height: 1)
            footer.padding(20)
        }
        .frame(width: 560, height: 560)
        .background(Hero.background)
        .task(id: PreviewKey(rule: rule, suggestions: suggestions)) {
            // Typing fires this per keystroke; a short pause keeps date and page reads to one per pause.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let next = await BatchRename.preview(urls, rule: rule, suggestions: suggestions)
            if !Task.isCancelled { plan = next }
        }
    }

    private var fields: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow {
                label("Name")
                HStack(spacing: 8) {
                    TextField("{name}", text: $rule.template)
                        .textFieldStyle(.hero)
                        .accessibilityLabel("Name template")
                    Menu {
                        ForEach(Self.tokenMenu, id: \.token) { entry in
                            Button(entry.title) { rule.template += entry.token }
                        }
                    } label: {
                        Label("Insert token", systemImage: "curlybraces")
                    }
                    .menuStyle(.button)
                    .buttonStyle(.hero(.tertiary, size: .md))
                    .fixedSize()
                }
            }
            GridRow {
                label("Find")
                TextField("Text to replace", text: $rule.find)
                    .textFieldStyle(.hero)
                    .accessibilityLabel("Find")
            }
            GridRow {
                label("Replace with")
                TextField("Leave empty to remove it", text: $rule.replace)
                    .textFieldStyle(.hero)
                    .accessibilityLabel("Replace with")
            }
            GridRow {
                label("Start at")
                HStack(spacing: 16) {
                    TextField("1", value: $rule.start, format: .number)
                        .textFieldStyle(.hero)
                        .frame(width: 80)
                        .accessibilityLabel("Counter starts at")
                    Toggle("Regular expression", isOn: $rule.regex)
                        .toggleStyle(.hero)
                    Spacer()
                }
            }
        }
    }

    private func label(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13))
            .foregroundStyle(Hero.muted)
            .gridColumnAlignment(.trailing)
    }

    private var preview: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(plan) { item in RenameRow(item: item) }
            }
            .padding(.vertical, 8)
        }
        .frame(maxHeight: .infinity)
        .accessibilityLabel("Before and after")
    }

    private var footer: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(summary)
                    .font(.system(size: 12))
                    .foregroundStyle(Hero.muted)
                    .monospacedDigit()
                if let suggestError {
                    Text(suggestError)
                        .font(.system(size: 12))
                        .foregroundStyle(Hero.dangerSoftForeground)
                }
            }
            Spacer()
            if let suggest = Self.suggestNames {
                Button(suggesting ? "Suggesting…" : "Suggest names") {
                    suggesting = true
                    suggestError = nil
                    Task {
                        do { suggestions = try await suggest(urls) } catch { suggestError = error.localizedDescription }
                        suggesting = false
                    }
                }
                .buttonStyle(.hero(.secondary, size: .md))
                .disabled(suggesting)
            }
            Button("Cancel") { dismiss() }
                .buttonStyle(.hero(.tertiary, size: .md))
                .keyboardShortcut(.cancelAction)
            Button(renameCount == 1 ? "Rename 1 item" : "Rename \(renameCount) items") {
                apply(plan)
                dismiss()
            }
            .buttonStyle(.hero(.primary, size: .md))
            .keyboardShortcut(.defaultAction)
            .disabled(renameCount == 0)
        }
    }

    private var summary: String {
        var parts = ["\(renameCount) will change"]
        if problemCount > 0 { parts.append("\(problemCount) skipped") }
        return parts.joined(separator: ", ")
    }

    static let tokenMenu: [(title: String, token: String)] = [
        ("Original name", "{name}"), ("Counter", "{n}"), ("Counter, 3 digits", "{n:3}"), ("Folder name", "{parent}"),
        ("Date created", "{created}"), ("Date modified", "{modified}"), ("Date taken (photos)", "{captured}"),
        ("Today", "{today}"), ("Page count (PDFs)", "{pages}"), ("Duration (audio and video)", "{duration}"),
    ]
}

/// One line of the preview: old name, new name, and why it's skipped when it is.
private struct RenameRow: View {
    let item: RenameItem

    var body: some View {
        HStack(spacing: 8) {
            Text(item.from.lastPathComponent)
                .foregroundStyle(Hero.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrow.right")
                .font(.system(size: 11))
                .foregroundStyle(Hero.muted)
                .accessibilityHidden(true)
            Text(item.status == .invalid ? "—" : item.to.lastPathComponent)
                .foregroundStyle(item.status == .rename ? Hero.foreground : Hero.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
            switch item.status {
            case .conflict: HeroChip("Taken", tone: .warning).help(item.reason ?? "")
            case .invalid: HeroChip("Invalid", tone: .danger).help(item.reason ?? "")
            case .unchanged: HeroChip("Same")
            case .rename: EmptyView()
            }
        }
        .font(.system(size: 13))
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, 20)
        .frame(height: 32)
        .accessibilityElement(children: .combine)
        .accessibilityHint(item.reason ?? "")
    }
}
