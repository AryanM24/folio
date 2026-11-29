import Carbon.HIToolbox

/// One system-wide shortcut, ⌃⌥⌘O, through Carbon's `RegisterEventHotKey`: the one public
/// API for this that needs no Accessibility permission. Carbon calls back on the main thread.
final class GlobalHotKey {
    static let display = "⌃⌥⌘O"

    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    // A C callback can't capture, so the action lives here; there is only ever one hotkey.
    private static var action: (() -> Void)?

    /// `nil` when the shortcut is taken or can't be registered.
    init?(action: @escaping () -> Void) {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, _ in
                MainActor.assumeIsolated { GlobalHotKey.action?() }
                return noErr
            }, 1, &spec, nil, &handler)
        guard installed == noErr else { return nil }
        let id = EventHotKeyID(signature: OSType(0x466F_6C6F), id: 1)  // "Folo"
        let modifiers = UInt32(cmdKey | optionKey | controlKey)
        guard RegisterEventHotKey(UInt32(kVK_ANSI_O), modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr else {
            RemoveEventHandler(handler)
            return nil
        }
        Self.action = action
    }

    func cancel() {
        UnregisterEventHotKey(ref)
        RemoveEventHandler(handler)
        Self.action = nil
    }
}
