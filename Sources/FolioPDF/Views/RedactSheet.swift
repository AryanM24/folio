import FolioKit
import SwiftUI

/// "Find and Redact…": pick patterns, review every match, then redact the ones kept.
/// Nothing changes until the user presses Redact.
struct RedactSheet: View {
    let model: PDFEditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var kinds: Set<RedactionFinder.Kind> = [.email, .phone]
    @State private var regex = ""
    @State private var matches: [RedactionFinder.Match]?
    @State private var chosen: Set<String> = []
    @State private var error: String?
    @State private var searching = false

    private static let choices = RedactionFinder.Kind.allCases.filter { $0 != .custom }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Find and redact").font(.system(size: 15, weight: .semibold))
                Text("Review what Folio finds. Redacted pages become images, so the text is gone, not hidden.")
                    .font(.system(size: 13)).foregroundStyle(Hero.muted)
            }
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 8) {
                ForEach(Self.choices, id: \.self) { kind in
                    Toggle(kind.title, isOn: binding(kind)).toggleStyle(HeroSwitchStyle()).font(.system(size: 13))
                }
            }
            HStack {
                TextField("Also find a regular expression, e.g. Project \\w+", text: $regex)
                    .textFieldStyle(.hero)
                    .onSubmit(find)
                Button(searching ? "Finding…" : "Find", action: find)
                    .buttonStyle(.hero(.secondary))
                    .disabled(searching || (kinds.isEmpty && regex.isEmpty))
            }
            if let error {
                Text(error).font(.system(size: 12)).foregroundStyle(Hero.dangerSoftForeground)
            }
            if let matches { results(matches) }
            HStack {
                if let matches, !matches.isEmpty {
                    Button(chosen.count == matches.count ? "Select None" : "Select All") {
                        chosen = chosen.count == matches.count ? [] : Set(matches.map(\.id))
                    }
                    .buttonStyle(.hero(.tertiary))
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.hero(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button(chosen.isEmpty ? "Redact" : "Redact \(chosen.count)", action: apply)
                    .buttonStyle(.hero(.danger))
                    .keyboardShortcut(.defaultAction)
                    .disabled(chosen.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 560)
        .background(Hero.surface)
    }

    @ViewBuilder private func results(_ matches: [RedactionFinder.Match]) -> some View {
        if matches.isEmpty {
            Text("Nothing matched.").font(.system(size: 13)).foregroundStyle(Hero.muted)
        } else {
            Text(
                "\(matches.count) match\(matches.count == 1 ? "" : "es") on \(Set(matches.map(\.page)).count) page\(Set(matches.map(\.page)).count == 1 ? "" : "s")"
            )
            .font(.system(size: 13, weight: .medium))
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(matches) { match in row(match) }
                }
            }
            .frame(height: 260)
            .background(Hero.backgroundSecondary, in: .rect(cornerRadius: Hero.Radius.xl))
        }
    }

    private func row(_ match: RedactionFinder.Match) -> some View {
        HStack(spacing: 10) {
            Toggle(
                "", isOn: Binding(get: { chosen.contains(match.id) }, set: { chosen.set(match.id, $0) })
            )
            .toggleStyle(.checkbox)
            .labelsHidden()
            Text("Page \(match.page + 1)").font(.system(size: 12)).foregroundStyle(Hero.muted).frame(width: 56, alignment: .leading)
            Text(match.text).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            HeroChip(match.kind.title)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .contentShape(.rect)
        .onTapGesture(count: 2) { model.go(toPage: match.page) }
        .accessibilityElement(children: .combine)
    }

    private func binding(_ kind: RedactionFinder.Kind) -> Binding<Bool> {
        Binding(get: { kinds.contains(kind) }, set: { kinds.set(kind, $0) })
    }

    private func find() {
        guard !searching else { return }
        searching = true
        error = nil
        Task {
            defer { searching = false }
            do {
                let found = try await model.findRedactions(kinds: kinds, regex: regex)
                matches = found
                chosen = Set(found.map(\.id))
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func apply() {
        let selected = (matches ?? []).filter { chosen.contains($0.id) }
        dismiss()
        Task { await model.applyRedactions(selected) }
    }
}

extension Set {
    /// Inserts or removes `member`, for checkbox bindings.
    mutating func set(_ member: Element, _ present: Bool) {
        if present { insert(member) } else { remove(member) }
    }
}
