import AppKit
import FolioKit

/// ⌃⌥⌘C: opens the Convert panel for the files selected in the frontmost Finder window.
/// The selection comes from Finder over Apple events, which asks for Automation access once.
final class FinderConvert {
    static let shared = FinderConvert()
    static let key = "automation.finderConvert"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    private var hotkey: GlobalHotKey?
    private let log = Log.make("FinderConvert")

    /// Registers or releases the shortcut to match the Settings switch.
    func update() {
        if Self.isEnabled, hotkey == nil {
            hotkey = GlobalHotKey(.convertSelection) { [weak self] in self?.convertSelection() }
            if hotkey == nil { log.error("Couldn't register ⌃⌥⌘C; another app may use it") }
        } else if !Self.isEnabled {
            hotkey?.cancel()
            hotkey = nil
        }
    }

    func convertSelection() {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else {
            return Self.tell("Select files in Finder first", "Press ⌃⌥⌘C while a Finder window is in front.")
        }
        switch Self.selection() {
        case .success(let urls) where !urls.isEmpty:
            ConvertFlow.present(urls)
        case .success:
            Self.tell("Select files in Finder first", "Nothing is selected.")
        case .failure(let failure):
            let denied = failure.value
            Self.tell(
                denied ? "Folio can't read Finder's selection" : "Couldn't read Finder's selection",
                denied
                    ? "Turn on Folio in System Settings › Privacy & Security › Automation (under Folio, switch on Finder)."
                    : "Try again in a moment.")
        }
    }

    /// The selected files, or `denied` (true when Automation access is off).
    private static func selection() -> Result<[URL], Denied> {
        var error: NSDictionary?
        let script = NSAppleScript(source: #"tell application "Finder" to get selection as alias list"#)
        guard let list = script?.executeAndReturnError(&error) else {
            // -1743: not allowed to send Apple events to Finder; -1744: would need to ask, and can't.
            let code = error?["NSAppleScriptErrorNumber"] as? Int
            return .failure(Denied(value: code == -1743 || code == -1744))
        }
        let count = list.numberOfItems
        let urls = (count > 0 ? Array(1...count) : []).compactMap { index in
            list.atIndex(index)?.coerce(toDescriptorType: 0x6675_726C)  // 'furl'
                .flatMap { $0.stringValue.flatMap(URL.init(string:)) }
        }
        return .success(urls.filter(\.isFileURL))
    }

    private struct Denied: Error { let value: Bool }

    private static func tell(_ message: String, _ hint: String) {
        ResultCard.show([ConvertRow(name: "Finder", bytesIn: 0, failed: true, message: message, hint: hint)])
    }
}
