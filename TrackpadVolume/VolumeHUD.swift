import AppKit
import SwiftUI

/// What the widget displays.
@MainActor
@Observable
final class VolumeHUDState {
    /// Whether the pill shows volume or brightness.
    var kind: GestureEngine.Kind = .volume
    /// The value shown, 0...1.
    var value: Double = 0
    /// Volume only.
    var muted = false
    var supported = true
}

/// A slim pill at the top of the screen showing the volume or brightness while it's being
/// changed. One pill serves both: switching kinds swaps the content in place.
///
/// It lives in a borderless, non-activating panel that ignores the mouse, never takes focus,
/// floats above other windows (including full-screen apps) and appears on every desktop.
@MainActor
final class VolumeHUD {
    static let size = CGSize(width: 220, height: 36)
    /// Gap between the menu bar (or notch) and the pill.
    private static let topMargin: CGFloat = 8
    private static let fadeInDuration: TimeInterval = 0.15
    private static let fadeOutDuration: TimeInterval = 0.25
    /// How long the pill stays after the gesture ends.
    private static let hideDelay: TimeInterval = 0.8

    private let state = VolumeHUDState()
    private var panel: NSPanel?
    private var isVisible = false
    /// Increases on every show, so a stale fade-out never hides a newer appearance.
    private var showGeneration = 0
    private var hideWorkItem: DispatchWorkItem?

    /// Shows the pill (or keeps it if already visible). `value` is nil when there's nothing
    /// to control. If the pill is already up for the other kind, its content is replaced in
    /// the same update, so it switches over without a flicker or an old number.
    func show(_ kind: GestureEngine.Kind, value: Double?, muted: Bool = false) {
        showGeneration += 1
        hideWorkItem?.cancel()
        hideWorkItem = nil

        state.kind = kind
        state.supported = value != nil
        state.value = value ?? 0
        state.muted = muted

        let panel = panel ?? makePanel()
        self.panel = panel
        position(panel)

        if !isVisible {
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            isVisible = true
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeInDuration
            panel.animator().alphaValue = 1
        }
    }

    /// Updates the displayed value live (only while visible, and only for the kind being
    /// shown, so a late volume update can't appear on the brightness pill or vice versa).
    func update(_ kind: GestureEngine.Kind, value: Double, muted: Bool = false) {
        guard isVisible, state.supported, state.kind == kind else { return }
        state.value = value
        state.muted = muted
    }

    /// Fades the pill out after a short delay, unless shown again before then.
    func scheduleHide() {
        guard isVisible else { return }
        hideWorkItem?.cancel()
        let generation = showGeneration
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.fadeOut(generation: generation)
            }
        }
        hideWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hideDelay, execute: item)
    }

    private func fadeOut(generation: Int) {
        guard let panel, generation == showGeneration else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Self.fadeOutDuration
            panel.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // Shown again during the fade? Then leave it up.
                guard let self, generation == self.showGeneration else { return }
                panel.orderOut(nil)
                self.isVisible = false
            }
        }
    }

    // MARK: - Panel

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.ignoresMouseEvents = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.contentView = NSHostingView(rootView: VolumeHUDView(state: state))
        return panel
    }

    /// Centers the pill just below the menu bar and notch on the screen with the pointer.
    private func position(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
                ?? NSScreen.main else { return }
        let frame = screen.frame
        let menuBarHeight = frame.maxY - screen.visibleFrame.maxY
        let topInset = max(menuBarHeight, screen.safeAreaInsets.top)
        let origin = CGPoint(
            x: (frame.midX - Self.size.width / 2).rounded(),
            y: (frame.maxY - topInset - Self.topMargin - Self.size.height).rounded())
        panel.setFrame(NSRect(origin: origin, size: Self.size), display: false)
    }
}

/// The pill's content: speaker or sun icon, thin level bar, and the percent.
private struct VolumeHUDView: View {
    let state: VolumeHUDState

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: iconName)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 22)

            if state.supported {
                LevelBar(value: state.value)
                    .frame(height: 4)
                Text(percentText)
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .frame(width: 40, alignment: .trailing)
            } else {
                Text(state.kind == .volume ? "No volume control" : "No brightness control")
                    .font(.system(size: 13, weight: .medium))
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 14)
        .frame(width: VolumeHUD.size.width, height: VolumeHUD.size.height)
        .glassEffect(.regular, in: .capsule)
    }

    /// The bar and the number both come from `state.value`, the value the device actually
    /// holds right now (what you hear or see). The number is that value rounded to a whole percent.
    private var percent: Int { Int((min(max(state.value, 0), 1) * 100).rounded()) }

    private var percentText: String { "\(percent)%" }

    private var iconName: String {
        if state.kind == .brightness {
            guard state.supported else { return "sun.min" }
            return percent < 50 ? "sun.min.fill" : "sun.max.fill"
        }
        guard state.supported else { return "speaker.slash" }
        if state.muted || percent == 0 { return "speaker.slash.fill" }
        switch percent {
        case ..<34: return "speaker.wave.1.fill"
        case ..<67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }
}

/// A thin capsule bar filled to `value` (0...1).
private struct LevelBar: View {
    let value: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.18))
                Capsule()
                    .fill(.primary)
                    .frame(width: proxy.size.width * min(max(value, 0), 1))
            }
        }
    }
}
