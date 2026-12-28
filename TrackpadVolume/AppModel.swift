import AppKit
import CoreGraphics
import Foundation

/// Connects the trackpad reader, gesture engine, volume/brightness smoothers and pointer lock.
/// Everything here runs on the main actor.
@MainActor
@Observable
final class AppModel {
    let settings = AppSettings()
    let volume = VolumeController()
    let brightness = BrightnessController()
    let trackpad = TrackpadReader()
    /// What's playing, and jumping within it.
    let media = MediaController()
    /// The live menu bar icon.
    let icon = MenuBarIcon()

    /// Live finger position for "Show touch data" (nil when no single finger is down).
    private(set) var liveTouch: TouchPoint?
    private(set) var liveFingerCount = 0
    private(set) var liveCommandHeld = false
    private(set) var livePointerFrozen = false
    /// Whether the pointer can be frozen (Accessibility permission granted and tap ready).
    private(set) var pointerFreezeAvailable = false
    /// Space shortcuts that are turned off in System Settings (shown in the menu).
    private(set) var disabledSpaceShortcuts: [GestureEngine.SpaceDirection] = []

    @ObservationIgnored private var engine = GestureEngine()
    @ObservationIgnored private let pointer = PointerLock()
    /// A still picture of the pointer while a Command + Shift touch hides the real one.
    @ObservationIgnored private let pointerStandIn = PointerStandIn()
    @ObservationIgnored private var volumeSmoother: VolumeSmoother?
    /// A separate instance, so a volume glide that's still landing is never cut off by a
    /// brightness gesture (or vice versa).
    @ObservationIgnored private var brightnessSmoother: VolumeSmoother?
    /// The display being changed by the current brightness gesture.
    @ObservationIgnored private var brightnessDisplay: CGDirectDisplayID?
    @ObservationIgnored private var menuOpenObserver: NSObjectProtocol?
    /// One space switch at a time; swipes during a switch are ignored.
    @ObservationIgnored private var spaceGate = SpaceSwitchGate()
    @ObservationIgnored private var spaceObservers: [NSObjectProtocol] = []
    /// Sends the Command + Shift scroll from its own thread, in time with the screen.
    @ObservationIgnored private let scroller = ScrollDriver()
    /// System Settings › Trackpad › Natural scrolling, re-read whenever it changes.
    @ObservationIgnored private var naturalScrolling = ScrollDirectionSetting.isNatural()
    @ObservationIgnored private var scrollObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var glideStopMonitor: Any?
    @ObservationIgnored private let hud = VolumeHUD()
    @ObservationIgnored private var lastDisplayUpdate = Date.distantPast
    @ObservationIgnored private var watchdog: Timer?
    @ObservationIgnored private var permissionTimer: Timer?
    /// The system permission prompt is shown at most once per launch.
    @ObservationIgnored private var hasPromptedForPermission = false

    func start() {
        // Make sure the pointer is free in case a previous run was interrupted.
        pointer.release()
        let onHeard: @Sendable (HeardValue) -> Void = { [weak self] heard in
            // Delivered on the main queue.
            MainActor.assumeIsolated {
                self?.applyHeard(heard)
            }
        }
        volumeSmoother = VolumeSmoother(onHeard: onHeard)
        brightnessSmoother = VolumeSmoother(onHeard: onHeard)
        // Switching output device mid-gesture ends the gesture cleanly.
        volume.onDeviceChanged = { [weak self] in
            self?.endGestureNow(.touchDataStopped)
        }
        trackpad.onFrame = { [weak self] frame in self?.handle(frame) }
        // Scrolling gets every touch frame straight from the trackpad's thread.
        trackpad.onFrameDirect = { [scroller] frame in scroller.noteFrame(frame) }
        scroller.holdPointer = { [pointer] in pointer.holdLockedPoint() }
        // However the lock ends (even on the tap's own thread), the stand-in picture goes too.
        pointer.onReleased = { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.pointerFreedElsewhere() }
            }
        }
        trackpad.onReset = { [weak self] in self?.endGestureNow(.touchDataStopped) }
        trackpad.start()
        // A track change mid-scrub cancels the jump.
        media.onTrackChange = { [weak self] trackID in
            guard let self else { return }
            self.apply(self.engine.mediaTrackChanged(to: trackID))
        }
        // The result of a play/pause double tap, once it's known.
        media.onPlayPauseResult = { [weak self] result in
            self?.hud.showPlayPause(result)
            self?.hud.scheduleHide()
        }
        if settings.isEnabled { media.start() }
        setUpPointerFreeze()
        observeVolumeForIcon()
        refreshBrightnessWhenMenuOpens()
        observeSpaceChanges()
        observeScrollStops()
    }

    /// Shows what the smoothers actually applied in the menu and the pill.
    private func applyHeard(_ heard: HeardValue) {
        switch heard {
        case .volume(let value, let device):
            volume.updateHeard(value, for: device)
            if device == volume.controllableDevice {
                hud.update(.volume, value: value.volume, muted: value.muted)
            }
        case .brightness(let value):
            brightness.updateHeard(value)
            hud.update(.brightness, value: value)
        }
    }

    /// The menu's window becomes key each time it opens (the pill never does), so that's
    /// when the Brightness line is refreshed.
    private func refreshBrightnessWhenMenuOpens() {
        menuOpenObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.brightness.refresh()
                self?.refreshSpaceShortcuts()
                // In case the Natural scrolling notification was missed.
                self?.naturalScrolling = ScrollDirectionSetting.isNatural()
            }
        }
        refreshSpaceShortcuts()
    }

    /// Re-reads whether "Move left/right a space" are turned on in System Settings.
    private func refreshSpaceShortcuts() {
        let off = SpaceSwitcher.disabledShortcuts()
        if off != disabledSpaceShortcuts { disabledSpaceShortcuts = off }
    }

    /// Opens System Settings at Keyboard (where Keyboard Shortcuts › Mission Control lives).
    func openKeyboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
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

    /// Stops a scroll's glide on a click, a key press or an app switch, and keeps the Natural
    /// scrolling setting current. (A new touch stops the glide on the trackpad's thread.)
    private func observeScrollStops() {
        glideStopMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [scroller] _ in
            scroller.stopGlide()
        }
        let activated = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [scroller] _ in
            scroller.stopGlide()
        }
        let direction = DistributedNotificationCenter.default().addObserver(
            forName: ScrollDirectionSetting.changedNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.naturalScrolling = ScrollDirectionSetting.isNatural()
            }
        }
        scrollObservers = [activated, direction]
    }

    /// Called on quit: end everything and give the pointer back.
    func shutdown() {
        spaceGate.reset()
        endGestureNow(.quit)
        // Leave no perl process behind.
        media.stopForQuit()
        trackpad.stop()
        pointer.release()
    }

    var isEnabled: Bool {
        get { settings.isEnabled }
        set {
            settings.isEnabled = newValue
            if newValue {
                media.start()
            } else {
                spaceGate.reset()
                endGestureNow(.appTurnedOff)
                media.stop()
            }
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

    var scrollSpeed: Double {
        get { settings.scrollSpeed }
        set { settings.scrollSpeed = newValue }
    }

    /// The pointer stretch during Command + Shift gestures (takes effect from the next touch).
    var pointerAnimation: Bool {
        get { settings.pointerAnimation }
        set { settings.pointerAnimation = newValue }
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
        ModifierKeys.shared.startIfPossible()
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

    /// The modifier keys really held (see ModifierKeys: our own scroll events can't make
    /// them look released).
    private struct Keys {
        let command: Bool
        let shift: Bool
        let controlOrOption: Bool

        static var now: Keys {
            let flags = ModifierKeys.shared.current
            return Keys(command: flags.contains(.maskCommand),
                        shift: flags.contains(.maskShift),
                        controlOrOption: flags.contains(.maskControl) || flags.contains(.maskAlternate))
        }
    }

    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    private func handle(_ frame: TouchFrame) {
        let keys = Keys.now
        let commandHeld = keys.command
        pointer.noteTouchFrame()
        updateTouchDisplay(frame, commandHeld: commandHeld)

        guard settings.isEnabled else { return }

        // A physical click during a space swipe already gave the pointer back; give up the swipe.
        if pointer.takeReleasedByClick() {
            apply(engine.cancelSpaceSwipe(), ending: .click)
        }

        engine.sensitivity = settings.sensitivity
        engine.padHeightToWidth = trackpad.heightToWidth(forDevice: frame.deviceID)
        let action = engine.process(frame, commandHeld: commandHeld, shiftHeld: keys.shift,
                                    controlOrOptionHeld: keys.controlOrOption, now: Self.now) { [volume] in
            // Called once, when a volume gesture starts. The value is kept current by a Core
            // Audio listener on a background queue, so no Core Audio call happens here.
            volume.isSupported ? volume.volume : nil
        } currentBrightness: { [brightness] in
            // Called once, when a brightness gesture starts (about 2 ms).
            let reading = brightness.readForGesture()
            self.brightnessDisplay = reading?.display
            return reading?.value
        } currentMedia: { [media] in
            // Called once, when a scrub starts. Uses the stream's last report; no process runs.
            media.gestureStart()
        }
        // If this frame ends a Command + Shift gesture, how: only a lift springs back.
        let ending: PointerStretch.Ending = frame.touches.isEmpty ? .lift
            : frame.touches.count > 1 ? .secondFinger : .keyRelease
        apply(action, ending: ending)
        // The pointer picture stretches with the finger (once the direction is decided).
        if pointerStandIn.isFollowingFinger {
            pointerStandIn.follow(engine.commandShiftPull(in: frame))
        }
        // Put the pointer back on every touch frame while frozen, in case macOS moved it
        // before the event tap could stop it.
        pointer.holdPosition()
    }

    /// `ending` says how a Command + Shift gesture ended, if this action ends one: a lift
    /// springs the pointer picture back; anything else brings the real pointer back at once.
    private func apply(_ action: GestureEngine.Action,
                       ending: PointerStretch.Ending = .touchDataStopped) {
        switch action {
        case .none:
            break
        case .began(.volume, let startVolume):
            // Freeze first, before any volume change, so the pointer never jumps.
            pointer.freeze()
            if let startVolume, let device = volume.controllableDevice {
                volumeSmoother?.begin(.volume(device), start: startVolume)
                hud.show(.volume, value: startVolume, muted: volume.isMuted)
            } else {
                hud.show(.volume, value: nil)
            }
            startWatchdog()
        case .began(.brightness, let startBrightness):
            pointer.freeze()
            if let startBrightness, let display = brightnessDisplay {
                brightnessSmoother?.begin(.brightness(display), start: startBrightness)
                hud.show(.brightness, value: startBrightness)
            } else {
                hud.show(.brightness, value: nil)
            }
            startWatchdog()
        case .setTarget(let kind, let value):
            smoother(for: kind)?.setTarget(value)
        case .ended(let kind, let finalValue):
            pointer.release()
            if let finalValue { smoother(for: kind)?.finish(at: finalValue) }
            hud.scheduleHide()
            stopWatchdog()
        case .playPauseTapBegan:
            // Block the Command-click that tap to click would send, and hold the pointer.
            pointer.beginClickGuard()
            startWatchdog()
        case .playPauseTapEnded(let toggle):
            // Keep blocking a little longer; the watchdog turns the guard off afterwards.
            // After a good first tap, keep blocking for as long as a second tap could still
            // land, so the clicks of a double tap are all caught.
            let delay = engine.isWaitingForSecondTap
                ? max(GestureConstants.clickBlockAfterLift, GestureConstants.playPauseDoubleTapWindow)
                : GestureConstants.clickBlockAfterLift
            pointer.endClickGuard(after: delay)
            startWatchdog()
            // Never touches the volume; the pill shows the result when it's known.
            if toggle { media.togglePlayPause() }
        case .spaceSwipeBegan:
            // Hold the pointer while Command + Shift stay held; a physical click gives it
            // straight back and goes through as a normal click. The real pointer twitches a
            // few points before each put-back, so it's hidden and a picture of it is shown
            // on the locked point instead, which stretches with the swipe (PointerStandIn).
            pointer.freeze(hideCursor: false, requiredFlags: [.maskCommand, .maskShift],
                           releaseOnClick: true)
            if let point = pointer.lockedPoint {
                let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                pointerStandIn.begin(at: point, stretchOff: !settings.pointerAnimation || reduceMotion)
            }
            startWatchdog()
        case .switchSpace(let direction):
            // Switches at once, unless a switch is still running: then it's ignored.
            if spaceGate.request(direction, now: Self.now) {
                switchSpace(direction)
            }
        case .spaceSwipeEnded:
            pointer.release()
            pointerStandIn.end(ending)
        case .scrollBegan(let start):
            // The pointer stays locked where the finger landed (since `.spaceSwipeBegan`),
            // and every scroll event, glide included, goes to that point, so the scroll
            // stays in the window it started in.
            let location = pointer.lockedPoint
            var scrollSettings = ScrollMotion.Settings()
            scrollSettings.pixelsPerWidth = oneToOnePixelsPerWidth(deviceID: start.deviceID, at: location)
                * settings.scrollSpeed
            scrollSettings.naturalScrolling = naturalScrolling
            scrollSettings.padHeightToWidth = trackpad.heightToWidth(forDevice: start.deviceID)
            scroller.begin(deviceID: start.deviceID, fingerID: start.fingerID, y: start.y,
                           time: start.time, location: location, settings: scrollSettings)
        case .scrollEnded(let lifted):
            pointer.release()
            pointerStandIn.end(ending)
            if lifted {
                // Usually already seen on the trackpad's thread; glides if it was quick.
                scroller.fingerLifted()
            } else {
                scroller.stop()
            }
        case .mediaScrubBegan(let display):
            pointer.freeze()
            hud.showMedia(display)
            startWatchdog()
        case .mediaScrubMoved(let position, let duration):
            // Only the pill moves while sliding.
            hud.updateMedia(position: position, duration: duration)
        case .mediaScrubEnded(let seek):
            pointer.release()
            if let seek, media.seek(seek) {
                // Jumped (in the background): the pill keeps showing the new position.
            } else if let now = media.currentPosition() {
                // Cancelled, didn't move, or the track changed: show where it really is.
                hud.updateMedia(position: now.position, duration: now.duration)
            }
            hud.scheduleHide()
            stopWatchdog()
        }
        // Belt and braces: whenever no gesture is active, the pointer is free.
        if !engine.shouldFreezePointer {
            pointer.release()
        }
        // And the pointer picture never outlives its finger.
        if !engine.isTrackingSpaceSwipe && pointerStandIn.isFollowingFinger {
            pointerStandIn.end(ending)
        }
    }

    /// The pointer lock let go on its own (its safety check, on the tap's thread): if the
    /// picture is still following a finger, bring the real pointer back at once.
    private func pointerFreedElsewhere() {
        if !pointer.isFrozen && pointerStandIn.isFollowingFinger {
            pointerStandIn.end(.keyRelease)
        }
    }

    /// Scroll pixels for one trackpad width of finger travel that move the page exactly as
    /// far on screen as the finger moved: the trackpad's real width times the real points per
    /// millimetre of the screen the scroll is on.
    private func oneToOnePixelsPerWidth(deviceID: Int, at point: CGPoint?) -> Double {
        let padWidth = trackpad.widthMillimetres(forDevice: deviceID)
            ?? GestureConstants.defaultPadWidthMillimetres
        var pointsPerMillimetre = GestureConstants.defaultScreenPointsPerMillimetre
        var display = CGMainDisplayID()
        var count: UInt32 = 0
        if let point, CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count == 0 {
            display = CGMainDisplayID()
        }
        let millimetres = CGDisplayScreenSize(display).width
        let points = CGDisplayBounds(display).width
        if millimetres > 50, points > 0 {
            pointsPerMillimetre = points / millimetres
        }
        return padWidth * pointsPerMillimetre
    }

    // MARK: - Space switching

    /// Watches for space changes (which let the next swipe through) and for sleep.
    private func observeSpaceChanges() {
        let center = NSWorkspace.shared.notificationCenter
        let changed = center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification,
                                         object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.spaceGate.activeSpaceDidChange()
            }
        }
        let sleep = center.addObserver(forName: NSWorkspace.willSleepNotification,
                                       object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.spaceGate.reset()
                // Ends any gesture (scroll and glide included) and frees the pointer.
                self?.endGestureNow(.sleep)
                self?.media.stop()
            }
        }
        let wake = center.addObserver(forName: NSWorkspace.didWakeNotification,
                                      object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // Started again after sleep (unless the app is off or the adapter failed).
                guard let self, self.settings.isEnabled else { return }
                self.media.start()
            }
        }
        spaceObservers = [changed, sleep, wake]
    }

    /// Sends the shortcut for one space switch. If it isn't sent, the next swipe works at once.
    private func switchSpace(_ direction: GestureEngine.SpaceDirection) {
        switch SpaceSwitcher.switchSpace(direction) {
        case .sent:
            break
        case .atEdge:
            spaceGate.switchCouldNotStart()
        case .shortcutOff:
            spaceGate.switchCouldNotStart()
            refreshSpaceShortcuts()
        case .failed:
            print("TrackDeck: couldn't switch space")
            spaceGate.switchCouldNotStart()
        }
    }

    private func smoother(for kind: GestureEngine.Kind) -> VolumeSmoother? {
        kind == .volume ? volumeSmoother : brightnessSmoother
    }

    /// Ends any active gesture and always gives the pointer back (the real one, at once,
    /// even during a spring back).
    private func endGestureNow(_ ending: PointerStretch.Ending) {
        apply(engine.reset(), ending: ending)
        pointerStandIn.end(ending)
        // Glide included.
        scroller.stop()
        pointer.release()
        pointer.cancelClickGuard()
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

    /// While a slide or play/pause tap is in progress, checks 20 times a second that Command is
    /// still held and that touch data is still arriving (0.3 s timeout). Ends the slide
    /// otherwise, so the pointer can never stay frozen, and turns the click guard off once
    /// its time is up, so clicks can never stay blocked.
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
        if pointer.takeReleasedByClick() {
            apply(engine.cancelSpaceSwipe(), ending: .click)
        }
        let keys = Keys.now
        let keysHeld = keys.command && keys.shift
        apply(engine.tick(now: Self.now, commandHeld: keys.command, shiftHeld: keys.shift,
                          controlOrOptionHeld: keys.controlOrOption),
              ending: keysHeld ? .touchDataStopped : .keyRelease)
        pointer.expireClickGuardIfDone()
        if !engine.isActive && !engine.isTrackingPlayPauseTap && !engine.isTrackingSpaceSwipe
            && !engine.isTrackingMediaScrub && !pointer.isGuardingClicks {
            stopWatchdog()
        }
    }
}
