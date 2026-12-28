import AppKit
import CoreGraphics
import IOKit.hidsystem

/// Presses the system Play/Pause media key, as the keyboard's ⏯ key does: a system-defined
/// key event with NX_KEYTYPE_PLAY, key down then key up. Only used when the media helper
/// isn't available or sent nothing.
nonisolated enum MediaKey {
    /// The subtype macOS uses for the keyboard's special keys (NX_SUBTYPE_AUX_CONTROL_BUTTONS).
    private static let auxControlButtons: Int16 = 8
    private static let keyDown = 0xA
    private static let keyUp = 0xB

    /// Presses and releases Play/Pause. Call it off the main thread. Returns false if the
    /// events couldn't be made.
    static func pressPlayPause() -> Bool {
        guard let down = event(keyDown), let up = event(keyUp) else {
            print("TrackpadVolume: couldn't create the Play/Pause key events")
            return false
        }
        down.post(tap: .cghidEventTap)
        // The key up always follows the key down.
        up.post(tap: .cghidEventTap)
        return true
    }

    private static func event(_ state: Int) -> CGEvent? {
        let key = Int(NX_KEYTYPE_PLAY)
        let data1 = (key << 16) | (state << 8)
        return NSEvent.otherEvent(
            with: .systemDefined, location: .zero,
            modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
            timestamp: 0, windowNumber: 0, context: nil,
            subtype: auxControlButtons, data1: data1, data2: -1)?.cgEvent
    }
}
