import AppKit
import SwiftUI

/// What the widget displays.
@MainActor
@Observable
final class VolumeHUDState {
    /// What the pill shows.
    enum Mode: Equatable {
        /// Volume or brightness (see `kind`).
        case level
        /// The media position while scrubbing.
        case media
        /// The result of a play/pause double tap.
        case playPause(PlayPauseResult)
    }

    var mode: Mode = .level
    /// Whether the level pill shows volume or brightness.
    var kind: GestureEngine.Kind = .volume
    /// The value shown, 0...1.
    var value: Double = 0
    /// Volume only.
    var muted = false
    var supported = true
    /// Media only: the position and length in seconds, or the message shown instead.
    var mediaPosition: Double = 0
    var mediaDuration: Double = 0
    var mediaMessage: String?
}

/// A slim pill at the top of the screen showing the volume or brightness while it's being
/// changed. One pill serves both: switching kinds swaps the content in place.
///
/// It lives in a borderless, non-activating panel that ignores the mouse, never takes focus,
/// floats above other windows (including full-screen apps) and appears on every desktop.
@MainActor
final class VolumeHUD {
    static let size = CGSize(width: 220, height: 36)
    /// The media pill is wider, to fit times like "1:02:10 / 2:05:00".
    static let mediaSize = CGSize(width: 320, height: 36)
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

        state.mode = .level
        state.kind = kind
        state.supported = value != nil
        state.value = value ?? 0
        state.muted = muted
        present()
    }

    /// Shows the media pill: the position, or why there's nothing to scrub.
    func showMedia(_ display: GestureEngine.MediaDisplay) {
        showGeneration += 1
        hideWorkItem?.cancel()
        hideWorkItem = nil

        state.mode = .media
        switch display {
        case .position(let position, let duration):
            state.mediaMessage = nil
            state.mediaPosition = position
            state.mediaDuration = duration
        case .nothingPlaying:
            state.mediaMessage = "Nothing playing"
        case .cantSkip:
            state.mediaMessage = "Can't skip this"
        case .unavailable:
            state.mediaMessage = "Media control unavailable"
        }
        present()
    }

    /// Shows the result of a play/pause double tap. Replaces whatever the pill was showing
    /// (volume, brightness or the timeline) in the same update, so it switches over cleanly.
    func showPlayPause(_ result: PlayPauseResult) {
        showGeneration += 1
        hideWorkItem?.cancel()
        hideWorkItem = nil
        state.mode = .playPause(result)
        present()
    }

    /// Moves the media pill's position (only while it's showing a position).
    func updateMedia(position: Double, duration: Double) {
        guard isVisible, state.mode == .media, state.mediaMessage == nil else { return }
        state.mediaPosition = position
        state.mediaDuration = duration
    }

    /// Puts the panel up (or keeps it up) at the right size, fading in.
    private func present() {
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
        guard isVisible, state.mode == .level, state.supported, state.kind == kind else { return }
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
        let size = state.mode == .media ? Self.mediaSize : Self.size
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
                ?? NSScreen.main else { return }
        let frame = screen.frame
        let menuBarHeight = frame.maxY - screen.visibleFrame.maxY
        let topInset = max(menuBarHeight, screen.safeAreaInsets.top)
        let origin = CGPoint(
            x: (frame.midX - size.width / 2).rounded(),
            y: (frame.maxY - topInset - Self.topMargin - size.height).rounded())
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
    }
}

/// The pill's content: speaker or sun icon, thin level bar, and the percent; or for media,
/// a play icon, the position bar and the time.
private struct VolumeHUDView: View {
    let state: VolumeHUDState

    var body: some View {
        switch state.mode {
        case .level:
            levelBody
        case .media:
            mediaBody
        case .playPause(let result):
            playPauseBody(result)
        }
    }

    /// A play or pause icon with what actually happened.
    private func playPauseBody(_ result: PlayPauseResult) -> some View {
        let (icon, text): (String, String) = switch result {
        case .playing: ("play.fill", "Playing")
        case .paused: ("pause.fill", "Paused")
        case .unknown: ("playpause.fill", "Play/Pause")
        case .nothingPlaying: ("playpause", "Nothing playing")
        }
        return HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 22)
            Text(text)
                .font(.system(size: 13, weight: .medium))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .frame(width: VolumeHUD.size.width, height: VolumeHUD.size.height)
        .glassEffect(.regular, in: .capsule)
    }

    private var mediaBody: some View {
        HStack(spacing: 10) {
            Image(systemName: "play.fill")
                .font(.system(size: 14, weight: .medium))
                .frame(width: 22)

            if let message = state.mediaMessage {
                Text(message)
                    .font(.system(size: 13, weight: .medium))
                Spacer(minLength: 0)
            } else {
                LevelBar(value: state.mediaDuration > 0 ? state.mediaPosition / state.mediaDuration : 0)
                    .frame(height: 4)
                Text(MediaTimeText.text(position: state.mediaPosition, duration: state.mediaDuration))
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .frame(width: VolumeHUD.mediaSize.width, height: VolumeHUD.mediaSize.height)
        .glassEffect(.regular, in: .capsule)
    }

    private var levelBody: some View {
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
