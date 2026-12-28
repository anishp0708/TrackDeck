import AppKit

/// A still picture of the pointer, shown at the locked point while the real pointer is hidden
/// during a Command + Shift touch.
///
/// Why: the trackpad moves the real pointer on screen before any event tap sees the
/// movement, so even when it's put straight back on every movement it twitches by a few
/// points. Hiding it and showing an identical picture that never moves looks exactly like a
/// pointer that stays still. The picture is the pointer's own current image (arrow, text
/// cursor, hand, …), in a window that clicks and scrolls pass straight through.
@MainActor
final class PointerStandIn {
    private var window: NSWindow?

    /// The pointer's current image, read before it's hidden.
    static func currentPointer() -> NSCursor {
        NSCursor.currentSystem ?? NSCursor.arrow
    }

    /// Shows `cursor`'s picture with its hot spot on `point` (global display coordinates,
    /// top-left origin, like CGEvent locations).
    func show(_ cursor: NSCursor, at point: CGPoint) {
        let image = cursor.image
        // Drawn at the size set in System Settings › Accessibility › Display › Pointer size,
        // like the real pointer.
        let scale = Self.pointerSize()
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let hotSpot = CGPoint(x: cursor.hotSpot.x * scale, y: cursor.hotSpot.y * scale)
        guard size.width > 0, size.height > 0,
              let primaryHeight = NSScreen.screens.first?.frame.height else { return }
        // AppKit measures from the bottom of the primary screen; the hot spot from the top left.
        let origin = CGPoint(x: point.x - hotSpot.x,
                             y: primaryHeight - point.y - (size.height - hotSpot.y))
        let frame = CGRect(origin: origin, size: size)
        let window = self.window ?? Self.makeWindow()
        self.window = window
        (window.contentView as? NSImageView)?.image = image
        window.setFrame(frame, display: true)
        window.orderFrontRegardless()
    }

    /// The pointer size from System Settings (1 is normal), within the range it allows.
    static func pointerSize() -> CGFloat {
        let value = CFPreferencesCopyAppValue("mouseDriverCursorSize" as CFString,
                                              "com.apple.universalaccess" as CFString)
        let size = (value as? NSNumber)?.doubleValue ?? 1
        return CGFloat(min(max(size, 1), 4))
    }

    /// Takes the picture away. Always safe to call.
    func hide() {
        window?.orderOut(nil)
    }

    private static func makeWindow() -> NSWindow {
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        // Clicks and scrolls go straight through to the window underneath.
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.cursorWindow)) - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle,
                                     .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        let imageView = NSImageView()
        imageView.imageScaling = .scaleProportionallyUpOrDown
        window.contentView = imageView
        return window
    }
}
