import FolioKit
import SwiftUI

/// The panes of Settings. Settings live in the workspace window, not a separate one:
/// the sidebar turns into this list (like Codex), and ⌘, or the sidebar's Settings row
/// opens it. Each editor stores its preferences under `<module>.<key>` in `UserDefaults`.
enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case general, editor, automations, agents, generative, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .editor: "Text & Code"
        case .automations: "Automations"
        case .agents: "Agents"
        case .generative: "Generative AI"
        case .about: "About & Updates"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .editor: "chevron.left.forwardslash.chevron.right"
        case .automations: "wand.and.stars"
        case .agents: "terminal"
        case .generative: "cloud"
        case .about: "info.circle"
        }
    }

    var summary: String {
        switch self {
        case .general: "How the workspace opens, where new files go and how they're shown."
        case .editor: "The editor for text, code, Markdown, JSON and other plain-text files."
        case .automations: "Shrink images as they arrive and run rules on folders you choose. Both run while Folio is open."
        case .agents:
            "Agents like Claude Code can convert, compress and read files on this Mac through Folio. Files stay on your Mac, and Folio only ever writes new files."
        case .generative:
            "Optional, and off. Make images, video and audio with your own fal.ai, Replicate or ElevenLabs account. This is the only part of Folio that sends your prompts or media off this Mac."
        case .about: "Folio \(Updater.shared.current), free and open source."
        }
    }

    /// Words the ⌘K menu matches, so "font" or "screenshot" finds the right pane.
    var keywords: String {
        switch self {
        case .general: "launch startup library folder grid list view saving autosave revert"
        case .editor: "font size tab width wrap lines line numbers code markdown text editor"
        case .automations: "auto optimize clipboard screenshots hotkey shortcut folder rules watch downloads"
        case .agents: "claude code mcp cursor codex command line terminal cli ai"
        case .generative: "generate ai cloud fal replicate elevenlabs api key keychain image video audio voice privacy network upscale"
        case .about: "version update check updates changelog github website help report issue license"
        }
    }
}

/// One pane, in the content area: a quiet summary, then grouped cards of rows.
struct SettingsPage: View {
    let pane: SettingsPane

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text(pane.summary)
                    .font(.system(size: 13))
                    .foregroundStyle(Hero.muted)
                    .fixedSize(horizontal: false, vertical: true)
                switch pane {
                case .general: GeneralSettings()
                case .editor: CodeSettings()
                case .automations: AutomationSettings()
                case .agents: AgentsSettings()
                case .generative: GenerativeAISettings()
                case .about: AboutSettings()
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.top, 8)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity)
        }
        .scrollIndicators(.automatic)
        .id(pane)
    }
}

// MARK: - Building blocks

/// A titled card of rows separated by hairlines.
struct SettingsSection<Content: View>: View {
    let title: String
    var footer: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Hero.muted)
                .padding(.leading, 4)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                Group(subviews: content) { rows in
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Rectangle().fill(Hero.separator).frame(height: 1).padding(.horizontal, 16) }
                        row
                    }
                }
            }
            .heroCard(padding: 0)
            if let footer {
                Text(footer)
                    .font(.system(size: 12))
                    .foregroundStyle(Hero.muted)
                    .padding(.leading, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A label and one-line explanation on the left, the control on the right.
struct SettingsRow<Control: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Hero.foreground)
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Hero.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 52)
        .accessibilityElement(children: .combine)
    }
}

/// A row whose control is an on/off switch.
struct SettingsToggle: View {
    let title: String
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        SettingsRow(title: title, detail: detail) {
            // The Hero switch draws its label, and the row already shows the title.
            Toggle(isOn: $isOn) { EmptyView() }
                .toggleStyle(.hero)
                .accessibilityLabel(title)
        }
    }
}

// MARK: - Panes

private struct GeneralSettings: View {
    /// Named for the window the workspace replaced, so existing choices carry over.
    @AppStorage("general.showWelcome") private var showWorkspace = true
    @AppStorage(ViewMode.key) private var viewMode = ViewMode.grid.rawValue
    @State private var libraryPath = Library.url.path(percentEncoded: false)

    var body: some View {
        SettingsSection(title: "Workspace") {
            SettingsToggle(
                title: "Open the workspace at launch", detail: "Otherwise Folio starts with just the menu-bar shelf.", isOn: $showWorkspace)
            SettingsRow(title: "Show files as") {
                Picker("Show files as", selection: $viewMode) {
                    Text("Grid").tag(ViewMode.grid.rawValue)
                    Text("List").tag(ViewMode.list.rawValue)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .onChange(of: viewMode) { WorkspaceModel.shared.viewMode = ViewMode(rawValue: viewMode) ?? .grid }
            }
        }
        SettingsSection(title: "Library") {
            SettingsRow(title: "Library folder", detail: (libraryPath as NSString).abbreviatingWithTildeInPath) {
                HStack(spacing: 8) {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: libraryPath)])
                    }
                    .buttonStyle(.hero(.ghost, size: .sm))
                    Button("Change…", action: chooseLibrary)
                        .buttonStyle(.hero(.secondary, size: .sm))
                        .disabled(Library.isIsolated)
                }
            }
        }
        SettingsSection(title: "Saving") {
            SettingsRow(
                title: "Saves as you edit",
                detail: "There's no Save to forget. Use File › Revert To to go back to any earlier version of a file."
            ) { Image(systemName: "checkmark.circle.fill").foregroundStyle(Hero.success) }
        }
        SpaceSettings()
    }

    /// New files are saved in the library folder; pick any folder, existing or new.
    private func chooseLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.message = "Choose where Folio saves new files."
        panel.directoryURL = Library.url
        guard panel.runModal() == .OK, let url = panel.url else { return }
        WorkspaceModel.shared.setLibrary(url)
        libraryPath = url.path(percentEncoded: false)
    }
}

/// Whether Space (spacefs.com) is here, who is signed in, and its mounted drives.
private struct SpaceSettings: View {
    private var model: WorkspaceModel { .shared }
    @State private var account: String?

    var body: some View {
        let drives = model.spaceDrives
        let detected = SpaceDrives.isInstalled || !drives.isEmpty
        SettingsSection(
            title: "Space",
            footer: "Folio only reads the files you open on a Space drive, so browsing a big folder doesn't download it."
        ) {
            SettingsRow(
                title: detected ? "Space is detected" : "Space isn't detected",
                detail: detected ? nil : "Install Space from spacefs.com and its drives show up in the sidebar."
            ) {
                HStack(spacing: 8) {
                    Button("Open Space") {
                        if let app = model.spaceAppURL {
                            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
                        }
                    }
                    .buttonStyle(.hero(.secondary, size: .sm))
                    .disabled(model.spaceAppURL == nil)
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([drives.first?.url ?? SpaceDrives.defaultRoot])
                    }
                    .buttonStyle(.hero(.ghost, size: .sm))
                    .disabled(!detected)
                }
            }
            if SpaceCLI.executable != nil {
                SettingsRow(title: "Signed in as", detail: account ?? "Not signed in, or the space command didn't answer.") { EmptyView() }
            }
            SettingsRow(
                title: "Mounted drives",
                detail: drives.isEmpty ? "None mounted." : drives.map(\.name).joined(separator: ", ")
            ) { EmptyView() }
        }
        .task {
            model.refreshSpace()
            account = await Task.detached {
                let output = SpaceCLI.run(["whoami"], timeout: 5)
                return output.succeeded ? SpaceHistory.parseWhoami(output.out) : nil
            }.value
        }
    }
}

private struct CodeSettings: View {
    @AppStorage("code.fontSize") private var fontSize = 13.0
    @AppStorage("code.wrapLines") private var wrapLines = true
    @AppStorage("code.showLineNumbers") private var showLineNumbers = true
    @AppStorage("code.tabWidth") private var tabWidth = 4

    var body: some View {
        SettingsSection(title: "Editor") {
            SettingsRow(title: "Font size", detail: "\(Int(fontSize)) pt") {
                Stepper("Font size", value: $fontSize, in: 9...28).labelsHidden()
            }
            SettingsRow(title: "Tab width") {
                Picker("Tab width", selection: $tabWidth) {
                    ForEach([2, 4, 8], id: \.self) { Text("\($0) spaces").tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            SettingsToggle(
                title: "Wrap lines", detail: "Long lines continue on the next line instead of scrolling sideways.", isOn: $wrapLines)
            SettingsToggle(title: "Show line numbers", isOn: $showLineNumbers)
        }
    }
}

/// The hotkey, then the same auto-optimize card, folder rules and activity as before.
private struct AutomationSettings: View {
    @Bindable var optimizer = AutoOptimizer.shared
    @AppStorage(FinderConvert.key) private var finderConvert = true

    var body: some View {
        SettingsSection(title: "Shortcut") {
            SettingsToggle(
                title: "Convert Finder selection with \(GlobalHotKey.Shortcut.convertSelection.display)",
                detail: "Opens the Convert panel for the files selected in Finder. macOS asks once to let Folio control Finder.",
                isOn: $finderConvert
            )
            .onChange(of: finderConvert) { FinderConvert.shared.update() }
            SettingsToggle(
                title: "Optimize the clipboard with \(GlobalHotKey.display)",
                detail: "Works in any app, whether or not copied images are optimized automatically.", isOn: $optimizer.hotkeyEnabled)
        }
        AutomationsView()
    }
}

private struct AboutSettings: View {
    @AppStorage(Updater.automaticKey) private var updateAutomatically = true
    private var updater: Updater { .shared }

    var body: some View {
        HStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Folio").font(.system(size: 20, weight: .semibold)).foregroundStyle(Hero.foreground)
                Text("Version \(updater.current)").font(.system(size: 13)).foregroundStyle(Hero.muted).monospacedDigit()
            }
        }
        SettingsSection(title: "Updates") {
            SettingsToggle(title: "Update automatically", detail: status, isOn: $updateAutomatically)
                .onChange(of: updateAutomatically) { updater.start() }
            SettingsRow(title: "Check now", detail: "Folio checks GitHub once a day. Nothing about you or your files is sent.") {
                if case .ready(let version) = updater.state {
                    Button("Restart to Update to \(version)") { updater.restart() }
                        .buttonStyle(.hero(.primary, size: .sm))
                } else {
                    Button("Check for Updates") { updater.checkNow() }
                        .buttonStyle(.hero(.secondary, size: .sm))
                        .disabled(updater.state == .checking || isDownloading)
                }
            }
        }
        SettingsSection(title: "Links") {
            link("Website", "folio-kappa-lac.vercel.app", "https://folio-kappa-lac.vercel.app")
            link("What's new", "Release notes for every version", "https://github.com/AryanM24/folio/releases")
            link("Source code", "github.com/AryanM24/folio", "https://github.com/AryanM24/folio")
            link("Report an issue", "Bugs and ideas on GitHub", "https://github.com/AryanM24/folio/issues/new/choose")
        }
    }

    private var isDownloading: Bool {
        if case .downloading = updater.state { true } else { false }
    }

    private var status: String {
        switch updater.state {
        case .checking: "Checking…"
        case .upToDate: "Folio \(updater.current) is the latest version."
        case .ready(let version): "Folio \(version) installs when you quit."
        case .downloading(let version): "Downloading Folio \(version)…"
        case .failed(let reason): reason
        case .idle: "New versions download in the background and install when you quit."
        }
    }

    private func link(_ title: String, _ detail: String, _ url: String) -> some View {
        SettingsRow(title: title, detail: detail) {
            Link(destination: URL(string: url)!) {
                Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .medium)).foregroundStyle(Hero.muted)
                    .frame(width: 32, height: 32)
                    .contentShape(.rect)
            }
            .accessibilityLabel("Open \(title)")
        }
    }
}
