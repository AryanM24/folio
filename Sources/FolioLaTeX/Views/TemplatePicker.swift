import FolioKit
import SwiftUI

/// Start from a template: a grid of small page drawings, each a real, compiling document.
struct TemplatePicker: View {
    let controller: LaTeXController
    let done: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Start a document")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(Hero.foreground)
                        .accessibilityAddTraits(.isHeader)
                    Text("Each template compiles as it is. Change anything")
                        .font(.system(size: 13))
                        .foregroundStyle(Hero.muted)
                }
                LazyVGrid(
                    columns: [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 16, alignment: .top)], alignment: .leading,
                    spacing: 16
                ) {
                    ForEach(TeXTemplate.allCases) { template in
                        Button {
                            controller.applyTemplate(template)
                            done()
                        } label: {
                            TemplateTile(template: template)
                        }
                        .buttonStyle(TileStyle())
                        .accessibilityLabel("\(template.title): \(template.subtitle)")
                    }
                    Button {
                        done()
                    } label: {
                        VStack(alignment: .leading, spacing: 10) {
                            RoundedRectangle(cornerRadius: Hero.Radius.md)
                                .strokeBorder(Hero.border, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                                .aspectRatio(8.5 / 11, contentMode: .fit)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Blank").font(.system(size: 13, weight: .medium)).foregroundStyle(Hero.foreground)
                                Text("An empty file").font(.system(size: 12)).foregroundStyle(Hero.muted)
                            }
                        }
                        .padding(12)
                    }
                    .buttonStyle(TileStyle())
                    .accessibilityLabel("Blank document")
                }
            }
            .padding(32)
            .frame(maxWidth: 900, alignment: .leading)
        }
    }
}

private struct TileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(Hero.surfaceSecondary.opacity(configuration.isPressed ? 1 : 0.6), in: .rect(cornerRadius: Hero.Radius.xxl))
            .scaleEffect(configuration.isPressed && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.97 : 1)
            .animation(Hero.animation, value: configuration.isPressed)
    }
}

/// A miniature page: title block and text lines, drawn per template.
struct TemplateTile: View {
    let template: TeXTemplate
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Color.clear.aspectRatio(8.5 / 11, contentMode: .fit).overlay { page }
            VStack(alignment: .leading, spacing: 2) {
                Text(template.title).font(.system(size: 13, weight: .medium)).foregroundStyle(Hero.foreground)
                Text(template.subtitle).font(.system(size: 12)).foregroundStyle(Hero.muted).lineLimit(2)
            }
        }
        .padding(12)
    }

    private var ink: Color { .black.opacity(0.72) }
    private var faint: Color { .black.opacity(0.16) }

    private var page: some View {
        let landscape = template == .beamer
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: Hero.Radius.md).fill(.white)
            RoundedRectangle(cornerRadius: Hero.Radius.md).strokeBorder(.black.opacity(0.1), lineWidth: 1)
            content.padding(landscape ? 10 : 14)
        }
        .aspectRatio(landscape ? 4 / 3 : 8.5 / 11, contentMode: .fit)
        .shadow(color: .black.opacity(scheme == .dark ? 0 : 0.06), radius: 2, y: 1)
        // Every tile reserves a portrait page's height, so names line up across a row.
        .accessibilityHidden(true)
    }

    @ViewBuilder private var content: some View {
        switch template {
        case .letter:
            VStack(alignment: .leading, spacing: 4) {
                lines([0.4, 0.3], align: .trailing)
                Spacer().frame(height: 6)
                lines([0.45, 0.35, 0.3])
                Spacer().frame(height: 6)
                lines([0.3, 1, 1, 0.9, 1, 0.6])
            }
        case .cv:
            VStack(alignment: .leading, spacing: 4) {
                Capsule().fill(ink).frame(width: 60, height: 5)
                lines([0.7])
                rule
                lines([0.5, 0.9, 0.8])
                rule
                lines([0.5, 0.85])
                rule
                lines([0.9, 0.7])
            }
        case .beamer:
            VStack(spacing: 6) {
                Spacer()
                Capsule().fill(ink).frame(width: 64, height: 5)
                Capsule().fill(faint).frame(width: 40, height: 3)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        case .homework:
            VStack(alignment: .leading, spacing: 4) {
                title
                Capsule().fill(ink).frame(width: 34, height: 4)
                lines([1, 0.6])
                equation
                Capsule().fill(ink).frame(width: 34, height: 4)
                lines([0.9, 0.8])
            }
        default:
            VStack(alignment: .leading, spacing: 4) {
                title
                if template == .article { lines([0.8, 0.85, 0.7]).padding(.horizontal, 10) }
                if template == .report || template == .thesis {
                    Capsule().fill(ink).frame(width: 50, height: 5).padding(.top, 4)
                }
                Capsule().fill(ink.opacity(0.85)).frame(width: 40, height: 4).padding(.top, 2)
                lines([1, 1, 0.95, 1, 0.7])
                if template == .article { equation }
                lines([1, 0.9, 0.8])
            }
        }
    }

    private var title: some View {
        VStack(spacing: 3) {
            Capsule().fill(ink).frame(width: 56, height: 5)
            Capsule().fill(faint).frame(width: 34, height: 3)
        }
        .frame(maxWidth: .infinity)
        .padding(.bottom, 4)
    }

    private var rule: some View { Rectangle().fill(faint).frame(height: 1) }

    private var equation: some View {
        Text("E = mc²")
            .font(.system(size: 8, design: .serif).italic())
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity)
    }

    private func lines(_ widths: [CGFloat], align: Alignment = .leading) -> some View {
        GeometryReader { geo in
            VStack(alignment: align == .leading ? .leading : .trailing, spacing: 4) {
                ForEach(Array(widths.enumerated()), id: \.offset) { _, w in
                    Capsule().fill(faint).frame(width: geo.size.width * w, height: 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: align)
        }
        .frame(height: CGFloat(widths.count) * 7)
    }
}

/// The one-time prompt for setting up Tectonic. Says exactly what is fetched and from where.
struct EngineSetup: View {
    let controller: LaTeXController
    @State private var installing = false
    @State private var failure: String?
    @AppStorage(LaTeXController.Keys.allowDownloads) private var allowDownloads = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(controller.engine == nil ? "Set up a TeX engine" : "Compile settings")
                .font(.system(size: 15, weight: .medium))
                .accessibilityAddTraits(.isHeader)

            if let engine = controller.engine {
                LabeledContent("Engine") {
                    Text(engine.name)
                }
                LabeledContent("Location") {
                    Text(engine.executable.path).font(.system(size: 12, design: .monospaced)).foregroundStyle(Hero.muted).textSelection(
                        .enabled)
                }
                if engine.kind == .tectonic {
                    Toggle("Let Tectonic download packages documents need", isOn: $allowDownloads)
                        .toggleStyle(.checkbox)
                    Text("From \(TectonicInstaller.bundleHost), only when a document uses a package that isn’t on this Mac yet")
                        .font(.system(size: 12))
                        .foregroundStyle(Hero.muted)
                }
            } else {
                Text(
                    "Folio uses the TeX already on your Mac (MacTeX or BasicTeX) when there is one. There isn’t one yet, so Folio can set up Tectonic, a free, MIT-licensed TeX engine in a single file."
                )
                .font(.system(size: 13))
                .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 8) {
                    fact(
                        "arrow.down.circle",
                        "Downloads Tectonic \(TectonicInstaller.version) (\(TectonicInstaller.approximateSize)) from \(TectonicInstaller.host), checked against a fixed checksum"
                    )
                    fact(
                        "shippingbox",
                        "On first compile, Tectonic fetches the LaTeX packages your document uses from \(TectonicInstaller.bundleHost), then works offline"
                    )
                    fact("lock", "Nothing about your documents is sent. You can remove it any time in Compile Settings")
                }
                .padding(14)
                .background(Hero.surfaceSecondary, in: .rect(cornerRadius: Hero.Radius.xl))
            }

            if let failure {
                Text(failure).font(.system(size: 12)).foregroundStyle(Color(nsColor: LaTeXTheme.error))
            }

            HStack {
                if controller.engine?.executable == TectonicInstaller.binary {
                    Button("Remove Tectonic") {
                        try? TectonicInstaller.uninstall()
                        controller.engine = TeXEngine.detect().first
                    }
                    .buttonStyle(.hero(.dangerSoft))
                } else if controller.engine == nil {
                    Link("Get MacTeX instead", destination: URL(string: "https://tug.org/mactex/")!)
                        .font(.system(size: 13))
                }
                Spacer()
                Button(controller.engine == nil ? "Not Now" : "Done", role: .cancel) { dismiss() }
                    .buttonStyle(.hero(.tertiary))
                    .keyboardShortcut(.cancelAction)
                if controller.engine == nil {
                    Button(installing ? "Downloading…" : "Download Tectonic") { install() }
                        .buttonStyle(.hero(.primary))
                        .keyboardShortcut(.defaultAction)
                        .disabled(installing)
                }
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func fact(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(Hero.muted).frame(width: 16).accessibilityHidden(true)
            Text(text).font(.system(size: 12)).foregroundStyle(Hero.foreground).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func install() {
        installing = true
        failure = nil
        Task {
            do {
                try await controller.installTectonic()
                dismiss()
            } catch {
                failure = error.localizedDescription
            }
            installing = false
        }
    }
}
