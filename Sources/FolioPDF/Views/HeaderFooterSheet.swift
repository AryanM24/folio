import FolioKit
import SwiftUI

/// "Headers and Footers…": six text slots with tokens, previewed for the first page.
struct HeaderFooterSheet: View {
    let model: PDFEditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var texts: [PageStamper.Slot: String] = [.bottomCenter: "Page {page} of {pages}"]
    @State private var size: CGFloat = 9

    private var layout: PageStamper.Layout { PageStamper.Layout(texts: texts, fontSize: size) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Headers and footers").font(.system(size: 15, weight: .semibold))
                Text("Tokens: {page}, {pages}, {date}, {file}, and {bates:ABC:000001} for Bates numbers.")
                    .font(.system(size: 13)).foregroundStyle(Hero.muted)
                    .textSelection(.enabled)
            }
            row("Header", [.topLeft, .topCenter, .topRight])
            row("Footer", [.bottomLeft, .bottomCenter, .bottomRight])
            HStack(spacing: 12) {
                Text("Text size").font(.system(size: 13))
                HeroTabs([8, 9, 10, 12].map { (CGFloat($0), "\($0) pt", nil) }, selection: $size).frame(width: 240)
            }
            if !layout.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Page 1").font(.system(size: 12, weight: .medium)).foregroundStyle(Hero.muted)
                    ForEach(PageStamper.Slot.allCases.filter { !(texts[$0] ?? "").isEmpty }, id: \.self) { slot in
                        Text("\(slot.title): \(PageStamper.expand(texts[slot] ?? "", preview))")
                            .font(.system(size: 12)).foregroundStyle(Hero.muted)
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .buttonStyle(.hero(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button("Add to Every Page") {
                    let layout = layout
                    dismiss()
                    Task { await model.applyHeaders(layout) }
                }
                .buttonStyle(.hero(.primary))
                .keyboardShortcut(.defaultAction)
                .disabled(layout.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 600)
        .background(Hero.surface)
    }

    private var preview: PageStamper.Context {
        .init(
            page: 1, pages: model.pageCount, file: model.title, date: Date.now.formatted(date: .abbreviated, time: .omitted),
            sequence: 0)
    }

    private func row(_ title: String, _ slots: [PageStamper.Slot]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.system(size: 13, weight: .medium))
            HStack(spacing: 8) {
                ForEach(slots, id: \.self) { slot in
                    TextField(slot.title, text: Binding(get: { texts[slot] ?? "" }, set: { texts[slot] = $0 }))
                        .textFieldStyle(.hero)
                        .multilineTextAlignment(slot.alignment == 0 ? .leading : slot.alignment == 1 ? .trailing : .center)
                        .accessibilityLabel(slot.title)
                }
            }
        }
    }
}
