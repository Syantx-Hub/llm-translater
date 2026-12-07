import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Pauses and resumes whatever is playing, in any app, with the keyboard's play/pause key:
/// macOS sends it to the app that's playing (a browser tab, IINA, VLC, QuickTime, Music).
/// Posting a key to another app needs the Accessibility permission.
///
/// The key toggles: it can't say "pause". Callers check they hear sound first, so they
/// never start a paused video, and never wake Music when nothing is playing.
@MainActor
enum PlayerControl {
    /// Whether the app may post keys. `ask` shows macOS's prompt (once; later it's in
    /// System Settings › Privacy & Security › Accessibility).
    static func hasAccess(ask: Bool) -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: ask] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func playPause() {
        // NX_KEYTYPE_PLAY, as the keyboard sends it: a key down, then a key up.
        let play = 16
        for down in [true, false] {
            let state = down ? 0xA : 0xB
            NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                               timestamp: 0, windowNumber: 0, context: nil, subtype: 8,
                               data1: (play << 16) | (state << 8), data2: -1)?
                .cgEvent?.post(tap: .cghidEventTap)
        }
    }
}

/// System-wide shortcuts that work while the video player is in front. Carbon's hot keys
/// need no permission, unlike watching every key press.
@MainActor
final class HotKeys {
    static let shared = HotKeys()
    private var actions: [UInt32: () -> Void] = [:]
    private var refs: [EventHotKeyRef] = []
    private var installed = false
    /// Key and modifiers already registered, so registering twice doesn't fire twice.
    private var registered: Set<Int> = []

    /// - Parameters:
    ///   - key: a Carbon virtual key code (`kVK_…`).
    ///   - modifiers: Carbon modifier flags (`controlKey | optionKey`).
    func register(key: Int, modifiers: Int, _ action: @escaping () -> Void) {
        guard registered.insert(key << 16 | modifiers).inserted else { return }
        install()
        let id = UInt32(actions.count + 1)
        var ref: EventHotKeyRef?
        let hotKey = EventHotKeyID(signature: OSType(0x5342_544C), id: id) // "SBTL"
        guard RegisterEventHotKey(UInt32(key), UInt32(modifiers), hotKey, GetApplicationEventTarget(), 0, &ref) == noErr,
              let ref else { return } // taken by another app: that shortcut just doesn't work here
        actions[id] = action
        refs.append(ref)
    }

    private func install() {
        guard !installed else { return }
        installed = true
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var hotKey = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
            // Carbon calls this on the main thread.
            MainActor.assumeIsolated { HotKeys.shared.actions[hotKey.id]?() }
            return noErr
        }, 1, &pressed, nil, nil)
    }
}
