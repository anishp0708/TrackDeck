import AppKit
import SwiftUI

/// The menu bar icon: a tiny horizontal slider whose knob follows the volume.
/// Left of the knob is a sound wave that grows toward the knob; right of it is a flat line.
@MainActor
@Observable
final class MenuBarIcon {
    /// Volume shown when the output device has no volume control.
    static let unsupportedDisplayVolume = 0.74
    /// At most this many redraws per second.
    private static let maxRedrawsPerSecond = 60.0
    /// Volume changes smaller than this are not redrawn (invisible at this size).
    private static let changeThreshold = 0.0005

    private(set) var image: NSImage
    private(set) var accessibilityLabel: String

    private struct Display: Equatable {
        var volume: Double
        var muted: Bool
        var supported: Bool
    }

    @ObservationIgnored private var shown: Display
    @ObservationIgnored private var pending: Display?
    @ObservationIgnored private var lastRedraw: TimeInterval = 0
    @ObservationIgnored private var redrawScheduled = false

    init() {
        let initial = Display(volume: Self.unsupportedDisplayVolume, muted: false, supported: false)
        shown = initial
        image = Self.makeImage(volume: initial.volume, muted: initial.muted)
        accessibilityLabel = Self.label(for: initial)
        image.accessibilityDescription = accessibilityLabel
    }

    /// Call whenever the volume, mute state or device support may have changed.
    /// Redraws only on a real change, and at most 60 times a second; in between,
    /// only the newest value is kept.
    func update(volume: Double?, muted: Bool, supported: Bool) {
        pending = supported
            ? Display(volume: min(max(volume ?? 0, 0), 1), muted: muted, supported: true)
            : Display(volume: Self.unsupportedDisplayVolume, muted: false, supported: false)
        guard !redrawScheduled else { return }

        let now = ProcessInfo.processInfo.systemUptime
        let wait = lastRedraw + 1 / Self.maxRedrawsPerSecond - now
        if wait <= 0 {
            redrawIfChanged()
        } else {
            redrawScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.redrawScheduled = false
                    self.redrawIfChanged()
                }
            }
        }
    }

    private func redrawIfChanged() {
        guard let next = pending else { return }
        pending = nil
        let changed = next.muted != shown.muted
            || next.supported != shown.supported
            || abs(next.volume - shown.volume) >= Self.changeThreshold
        guard changed else { return }

        shown = next
        lastRedraw = ProcessInfo.processInfo.systemUptime
        let newImage = Self.makeImage(volume: next.volume, muted: next.muted)
        accessibilityLabel = Self.label(for: next)
        newImage.accessibilityDescription = accessibilityLabel
        image = newImage
    }

    private static func label(for display: Display) -> String {
        guard display.supported else { return "Volume control not available" }
        let percent = Int((display.volume * 100).rounded())
        return display.muted ? "Volume muted, \(percent)%" : "Volume \(percent)%"
    }

    // MARK: - Drawing

    /// Draws the icon as a 22 × 18 vector template image (sharp at any scale; macOS tints it
    /// for light and dark menu bars). `volume` is 0...1.
    nonisolated static func makeImage(volume: Double, muted: Bool) -> NSImage {
        let v = CGFloat(min(max(volume, 0), 1))
        let image = NSImage(size: NSSize(width: 22, height: 18), flipped: false) { _ in
            let centerY: CGFloat = 9
            let lineWidth: CGFloat = 1.6
            let knobX = 4 + 14 * v
            NSColor.black.set()

            func strokedPath() -> NSBezierPath {
                let path = NSBezierPath()
                path.lineWidth = lineWidth
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                return path
            }

            // Wave (or a flat line when muted), from x = 1.4 to 4 points before the knob.
            let waveStart: CGFloat = 1.4
            let waveEnd = knobX - 4
            if waveEnd >= 2.4 {
                let path = strokedPath()
                if muted {
                    path.move(to: NSPoint(x: waveStart, y: centerY))
                    path.line(to: NSPoint(x: waveEnd, y: centerY))
                } else {
                    let steps = 60
                    for step in 0...steps {
                        let x = waveStart + (waveEnd - waveStart) * CGFloat(step) / CGFloat(steps)
                        // Amplitude grows toward the knob, then eases to zero just before it.
                        let amplitude = min(5.5, 2.5 + 0.35 * (x - waveStart)) * min(1, (waveEnd - x) / 2)
                        let y = centerY + amplitude * sin(2 * .pi * (x - waveStart) / 6)
                        let point = NSPoint(x: x, y: y)
                        if step == 0 { path.move(to: point) } else { path.line(to: point) }
                    }
                }
                path.stroke()
            }

            // Flat line to the right of the knob.
            let lineStart = knobX + 4.2
            let lineEnd: CGFloat = 20.6
            if lineStart < lineEnd {
                let path = strokedPath()
                path.move(to: NSPoint(x: lineStart, y: centerY))
                path.line(to: NSPoint(x: lineEnd, y: centerY))
                path.stroke()
            }

            // Knob: filled dot, or a hollow ring when muted.
            if muted {
                let radius: CGFloat = 1.8
                let ring = NSBezierPath(ovalIn: NSRect(x: knobX - radius, y: centerY - radius,
                                                       width: radius * 2, height: radius * 2))
                ring.lineWidth = lineWidth
                ring.stroke()
            } else {
                let radius: CGFloat = 2.6
                NSBezierPath(ovalIn: NSRect(x: knobX - radius, y: centerY - radius,
                                            width: radius * 2, height: radius * 2)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// The menu bar label view. Fixed 22 × 18 size, so other menu bar icons never shift.
struct MenuBarIconLabel: View {
    let icon: MenuBarIcon

    var body: some View {
        Image(nsImage: icon.image)
            .renderingMode(.template)
            .accessibilityLabel(icon.accessibilityLabel)
    }
}
