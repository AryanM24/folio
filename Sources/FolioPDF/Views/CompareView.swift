import FolioKit
import SwiftUI

/// The result of "Compare with…": text changes and changed pages, to review. Nothing is
/// applied; a marked-up copy can be exported.
struct CompareView: View {
    let model: PDFEditorModel
    let session: CompareSession
    @Environment(\.dismiss) private var dismiss
    @State private var tab = Tab.text

    enum Tab: Hashable { case text, pages }

    private var result: PDFComparer.Result { session.result }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Compared with \(session.original.lastPathComponent)").font(.system(size: 15, weight: .semibold))
                Text(summary).font(.system(size: 13)).foregroundStyle(Hero.muted)
            }
            if !result.identical {
                HeroTabs([(Tab.text, "Text", nil), (Tab.pages, "Pages", nil)], selection: $tab).frame(width: 220)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if tab == .text { textRows } else { pageRows }
                    }
                    .padding(6)
                }
                .frame(height: 380)
                .background(Hero.backgroundSecondary, in: .rect(cornerRadius: Hero.Radius.xl))
            }
            HStack {
                if !result.identical {
                    Button("Export Marked-up Copy…") {
                        let session = session
                        dismiss()
                        Task { await model.exportChanges(session) }
                    }
                    .buttonStyle(.hero(.secondary))
                }
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.hero(.primary))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 620)
        .background(Hero.surface)
    }

    private var summary: String {
        if result.identical { return "No differences in text or on the page." }
        let words = "\(result.text.count) text change\(result.text.count == 1 ? "" : "s")"
        let pages = "\(result.pages.count) page\(result.pages.count == 1 ? "" : "s") look different"
        let counts =
            result.originalPages == result.revisionPages
            ? "" : ". The original has \(result.originalPages) pages, this PDF \(result.revisionPages)"
        return "\(words), \(pages)\(counts)\(result.truncated ? ". Showing the first \(PDFComparer.maxChanges)" : "")."
    }

    @ViewBuilder private var textRows: some View {
        if result.text.isEmpty {
            Text("The text is the same.").font(.system(size: 13)).foregroundStyle(Hero.muted).padding(8)
        }
        ForEach(result.text) { change in
            Button {
                if change.kind == .added { model.go(toPage: change.page - 1) }
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("Page \(change.page)").font(.system(size: 12)).foregroundStyle(Hero.muted).frame(width: 56, alignment: .leading)
                    Text(change.text)
                        .font(.system(size: 13))
                        .strikethrough(change.kind == .removed)
                        .foregroundStyle(change.kind == .removed ? Hero.dangerSoftForeground : Hero.foreground)
                        .lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HeroChip(change.kind == .removed ? "Removed" : "Added", tone: change.kind == .removed ? .danger : .success)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(change.kind == .removed ? "Page \(change.page) of the original" : "Go to page \(change.page)")
        }
    }

    @ViewBuilder private var pageRows: some View {
        if result.pages.isEmpty {
            Text("Every page looks the same.").font(.system(size: 13)).foregroundStyle(Hero.muted).padding(8)
        }
        ForEach(result.pages) { change in
            Button {
                if change.onlyIn != "original" { model.go(toPage: change.page - 1) }
            } label: {
                HStack(spacing: 12) {
                    Group {
                        if change.onlyIn == nil, let image = session.images[change.page] {
                            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                        } else {
                            Hero.backgroundTertiary
                        }
                    }
                    .frame(width: 96, height: 120)
                    .clipShape(.rect(cornerRadius: Hero.Radius.md))
                    .overlay { RoundedRectangle(cornerRadius: Hero.Radius.md).strokeBorder(Hero.border) }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Page \(change.page)").font(.system(size: 13, weight: .medium))
                        Text(detail(change)).font(.system(size: 12)).foregroundStyle(Hero.muted)
                    }
                    Spacer()
                }
                .padding(6)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        }
    }

    private func detail(_ change: PDFComparer.PageChange) -> String {
        switch change.onlyIn {
        case "original": "Only in the original"
        case "revision": "Only in this PDF"
        default:
            change.changed < 0.001
                ? "Under 0.1% of the page changed"
                : "\((change.changed * 100).formatted(.number.precision(.fractionLength(1))))% of the page changed"
        }
    }
}
