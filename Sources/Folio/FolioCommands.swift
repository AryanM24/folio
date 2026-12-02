import FolioKit
import SwiftUI

/// App-wide menu additions. Editor-specific menus live in each editor module.
struct FolioCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // Settings open in the workspace's sidebar, not a window of their own.
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                openWindow(id: WorkspaceWindow.id)
                WorkspaceModel.shared.openSettings()
            }
            .keyboardShortcut(",")
        }
        CommandGroup(after: .appInfo) {
            if case .ready(let version) = Updater.shared.state {
                Button("Restart to Update to \(version)") { Updater.shared.restart() }
            } else {
                Button("Check for Updates…") { Updater.shared.checkNow() }
            }
        }
        CommandGroup(after: .importExport) {
            Menu("Tools") {
                ForEach(ToolCatalog.all) { tool in
                    Button(tool.title) { ToolRunner.shared.start(tool) }
                }
            }
            .disabled(ToolCatalog.all.isEmpty)
        }
        CommandGroup(after: .sidebar) {
            Button("Agent") { NotificationCenter.default.post(name: .toggleAgentPanel, object: NSApp.keyWindow) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .help) {
            Link("Folio Help", destination: URL(string: "https://github.com/AryanM24/folio#readme")!)
            Link("Report an Issue", destination: URL(string: "https://github.com/AryanM24/folio/issues/new/choose")!)
        }
    }
}
