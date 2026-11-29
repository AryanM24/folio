import AppKit  // not Foundation: with Testing it needs an overlay the Command Line Tools lack
import Testing

@testable import Folio

@Suite("Command menu and settings")
@MainActor
struct CommandMenuTests {
    private func entry(_ title: String, keywords: String = "") -> CommandPalette.Entry {
        CommandPalette.Entry(id: title, title: title, subtitle: "", symbol: "gearshape", section: .settings, keywords: keywords) {}
    }

    @Test func titlesOutrankKeywords() throws {
        let byTitle = try #require(CommandPalette.score("font", entry("Font size")))
        let byKeyword = try #require(CommandPalette.score("font", entry("Text & Code Settings", keywords: "font size tab width")))
        #expect(byTitle > byKeyword)
        #expect(CommandPalette.score("zzz", entry("Font size")) == nil)
    }

    @Test func everyPaneIsFindable() {
        for pane in SettingsPane.allCases {
            #expect(!pane.keywords.isEmpty && !pane.summary.isEmpty)
        }
        #expect(SettingsPane.automations.keywords.contains("screenshots"))
    }

    @Test func settingsComeBackToWhereYouWere() {
        let model = WorkspaceModel.shared
        model.go(.tools)
        model.openSettings(.editor)
        #expect(model.destination == .settings(.editor))
        model.openSettings(.about)
        #expect(model.destination == .settings(.about))
        model.closeSettings()
        #expect(model.destination == .tools)
        model.go(.home)
    }
}
