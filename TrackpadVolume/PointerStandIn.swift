import AppKit
import QuartzCore

/// A picture of the pointer, shown at the locked point while the real pointer is hidden
/// during a Command + Shift touch, which stretches toward the swipe and springs back when
/// the finger lifts (see PointerStretch for the maths).
///
/// Why a picture: the trackpad moves the real pointer on screen before any event tap sees
/// the movement, so even when it's put straight back on every movement it twitches by a few
/// points. Hiding it and showing an identical picture looks exactly like a pointer that
/// stays still, and lets it stretch. The picture is the pointer's own current image (arrow,
/// text cursor, hand, …) at the Pointer size setting, drawn sharply for the screen, in a
/// window that clicks and scrolls pass straight through.
///
/// Order, so there's never a flicker or a double pointer: the picture is shown before the
/// real pointer is hidden, and the real pointer is shown before the picture is removed.
@MainActor
final class PointerStandIn: NSObject {
    private var window: NSPanel?
    private let imageLayer = CALayer()
    /// Where the unstretched picture sits in the window (window coordinates, y up).
    private var baseRect = CGRect.zero
    /// The locked point the picture stands on (global display coordinates, y down).
    private var lockPoint: CGPoint?
    /// True while we have hidden the real pointer (each hide is matched by one show).
    private var realPointerHidden = false
    private var stretch = PointerStretch()
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?

    /// True while the picture follows a finger that's down.
    var isFollowingFinger: Bool { stretch.phase == .following }

    /// True while the picture is showing (finger down, or springing back).
    var isShowing: Bool { stretch.showsPicture }

    // MARK: - Control

    /// A Command + Shift finger landed with the pointer locked at `point`. Shows the picture
    /// and hides the real pointer. During a spring back at the same spot it carries on from
    /// the current shape and speed. If the pointer's image can't be read (or the pointer
    /// can't be hidden), nothing is shown and the real pointer stays visible.
    func begin(at point: CGPoint, stretchOff: Bool) {
        if stretch.showsPicture {
            if point == lockPoint {
                stretch.fingerLanded()
                return
            }
            finish()
        }
        guard BackgroundCursor.isAllowed, let cursor = NSCursor.currentSystem,
              setUpPicture(of: cursor, at: point) else { return }
        var settings = PointerStretch.Settings()
        settings.stretchOff = stretchOff
        stretch = PointerStretch(settings: settings)
        stretch.fingerLanded()
        lockPoint = point
        render()
        // Picture first, then hide the real pointer.
        window?.orderFrontRegardless()
        realPointerHidden = CGDisplayHideCursor(CGMainDisplayID()) == .success
        guard realPointerHidden else {
            // Hiding failed: the real pointer stays, so the picture must go.
            stretch.end(.click)
            finish()
            return
        }
        startLink()
    }

    /// The finger moved: `pull` is nil until the direction is decided (no stretch).
    func follow(_ pull: PointerStretch.Pull?) {
        stretch.follow(pull)
    }

    /// The gesture ended. A lift springs back (the pointer is already free); every other
    /// ending brings the real pointer back at once.
    func end(_ ending: PointerStretch.Ending) {
        stretch.end(ending)
        if !stretch.showsPicture { finish() }
    }

    // MARK: - Frames

    @objc private func step(_ link: CADisplayLink) {
        let now = link.targetTimestamp
        let dt = lastTimestamp.map { now - $0 } ?? 0
        lastTimestamp = now
        // Moving the pointer during the spring back ends it at once.
        if stretch.phase == .springingBack, let lockPoint,
           let location = CGEvent(source: nil)?.location,
           abs(location.x - lockPoint.x) > 1.5 || abs(location.y - lockPoint.y) > 1.5 {
            end(.pointerMoved)
            return
        }
        // Capped, so a stalled frame can't make the spring leap.
        stretch.step(min(dt, 0.05))
        if stretch.showsPicture {
            render()
        } else {
            finish()
        }
    }

    private func render() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.frame = stretch.frame(for: baseRect)
        CATransaction.commit()
    }

    private func startLink() {
        link?.invalidate()
        lastTimestamp = nil
        guard let window else { return }
        let newLink = window.displayLink(target: self, selector: #selector(step(_:)))
        let fastest = Float(max(window.screen?.maximumFramesPerSecond ?? 60, 60))
        newLink.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: fastest,
                                                           preferred: fastest)
        newLink.add(to: .main, forMode: .common)
        link = newLink
    }

    /// The real pointer back first, then the picture away.
    private func finish() {
        if realPointerHidden {
            CGDisplayShowCursor(CGMainDisplayID())
            realPointerHidden = false
        }
        window?.orderOut(nil)
        link?.invalidate()
        link = nil
        lastTimestamp = nil
        lockPoint = nil
    }

    // MARK: - Picture

    /// Draws `cursor` into the window, with its hot spot on `point`. False if its image
    /// can't be read.
    private func setUpPicture(of cursor: NSCursor, at point: CGPoint) -> Bool {
        let image = cursor.image
        // Drawn at the size set in System Settings › Accessibility › Display › Pointer size,
        // like the real pointer.
        let scale = Self.pointerSize()
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let hotSpot = CGPoint(x: cursor.hotSpot.x * scale, y: cursor.hotSpot.y * scale)
        guard size.width > 0, size.height > 0,
              let primaryHeight = NSScreen.screens.first?.frame.height else { return false }
        // AppKit measures from the bottom of the primary screen; the hot spot from the top left.
        let rest = CGRect(x: point.x - hotSpot.x,
                          y: primaryHeight - point.y - (size.height - hotSpot.y),
                          width: size.width, height: size.height)
        // Room for the longest stretch (and its overshoot) on every side, so it's never cut off.
        let margin = (max(size.width, size.height) * GestureConstants.pointerStretchMax).rounded(.up) + 2
        let window = self.window ?? makeWindow()
        self.window = window
        window.setFrame(rest.insetBy(dx: -margin, dy: -margin), display: false)
        let backing = window.screen?.backingScaleFactor
            ?? NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        // Sharp even at the longest stretch.
        let detail = backing * (1 + GestureConstants.pointerStretchMax)
        guard let picture = Self.rasterize(image, size: size, scale: detail) else { return false }
        baseRect = CGRect(x: margin, y: margin, width: size.width, height: size.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = picture
        imageLayer.contentsScale = backing
        imageLayer.frame = baseRect
        CATransaction.commit()
        return true
    }

    /// The pointer size from System Settings (1 is normal), within the range it allows.
    static func pointerSize() -> CGFloat {
        let value = CFPreferencesCopyAppValue("mouseDriverCursorSize" as CFString,
                                              "com.apple.universalaccess" as CFString)
        let size = (value as? NSNumber)?.doubleValue ?? 1
        return CGFloat(min(max(size, 1), 4))
    }

    /// The image drawn at `size` points with `scale` pixels per point, filling the whole bitmap.
    static func rasterize(_ image: NSImage, size: CGSize, scale: CGFloat) -> CGImage? {
        let pixelsWide = Int((size.width * scale).rounded(.up))
        let pixelsHigh = Int((size.height * scale).rounded(.up))
        guard pixelsWide > 0, pixelsHigh > 0,
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelsWide,
                                            pixelsHigh: pixelsHigh, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                            bitsPerPixel: 0) else { return nil }
        // The size in points must be set before the drawing context is made: the context
        // takes its scale from it. Set afterwards, the image is drawn at one pixel per point
        // and only fills a corner of the bitmap, so the pointer looks far too small.
        bitmap.size = size
        guard let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        image.draw(in: CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return bitmap.cgImage
    }

    private func makeWindow() -> NSPanel {
        let window = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        // Clicks and scrolls go straight through to the window underneath.
        window.ignoresMouseEvents = true
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.cursorWindow)) - 1)
        // On every space (staying put while spaces slide), next to full-screen apps.
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle,
                                     .fullScreenAuxiliary]
        window.isReleasedWhenClosed = false
        let view = NSView()
        view.wantsLayer = true
        imageLayer.contentsGravity = .resize
        imageLayer.minificationFilter = .trilinear
        view.layer?.addSublayer(imageLayer)
        window.contentView = view
        return window
    }
}
