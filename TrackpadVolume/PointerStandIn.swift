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
        let size = image.size
        guard size.width > 0, size.height > 0,
              let primaryHeight = NSScreen.screens.first?.frame.height else { return }
        // AppKit measures from the bottom of the primary screen; the hot spot from the top left.
        let origin = CGPoint(x: point.x - cursor.hotSpot.x,
                             y: primaryHeight - point.y - (size.height - cursor.hotSpot.y))
        let frame = CGRect(origin: origin, size: size)
        let window = self.window ?? Self.makeWindow()
        self.window = window
        (window.contentView as? NSImageView)?.image = image
        window.setFrame(frame, display: true)
        window.orderFrontRegardless()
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
        imageView.imageScaling = .scaleNone
        window.contentView = imageView
        return window
    }
}
