import FolioKit
import SwiftUI

/// The right half: the PDF on its gray desk, a thin header with the compile result, and the
/// states before there's a PDF (no engine, never compiled, packages to download).
struct PDFPane: View {
    let controller: LaTeXController

    var body: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                Color(nsColor: NSColor(name: nil) { $0.isDark ? NSColor(white: 0.07, alpha: 1) : NSColor(white: 0.93, alpha: 1) })
                if controller.pdf != nil {
                    PDFPreview(controller: controller)
                }
                if let card = emptyCard {
                    card.frame(maxWidth: 380).padding(24)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            statusIcon
            Text(statusText)
                .font(.system(size: 12))
                .foregroundStyle(Hero.muted)
                .lineLimit(1)
                .accessibilityAddTraits(.updatesFrequently)
            Spacer(minLength: 8)
            if controller.syncTeXAvailable {
                Button {
                    controller.showInPDF()
                } label: {
                    Image(systemName: "text.viewfinder")
                }
                .buttonStyle(.hero(.ghost, size: .sm, iconOnly: true))
                .help("Show the caret’s line in the PDF ⇧⌘J")
                .accessibilityLabel("Show in PDF")
            }
            Menu {
                Toggle("Compile While Typing", isOn: Binding(get: { controller.autoCompile }, set: { controller.autoCompile = $0 }))
                Divider()
                if let engine = controller.engine {
                    Text("Engine: \(engine.name)")
                }
                Button("Compile Settings…") { controller.sheet = .setup }
            } label: {
                Image(systemName: "gearshape")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Compile settings")
            .accessibilityLabel("Compile settings")
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(Hero.surface)
        .overlay(alignment: .bottom) { Rectangle().fill(Hero.separator).frame(height: 1) }
    }

    @ViewBuilder private var statusIcon: some View {
        switch controller.status.phase {
        case .compiling:
            ProgressView().controlSize(.mini).frame(width: 14)
        case .done where controller.status.errors > 0:
            Circle().fill(Color(nsColor: LaTeXTheme.error)).frame(width: 7, height: 7).frame(width: 14)
        case .done:
            Circle().fill(Hero.success).frame(width: 7, height: 7).frame(width: 14)
        case .idle:
            Circle().fill(Hero.muted.opacity(0.5)).frame(width: 7, height: 7).frame(width: 14)
        }
    }

    private var statusText: String {
        let s = controller.status
        switch s.phase {
        case .compiling: return "Compiling…"
        case .idle: return controller.engine == nil ? "No TeX engine" : "Not compiled yet"
        case .done:
            if let message = s.message, !s.produced { return message }
            var parts: [String] = []
            if let duration = s.duration {
                let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
                parts.append("Compiled in \(seconds.formatted(.number.precision(.fractionLength(seconds < 10 ? 1 : 0)))) s")
            }
            if s.errors > 0 { parts.append("\(s.errors) \(s.errors == 1 ? "error" : "errors")") }
            if s.warnings > 0 { parts.append("\(s.warnings) \(s.warnings == 1 ? "warning" : "warnings")") }
            if let pages = controller.pdf?.pageCount { parts.append("\(pages) \(pages == 1 ? "page" : "pages")") }
            return parts.joined(separator: " · ")
        }
    }

    private var emptyCard: AnyView? {
        if controller.engine == nil {
            return AnyView(SetupCard(controller: controller))
        }
        if controller.status.needsDownloads {
            return AnyView(DownloadCard(controller: controller))
        }
        if controller.pdf == nil, controller.status.phase != .compiling {
            return AnyView(
                PaneMessage(
                    symbol: "doc.richtext", title: controller.status.phase == .done ? "No PDF yet" : "Your PDF appears here",
                    detail: controller.status.message ?? "Compile to typeset the document. It recompiles as you type when you pause."
                ) {
                    Button("Compile") { controller.compile() }.buttonStyle(.hero(.primary))
                    HeroKbd("⌘↩")
                })
        }
        return nil
    }
}

extension LaTeXController {
    var syncTeXAvailable: Bool { pdf != nil && status.produced }
}

struct PaneMessage<Actions: View>: View {
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 22))
                .foregroundStyle(Hero.muted)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Hero.foreground)
            Text(detail)
                .font(.system(size: 13))
                .foregroundStyle(Hero.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) { actions }.padding(.top, 4)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .heroCard(padding: 0)
    }
}

/// No TeX on this Mac: offer Tectonic (opt-in download) or point to MacTeX.
struct SetupCard: View {
    let controller: LaTeXController

    var body: some View {
        PaneMessage(
            symbol: "function", title: "Set up a TeX engine",
            detail:
                "Folio compiles with the TeX already on your Mac. There isn’t one yet. Tectonic is a single 22 MB download that fetches packages as documents need them."
        ) {
            Button("Set Up Tectonic…") { controller.sheet = .setup }.buttonStyle(.hero(.primary))
            Link("Get MacTeX", destination: URL(string: "https://tug.org/mactex/")!)
                .buttonStyle(.hero(.tertiary))
        }
    }
}

struct DownloadCard: View {
    let controller: LaTeXController

    var body: some View {
        PaneMessage(
            symbol: "arrow.down.circle", title: "This document needs packages",
            detail:
                "Tectonic downloads the LaTeX packages a document uses from \(TectonicInstaller.bundleHost), once, and keeps them on this Mac. Later compiles work offline."
        ) {
            Button("Allow Downloads") { controller.allowDownloadsAndCompile() }.buttonStyle(.hero(.primary))
            Button("Not Now") { controller.status.needsDownloads = false }.buttonStyle(.hero(.tertiary))
        }
    }
}

/// Ln/Col, words, problems and the engine.
struct LaTeXStatusBar: View {
    let controller: LaTeXController
    let showProblems: () -> Void

    var body: some View {
        StatusBar {
            Text("Ln \(controller.caretLine + 1), Col \(controller.caretColumn)")
                .accessibilityLabel("Line \(controller.caretLine + 1), column \(controller.caretColumn)")
            Text("\(controller.wordCount.formatted()) words")
                .help("Words in the document body, not counting commands, math or comments")
            Spacer(minLength: 8)
            let errors = controller.diagnostics.filter { $0.severity == .error }.count
            let warnings = controller.diagnostics.filter { $0.severity == .warning }.count
            if errors + warnings > 0 {
                Button(action: showProblems) {
                    HStack(spacing: 10) {
                        if errors > 0 { Label("\(errors)", systemImage: "xmark.octagon").foregroundStyle(Color(nsColor: LaTeXTheme.error)) }
                        if warnings > 0 {
                            Label("\(warnings)", systemImage: "exclamationmark.triangle").foregroundStyle(
                                Color(nsColor: LaTeXTheme.warning))
                        }
                    }
                }
                .buttonStyle(.plain)
                .help("Show problems")
                .accessibilityLabel("\(errors) errors, \(warnings) warnings. Show problems")
            }
            Text(controller.engine?.name ?? "No engine")
        }
    }
}
