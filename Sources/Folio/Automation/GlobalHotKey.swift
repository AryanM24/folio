import Carbon.HIToolbox

/// System-wide shortcuts through Carbon's `RegisterEventHotKey`: the one public API for this
/// that needs no Accessibility permission. Carbon calls back on the main thread.
final class GlobalHotKey {
    /// Every shortcut Folio registers, all ⌃⌥⌘ plus a letter. `id` tells them apart in the callback.
    enum Shortcut: UInt32 {
        case optimizeClipboard = 1, convertSelection = 2

        var keyCode: Int { self == .optimizeClipboard ? kVK_ANSI_O : kVK_ANSI_C }
        var display: String { self == .optimizeClipboard ? "⌃⌥⌘O" : "⌃⌥⌘C" }
    }

    static let display = Shortcut.optimizeClipboard.display

    private var ref: EventHotKeyRef?
    private let shortcut: Shortcut
    // A C callback can't capture, so the actions live here, by shortcut id.
    private static var actions: [UInt32: () -> Void] = [:]
    private static var handler: EventHandlerRef?

    /// `nil` when the shortcut is taken or can't be registered.
    init?(_ shortcut: Shortcut = .optimizeClipboard, action: @escaping () -> Void) {
        guard Self.installHandler() else { return nil }
        let id = EventHotKeyID(signature: OSType(0x466F_6C6F), id: shortcut.rawValue)  // "Folo"
        let modifiers = UInt32(cmdKey | optionKey | controlKey)
        var registered: EventHotKeyRef?
        guard RegisterEventHotKey(UInt32(shortcut.keyCode), modifiers, id, GetApplicationEventTarget(), 0, &registered) == noErr
        else { return nil }
        ref = registered
        self.shortcut = shortcut
        Self.actions[shortcut.rawValue] = action
    }

    func cancel() {
        UnregisterEventHotKey(ref)
        Self.actions[shortcut.rawValue] = nil
    }

    /// One handler serves every hotkey; it stays installed for the life of the app.
    private static func installHandler() -> Bool {
        guard handler == nil else { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        return InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ in
                var pressed = EventHotKeyID()
                let status = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &pressed)
                if status == noErr { MainActor.assumeIsolated { GlobalHotKey.actions[pressed.id]?() } }
                return noErr
            }, 1, &spec, nil, &handler) == noErr
    }
}
