import AppKit
import FolioKit
import SwiftUI

/// The autocomplete list: a borderless child window under the caret that never takes focus,
/// so typing keeps going to the editor. ↑ ↓ choose, Return or Tab accept, Esc closes.
final class CompletionPanel: NSPanel {
    static let rowHeight: CGFloat = 30

    init(controller: LaTeXController) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 240), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
            defer: true)
        isFloatingPanel = true
        hidesOnDeactivate = true
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        level = .popUpMenu
        let host = NSHostingView(rootView: CompletionList(controller: controller))
        host.wantsLayer = true
        contentView = host
        setAccessibilityRole(.list)
        setAccessibilityLabel("Completions")
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func preferredSize(rows: Int) -> NSSize {
        NSSize(width: 440, height: min(CGFloat(rows), 8) * Self.rowHeight + 12)
    }
}

struct CompletionList: View {
    let controller: LaTeXController

    var body: some View {
        let completion = controller.completion
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array((completion?.items ?? []).enumerated()), id: \.element.id) { index, item in
                        row(item, selected: index == completion?.selected)
                            .id(index)
                            .contentShape(.rect)
                            .onTapGesture { controller.acceptCompletion(index: index) }
                    }
                }
                .padding(6)
            }
            .scrollIndicators(.never)
            .onChange(of: completion?.selected) { _, selected in
                if let selected { proxy.scrollTo(selected) }
            }
        }
        .heroOverlay(cornerRadius: Hero.Radius.xl)
    }

    private func row(_ item: TeXCompletion.Item, selected: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol(item.kind))
                .font(.system(size: 12))
                .foregroundStyle(selected ? Hero.accentSoftForeground : Hero.muted)
                .frame(width: 16)
            Text(item.label)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Hero.foreground)
                .lineLimit(1)
            Spacer(minLength: 12)
            Text(item.detail)
                .font(.system(size: 12))
                .foregroundStyle(Hero.muted)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .padding(.horizontal, 10)
        .frame(height: CompletionPanel.rowHeight)
        .background(selected ? Hero.accentSoft : .clear, in: .rect(cornerRadius: Hero.Radius.lg))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func symbol(_ kind: TeXCompletion.Kind) -> String {
        switch kind {
        case .command: "chevron.left.forwardslash.chevron.right"
        case .environment: "square.dashed"
        case .label: "tag"
        case .citation: "book"
        case .file: "doc"
        }
    }
}
