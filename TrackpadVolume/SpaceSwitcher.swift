import AppKit
import CoreGraphics
import Foundation

/// Switches to the desktop space on the left or right by sending the macOS keyboard
/// shortcuts "Move left a space" and "Move right a space" (Keyboard Shortcuts › Mission
/// Control). It changes which space you're looking at; it never moves a window.
///
/// The shortcuts are read from com.apple.symbolichotkeys every time, so a changed shortcut
/// is followed. A shortcut that's turned off is never turned on; the menu says so instead.
nonisolated enum SpaceSwitcher {
    /// One of the two shortcuts, as configured in System Settings.
    struct Shortcut: Equatable {
        let keyCode: CGKeyCode
        let flags: CGEventFlags
        let isEnabled: Bool
    }

    enum Outcome: Equatable {
        /// The key events were sent.
        case sent
        /// Already at the first or last space: nothing was sent.
        case atEdge
        /// The shortcut is turned off in System Settings: nothing was sent.
        case shortcutOff
        /// The events couldn't be created or posted.
        case failed
    }

    /// IDs in com.apple.symbolichotkeys.
    private static let moveLeftID = "79"
    private static let moveRightID = "81"
    private static let leftArrow: CGKeyCode = 123
    private static let rightArrow: CGKeyCode = 124

    /// Human-readable shortcut names, as shown in System Settings.
    static func name(of direction: GestureEngine.SpaceDirection) -> String {
        direction == .left ? "Move left a space" : "Move right a space"
    }

    // MARK: - Reading the shortcuts

    /// The configured shortcut. If there's no entry (never changed), it's the default:
    /// on, Control + Left/Right Arrow.
    static func shortcut(for direction: GestureEngine.SpaceDirection) -> Shortcut {
        let id = direction == .left ? moveLeftID : moveRightID
        let defaultKey = direction == .left ? leftArrow : rightArrow
        let fallback = Shortcut(keyCode: defaultKey, flags: eventFlags(keyCode: defaultKey, modifiers: 0x40000),
                                isEnabled: true)

        let domain = "com.apple.symbolichotkeys" as CFString
        // Pick up changes made in System Settings since the last read.
        CFPreferencesAppSynchronize(domain)
        guard let all = CFPreferencesCopyAppValue("AppleSymbolicHotKeys" as CFString, domain) as? [String: Any],
              let entry = all[id] as? [String: Any] else {
            return fallback
        }
        let enabled = (entry["enabled"] as? NSNumber)?.boolValue ?? true
        guard let value = entry["value"] as? [String: Any],
              let parameters = value["parameters"] as? [NSNumber], parameters.count >= 3,
              parameters[1].intValue != 65535 else {
            // An entry without a usable key: keep the default key but respect "enabled".
            return Shortcut(keyCode: fallback.keyCode, flags: fallback.flags, isEnabled: enabled)
        }
        let keyCode = CGKeyCode(truncatingIfNeeded: parameters[1].intValue)
        let modifiers = UInt64(truncatingIfNeeded: parameters[2].intValue)
        return Shortcut(keyCode: keyCode, flags: eventFlags(keyCode: keyCode, modifiers: modifiers),
                        isEnabled: enabled)
    }

    /// Turns the stored modifier mask into the exact flags a real key press would carry.
    /// The stored mask uses the same bits as CGEventFlags for Shift, Control, Option,
    /// Command and Fn. Arrow keys always carry the Fn and numeric pad flags as well.
    static func eventFlags(keyCode: CGKeyCode, modifiers: UInt64) -> CGEventFlags {
        let known: [CGEventFlags] = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn]
        var flags: CGEventFlags = []
        for flag in known where modifiers & flag.rawValue != 0 {
            flags.insert(flag)
        }
        if (123...126).contains(keyCode) {
            flags.insert(.maskSecondaryFn)
            flags.insert(.maskNumericPad)
        }
        return flags
    }

    /// Which shortcuts are turned off, for the menu.
    static func disabledShortcuts() -> [GestureEngine.SpaceDirection] {
        [.left, .right].filter { !shortcut(for: $0).isEnabled }
    }

    // MARK: - Switching

    /// Moves one space left or right.
    static func switchSpace(_ direction: GestureEngine.SpaceDirection) -> Outcome {
        let shortcut = shortcut(for: direction)
        guard shortcut.isEnabled else { return .shortcutOff }
        if isAtEdge(moving: direction) { return .atEdge }
        return post(shortcut) ? .sent : .failed
    }

    /// Posts the key down and key up from a private event source, so the Command and Shift
    /// keys being physically held don't leak into these events. Every event carries exactly
    /// the shortcut's flags. No modifier key events are sent, so nothing can get stuck.
    static func post(_ shortcut: Shortcut) -> Bool {
        guard let source = CGEventSource(stateID: .privateState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: shortcut.keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: shortcut.keyCode, keyDown: false)
        else {
            print("TrackpadVolume: couldn't create the space shortcut events")
            return false
        }
        down.flags = shortcut.flags
        up.flags = shortcut.flags
        down.post(tap: .cghidEventTap)
        // The key up is always sent right after the key down.
        up.post(tap: .cghidEventTap)
        return true
    }

    // MARK: - First / last space

    /// True if the display with the pointer is already at its first (moving left) or last
    /// (moving right) space. Returns false if this can't be worked out, and the shortcut is
    /// sent anyway (macOS itself does nothing at the edge).
    static func isAtEdge(moving direction: GestureEngine.SpaceDirection) -> Bool {
        guard let spaces = ManagedSpaces.forDisplayWithPointer(),
              let index = spaces.ids.firstIndex(of: spaces.current) else { return false }
        return direction == .left ? index == 0 : index == spaces.ids.count - 1
    }
}

/// Reads the list of spaces per display from WindowServer, using the private
/// CGSCopyManagedDisplaySpaces (looked up at runtime; nil if it's missing).
nonisolated private enum ManagedSpaces {
    private typealias DefaultConnection = @convention(c) () -> Int32
    private typealias CopyManagedDisplaySpaces = @convention(c) (Int32) -> Unmanaged<CFArray>?

    /// The space IDs on the display under the pointer, in order, and the current one.
    static func forDisplayWithPointer() -> (ids: [Int], current: Int)? {
        let searchAll = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let connectionSymbol = dlsym(searchAll, "_CGSDefaultConnection"),
              let copySymbol = dlsym(searchAll, "CGSCopyManagedDisplaySpaces") else { return nil }
        let connection = unsafeBitCast(connectionSymbol, to: DefaultConnection.self)()
        let copy = unsafeBitCast(copySymbol, to: CopyManagedDisplaySpaces.self)
        guard let displays = copy(connection)?.takeRetainedValue() as? [[String: Any]],
              !displays.isEmpty else { return nil }

        // With "Displays have separate Spaces" off there is one entry for all displays.
        let entry: [String: Any]?
        if displays.count == 1 {
            entry = displays.first
        } else {
            let uuid = pointerDisplayUUID()
            entry = displays.first { ($0["Display Identifier"] as? String) == uuid }
        }
        guard let entry,
              let current = (entry["Current Space"] as? [String: Any])?["ManagedSpaceID"] as? Int,
              let list = entry["Spaces"] as? [[String: Any]] else { return nil }
        let ids = list.compactMap { $0["ManagedSpaceID"] as? Int }
        return ids.isEmpty ? nil : (ids, current)
    }

    /// The UUID string of the display containing the pointer.
    private static func pointerDisplayUUID() -> String? {
        guard let location = CGEvent(source: nil)?.location else { return nil }
        var display: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(location, 1, &display, &count) == .success, count > 0,
              let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }
}
