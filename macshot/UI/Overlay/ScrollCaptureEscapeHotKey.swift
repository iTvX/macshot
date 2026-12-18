import Cocoa
import Carbon

/// Escape, with or without Shift, as a system-wide hot key while a scroll
/// capture runs: the app being captured has keyboard focus, and the hot key
/// takes the key before it gets there.
///
/// Carbon hot keys need no permission, unlike the event tap this replaces,
/// which needed the control permission (System & App Protection Override from
/// macOS 27.3) and listed MacShot among the apps controlling the Mac while it
/// ran. Hot key events arrive on the main thread.
final class ScrollCaptureEscapeHotKey {

    /// 'MSES': MacShot Escape for Scroll capture. `HotkeyManager` uses its own
    /// signature and passes on events that aren't its own, and so does this.
    private static let signature: OSType = 0x4D53_4553

    /// Plain Escape and Shift-Escape. Chords stay with their app.
    static let modifierSets: [UInt32] = [0, UInt32(shiftKey)]

    private let onEscape: () -> Void
    private var hotKeys: [EventHotKeyRef] = []
    private var handler: EventHandlerRef?

    init(onEscape: @escaping () -> Void) {
        self.onEscape = onEscape
    }

    /// Whether a hot key event is one of these.
    static func isOwn(_ id: EventHotKeyID) -> Bool {
        id.signature == signature && (1...modifierSets.count).contains(Int(id.id))
    }

    /// Registers the hot keys. False if any of them can't be registered, in
    /// which case nothing stays registered.
    func register() -> Bool {
        guard handler == nil else { return true }
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var id = EventHotKeyID()
                let read = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                             EventParamType(typeEventHotKeyID), nil,
                                             MemoryLayout<EventHotKeyID>.size, nil, &id)
                guard read == noErr, ScrollCaptureEscapeHotKey.isOwn(id) else { return OSStatus(eventNotHandledErr) }
                let hotKey = Unmanaged<ScrollCaptureEscapeHotKey>.fromOpaque(userData).takeUnretainedValue()
                MainActor.assumeIsolated { hotKey.onEscape() }
                return noErr
            },
            1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else {
            handler = nil
            return false
        }
        for (index, modifiers) in Self.modifierSets.enumerated() {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: Self.signature, id: UInt32(index + 1))
            guard RegisterEventHotKey(UInt32(kVK_Escape), modifiers, id, GetEventDispatcherTarget(), 0, &ref) == noErr,
                  let ref else {
                unregister()
                return false
            }
            hotKeys.append(ref)
        }
        return true
    }

    func unregister() {
        hotKeys.forEach { UnregisterEventHotKey($0) }
        hotKeys.removeAll()
        if let handler { RemoveEventHandler(handler) }
        handler = nil
    }

    deinit {
        // Released without unregister(): the handler holds an unretained
        // pointer to this object, so it must not outlive it.
        hotKeys.forEach { UnregisterEventHotKey($0) }
        if let handler { RemoveEventHandler(handler) }
    }
}
