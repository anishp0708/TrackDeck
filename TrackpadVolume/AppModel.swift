import AppKit
import CoreGraphics
import Foundation

/// Connects the trackpad reader, gesture engine, volume smoother and pointer lock.
/// Everything here runs on the main actor.
@MainActor
@Observable
final class AppModel {
    let settings = AppSettings()
    let volume = VolumeController()
    let trackpad = TrackpadReader()
    /// The live menu bar icon.
    let icon = MenuBarIcon()

    /// Live finger position for "Show touch data" (nil when no single finger is down).
    private(set) var liveTouch: TouchPoint?
    private(set) var liveFingerCount = 0
    private(set) var liveCommandHeld = false
    private(set) var livePointerFrozen = false
    /// Whether the pointer can be frozen (Accessibility permission granted and tap ready).
    private(set) var pointerFreezeAvailable = false

    @ObservationIgnored private var engine = GestureEngine()
    @ObservationIgnored private let pointer = PointerLock()
    @ObservationIgnored private var smoother: VolumeSmoother?
    @ObservationIgnored private let hud = VolumeHUD()
    @ObservationIgnored private var lastDisplayUpdate = Date.distantPast
    @ObservationIgnored private var watchdog: Timer?
    @ObservationIgnored private var permissionTimer: Timer?
    /// The system permission prompt is shown at most once per launch.
    @ObservationIgnored private var hasPromptedForPermission = false

    func start() {
        // Make sure the pointer is free in case a previous run was interrupted.
        pointer.release()
        smoother = VolumeSmoother { [weak self] heard, device in
            // Delivered on the main queue.
            MainActor.assumeIsolated {
                guard let self else { return }
                self.volume.updateHeard(heard, for: device)
                if device == self.volume.controllableDevice {
                    self.hud.update(volume: heard.volume, muted: heard.muted)
                }
            }
        }
        // Switching output device mid-gesture ends the gesture cleanly.
        volume.onDeviceChanged = { [weak self] in self?.endGestureNow() }
        trackpad.onFrame = { [weak self] frame in self?.handle(frame) }
        trackpad.onReset = { [weak self] in self?.endGestureNow() }
        trackpad.start()
        setUpPointerFreeze()
        observeVolumeForIcon()
    }

    /// Keeps the menu bar icon in step with the volume, mute state and device support.
    /// These values are updated by Core Audio change notifications (volume keys, Control
    /// Center, device switches) and by the gesture, so no timer is needed.
    private func observeVolumeForIcon() {
        let state = withObservationTracking {
            (volume.volume, volume.isMuted, volume.isSupported)
        } onChange: {
            // Fires once per change; re-register and redraw on the main actor.
            // (The model lives for the whole app, so capturing it here is safe.)
            Task { @MainActor in self.observeVolumeForIcon() }
        }
        icon.update(volume: state.0, muted: state.1, supported: state.2)
    }

    /// Called on quit: end everything and give the pointer back.
    func shutdown() {
        endGestureNow()
        trackpad.stop()
        pointer.release()
    }

    var isEnabled: Bool {
        get { settings.isEnabled }
        set {
            settings.isEnabled = newValue
            if !newValue { endGestureNow() }
        }
    }

    var showTouchData: Bool {
        get { settings.showTouchData }
        set { settings.showTouchData = newValue }
    }

    var sensitivity: Double {
        get { settings.sensitivity }
        set { settings.sensitivity = newValue }
    }

    // MARK: - Accessibility permission

    /// Asks for Accessibility permission once if needed, then checks every 2 seconds until
    /// it's granted (macOS sends no notification when it changes).
    private func setUpPointerFreeze() {
        guard GestureConstants.freezePointerDuringGesture else { return }
        promptForPermissionIfNeeded()
        refreshPointerPermission()
        guard !pointerFreezeAvailable else { return }
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshPointerPermission()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    private func refreshPointerPermission() {
        pointerFreezeAvailable = pointer.installTapIfPossible()
        if pointerFreezeAvailable {
            permissionTimer?.invalidate()
            permissionTimer = nil
        }
    }

    /// Shows the system Accessibility prompt, but only if the permission is missing and the
    /// prompt hasn't already been shown during this launch.
    private func promptForPermissionIfNeeded() {
        guard !hasPromptedForPermission, !PointerLock.hasPermission else { return }
        hasPromptedForPermission = true
        PointerLock.requestPermission()
    }

    /// Opens System Settings at Privacy & Security › Accessibility.
    func openAccessibilitySettings() {
        promptForPermissionIfNeeded()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Frame handling

    private static func isCommandHeld() -> Bool {
        // Reads the live modifier state; does not need Input Monitoring permission.
        CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand)
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    private func handle(_ frame: TouchFrame) {
        let commandHeld = Self.isCommandHeld()
        pointer.noteTouchFrame()
        updateTouchDisplay(frame, commandHeld: commandHeld)

        guard settings.isEnabled else { return }

        engine.sensitivity = settings.sensitivity
        let action = engine.process(frame, commandHeld: commandHeld, now: Self.now) { [volume] in
            // Called once, when a gesture starts. The value is kept current by a Core Audio
            // listener on a background queue, so no Core Audio call happens here.
            volume.isSupported ? volume.volume : nil
        }
        apply(action)
        // Put the pointer back on every touch frame while frozen, in case macOS moved it
        // before the event tap could stop it.
        pointer.holdPosition()
    }

    private func apply(_ action: GestureEngine.Action) {
        switch action {
        case .none:
            break
        case .began(let startVolume):
            // Freeze first, before any volume change, so the pointer never jumps.
            pointer.freeze()
            if let startVolume, let device = volume.controllableDevice {
                smoother?.begin(device: device, startVolume: startVolume)
                hud.show(volume: startVolume, muted: volume.isMuted)
            } else {
                hud.show(volume: nil, muted: false)
            }
            startWatchdog()
        case .setTarget(let value):
            smoother?.setTarget(value)
        case .ended(let finalVolume):
            pointer.release()
            if let finalVolume { smoother?.finish(at: finalVolume) }
            hud.scheduleHide()
            stopWatchdog()
        }
        // Belt and braces: whenever no gesture is active, the pointer is free.
        if !engine.shouldFreezePointer {
            pointer.release()
        }
    }

    /// Ends any active gesture and always gives the pointer back.
    private func endGestureNow() {
        apply(engine.reset())
        pointer.release()
        stopWatchdog()
    }

    private func updateTouchDisplay(_ frame: TouchFrame, commandHeld: Bool) {
        guard settings.showTouchData else { return }
        // Limit UI updates to about 20 per second.
        let now = Date()
        guard now.timeIntervalSince(lastDisplayUpdate) >= 0.05 || frame.touches.isEmpty else { return }
        lastDisplayUpdate = now
        liveFingerCount = frame.touches.count
        liveTouch = frame.touches.first
        liveCommandHeld = commandHeld
        livePointerFrozen = pointer.isFrozen
    }

    // MARK: - Safety watchdog

    /// While a gesture is active, checks 20 times a second that Command is still held and
    /// that touch data is still arriving (0.3 s timeout). Ends the gesture otherwise, so the
    /// pointer can never stay frozen.
    private func startWatchdog() {
        stopWatchdog()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.checkWatchdog()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchdog = timer
    }

    private func stopWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
    }

    private func checkWatchdog() {
        apply(engine.tick(now: Self.now, commandHeld: Self.isCommandHeld()))
        if !engine.isActive {
            stopWatchdog()
        }
    }
}
