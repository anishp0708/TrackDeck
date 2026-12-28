import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import Synchronization

/// Keeps the mouse pointer completely still while a gesture is active.
///
/// Why not CGAssociateMouseAndMouseCursorPosition: it only applies while the calling app is
/// in the foreground, and a menu bar app never is, so macOS ignores it.
///
/// How it works instead:
/// 1. An active CGEventTap (needs Accessibility permission) swallows mouse-moved events while
///    frozen, so the pointer doesn't move and apps don't see hover movement.
/// 2. macOS has already moved the pointer before the tap sees the event, so the tap puts it
///    straight back with CGWarpMouseCursorPosition on every movement, and on every touch
///    frame (and screen refresh while scrolling), without asking first (see `warp(to:)`).
///    The post-warp suppression delay is 0, so the pointer doesn't lag afterwards. Because
///    it still twitches a few points before each put-back, Command + Shift touches hide it
///    and show a still picture instead (PointerStandIn).
/// 3. While a finger is in the play/pause corner (the "click guard"), the tap also swallows the left
///    mouse down that tap to click would send, plus its matching up, and holds the pointer
///    still without hiding it.
/// The tap is disabled whenever none of this is needed, so the pointer, clicks and scrolling
/// are untouched at all other times. It runs on its own thread so a busy main thread can never
/// stall the mouse.
///
/// Thread safety: `state` and `tap` are protected by mutexes; the tap callback runs on the
/// tap thread, everything else on the main thread.
nonisolated final class PointerLock: @unchecked Sendable {
    private struct State {
        var frozen = false
        var point = CGPoint.zero
        /// Keys that must stay held while frozen (the tap thread releases otherwise).
        var requiredFlags: CGEventFlags = .maskCommand
        /// For space swipes: a physical click gives the pointer back at once (and the click
        /// goes through). Set to true by the tap thread when that happens.
        var releaseOnClick = false
        var releasedByClick = false
        /// Uptime of the last touch frame, for the tap thread's own safety timeout.
        var lastTouchFrame: TimeInterval = 0
        /// True while we have hidden the pointer (each hide must be matched by one show).
        var cursorHidden = false
        /// Set while clicks are blocked for a play/pause-corner tap.
        var clickGuard: ClickGuard?
        /// Uptime when a left mouse down was swallowed, until its up arrives. Its up is
        /// always swallowed too, so apps never see half a click.
        var swallowedDownAt: TimeInterval?

        /// Whether the event tap needs to be enabled.
        var needsTap: Bool { frozen || clickGuard != nil || swallowedDownAt != nil }
    }

    /// Clicks are blocked from when a finger lands in the play/pause corner until shortly after
    /// it lifts.
    private struct ClickGuard {
        /// Where the pointer is held while the guard is on.
        var point: CGPoint
        var startedAt: TimeInterval
        /// nil while the finger is still down; then lift time + clickBlockAfterLift.
        var endsAt: TimeInterval?

        /// True once the guard should no longer block anything.
        func isExpired(now: TimeInterval, lastTouchFrame: TimeInterval) -> Bool {
            if now - startedAt > GestureConstants.clickBlockMaxDuration { return true }
            if let endsAt { return now >= endsAt }
            // Finger still down: touch data stopping means the lift was missed.
            return now - lastTouchFrame > GestureConstants.frameTimeout + GestureConstants.clickBlockAfterLift
        }
    }

    private let state = Mutex(State())
    private let tap = Mutex<CFMachPort?>(nil)

    init() {
        // Warping the pointer normally blocks local mouse input for a short moment afterwards.
        // Set that delay to 0 and allow input during it, so the pointer never lags after a gesture.
        if let source = CGEventSource(stateID: .combinedSessionState) {
            source.localEventsSuppressionInterval = 0
            source.setLocalEventsFilterDuringSuppressionState(
                [.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents],
                state: .eventSuppressionStateSuppressionInterval)
            source.setLocalEventsFilterDuringSuppressionState(
                [.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents],
                state: .eventSuppressionStateRemoteMouseDrag)
        }
    }

    // MARK: - Accessibility permission

    /// True if the app has Accessibility permission (needed for the event tap).
    static var hasPermission: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt asking for Accessibility permission (only if not yet granted).
    static func requestPermission() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// True once the event tap exists (permission granted and tap created).
    var isAvailable: Bool { tap.withLock { $0 != nil } }

    /// Creates the event tap if permission is granted and it doesn't exist yet.
    /// The tap starts disabled; it is only enabled while a gesture is active.
    @discardableResult
    func installTapIfPossible() -> Bool {
        guard GestureConstants.freezePointerDuringGesture else { return false }
        if isAvailable { return true }
        guard Self.hasPermission else { return false }

        let mask = CGEventMask(1 << CGEventType.mouseMoved.rawValue)
            | CGEventMask(1 << CGEventType.leftMouseDragged.rawValue)
            | CGEventMask(1 << CGEventType.rightMouseDragged.rawValue)
            | CGEventMask(1 << CGEventType.otherMouseDragged.rawValue)
            | CGEventMask(1 << CGEventType.leftMouseDown.rawValue)
            | CGEventMask(1 << CGEventType.leftMouseUp.rawValue)
        guard let port = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: pointerTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        else {
            print("TrackDeck: couldn't create the pointer event tap")
            return false
        }
        CGEvent.tapEnable(tap: port, enable: false)
        tap.withLock { $0 = port }

        // Run the tap on its own thread. Lives for the life of the app.
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else { return false }
        // The source is handed to the new thread once and never touched here again.
        let handoff = RunLoopSourceHandoff(source: source)
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), handoff.source, .commonModes)
            CFRunLoopRun()
        }
        thread.name = "TrackpadVolume.pointerTap"
        thread.qualityOfService = .userInteractive
        thread.start()
        return true
    }

    // MARK: - Freeze / release (main thread)

    /// Freezes the pointer where it is now and hides it, so no flicker is visible. The event
    /// tap (if permitted) swallows movement; `holdPosition()` puts the pointer back on every
    /// touch frame, which needs no permission.
    ///
    /// For space swipes: `hideCursor` is false, Command + Shift must stay held, and a
    /// physical click releases the pointer straight away (see `takeReleasedByClick()`).
    func freeze(hideCursor: Bool = true, requiredFlags: CGEventFlags = .maskCommand,
                releaseOnClick: Bool = false) {
        guard GestureConstants.freezePointerDuringGesture else { return }
        // Whole points: macOS rounds a warped pointer down to whole points, so a fractional
        // spot could never be held exactly.
        let location = CGEvent(source: nil)?.location ?? .zero
        let point = CGPoint(x: location.x.rounded(.down), y: location.y.rounded(.down))
        state.withLock {
            $0.frozen = true
            $0.point = point
            $0.requiredFlags = requiredFlags
            $0.releaseOnClick = releaseOnClick
            $0.releasedByClick = false
            $0.lastTouchFrame = ProcessInfo.processInfo.systemUptime
            // Hide/show calls are counted by macOS, so only hide once per freeze.
            if hideCursor && !$0.cursorHidden && BackgroundCursor.isAllowed {
                $0.cursorHidden = CGDisplayHideCursor(CGMainDisplayID()) == .success
            }
        }
        if let port = tap.withLock({ $0 }) {
            CGEvent.tapEnable(tap: port, enable: true)
        }
        // Line macOS's own position up with the on-screen one from the start.
        Self.warp(to: point)
    }

    /// True while the pointer is being held still.
    var isFrozen: Bool { state.withLock { $0.frozen } }

    /// True while we have hidden the pointer.
    var isCursorHidden: Bool { state.withLock { $0.cursorHidden } }

    /// Called (on any thread) whenever a freeze ends, so a stand-in picture can go too.
    var onReleased: (@Sendable () -> Void)?

    /// Where the pointer is being held (global display coordinates), or nil when it's free.
    var lockedPoint: CGPoint? { state.withLock { $0.frozen ? $0.point : nil } }

    /// True once if a physical click released a space-swipe freeze since the last call.
    func takeReleasedByClick() -> Bool {
        state.withLock {
            defer { $0.releasedByClick = false }
            return $0.releasedByClick
        }
    }

    /// While frozen, puts the pointer back on the locked point. Called on every touch frame.
    func holdPosition() {
        let current = state.withLock { $0 }
        if current.frozen {
            Self.warp(to: current.point)
        } else if let guardState = current.clickGuard {
            Self.warpBackIfMoved(to: guardState.point)
        }
    }

    /// While frozen, puts the pointer back on the locked point. Safe from any thread; the
    /// scroll calls it on every screen refresh while the finger is down.
    func holdLockedPoint() {
        let current = state.withLock { $0 }
        guard current.frozen else { return }
        Self.warp(to: current.point)
    }

    /// Puts the pointer on `point`, always, without first asking where it is.
    ///
    /// Why: while the tap swallows movement, macOS's own pointer position (where the real
    /// pointer is drawn, and where the next movement starts from) still follows the finger.
    /// But reading the location returns the spot the last *event* was at, which stays on the
    /// locked point (swallowed movement never gets there, and our scroll events are aimed at
    /// it). So a "has it moved?" check never fired, and the pointer wandered off. And a warp
    /// to the spot macOS already reports is skipped, so it first goes one point aside: then
    /// the warp back is a real change and puts macOS's own position back on the point too.
    nonisolated static func warp(to point: CGPoint) {
        CGWarpMouseCursorPosition(CGPoint(x: point.x + 1, y: point.y))
        CGWarpMouseCursorPosition(point)
        // Re-associating right after a warp cancels macOS's short post-warp input pause,
        // so the pointer never lags once the gesture ends. (Always "connected": safe.)
        CGAssociateMouseAndMouseCursorPosition(1)
    }

    /// Warps the pointer to `point` if it is more than half a point away from it.
    private static func warpBackIfMoved(to point: CGPoint) {
        guard let location = CGEvent(source: nil)?.location else { return }
        if abs(location.x - point.x) > 0.5 || abs(location.y - point.y) > 0.5 {
            CGWarpMouseCursorPosition(point)
            // Re-associating right after a warp cancels macOS's short post-warp input pause,
            // so the pointer never lags once the gesture ends. (Always "connected": safe.)
            CGAssociateMouseAndMouseCursorPosition(1)
        }
    }

    /// Releases the pointer and shows it again at exactly the spot where it was frozen.
    /// Always safe to call; called on every way a gesture can end.
    func release() {
        state.withLock {
            let wasFrozen = $0.frozen
            $0.frozen = false
            $0.releaseOnClick = false
            if wasFrozen {
                // Make sure it's exactly where it was locked, on screen and in macOS's own
                // position, so the next movement starts from there.
                Self.warp(to: $0.point)
            }
            if $0.cursorHidden {
                CGDisplayShowCursor(CGMainDisplayID())
                $0.cursorHidden = false
            }
        }
        updateTapEnabled()
        onReleased?()
    }

    /// Enables the tap exactly while something needs it.
    private func updateTapEnabled() {
        let needed = state.withLock { $0.needsTap }
        if let port = tap.withLock({ $0 }) {
            CGEvent.tapEnable(tap: port, enable: needed)
        }
    }

    // MARK: - Click guard for the play/pause corner (main thread)

    /// A finger landed in the play/pause corner with Command held: block clicks and keep the
    /// pointer still (visible) until `endClickGuard()` plus a short delay.
    func beginClickGuard() {
        let point = CGEvent(source: nil)?.location ?? .zero
        let now = ProcessInfo.processInfo.systemUptime
        state.withLock {
            $0.clickGuard = ClickGuard(point: point, startedAt: now, endsAt: nil)
            $0.lastTouchFrame = now
        }
        updateTapEnabled()
    }

    /// The finger lifted: keep blocking for `delay` (normally clickBlockAfterLift), then stop.
    /// A tap that lands again before then starts blocking afresh with `beginClickGuard()`.
    /// The caller must call `expireClickGuardIfDone()` after that delay.
    func endClickGuard(after delay: TimeInterval = GestureConstants.clickBlockAfterLift) {
        let now = ProcessInfo.processInfo.systemUptime
        state.withLock {
            guard $0.clickGuard != nil else { return }
            $0.clickGuard?.endsAt = now + delay
        }
    }

    /// Turns the guard off once its time is up (or a safety limit is hit).
    func expireClickGuardIfDone() {
        let now = ProcessInfo.processInfo.systemUptime
        state.withLock { Self.expireLocked(&$0, now: now) }
        updateTapEnabled()
    }

    /// Stops blocking clicks immediately (sleep, quit, app turned off).
    func cancelClickGuard() {
        state.withLock { $0.clickGuard = nil }
        updateTapEnabled()
    }

    /// True while clicks are being blocked or a swallowed click's up is still awaited.
    var isGuardingClicks: Bool {
        state.withLock { $0.clickGuard != nil || $0.swallowedDownAt != nil }
    }

    /// Clears an expired guard, and gives up waiting for a lost mouse up.
    private static func expireLocked(_ state: inout State, now: TimeInterval) {
        if let guardState = state.clickGuard,
           guardState.isExpired(now: now, lastTouchFrame: state.lastTouchFrame) {
            state.clickGuard = nil
        }
        if let downAt = state.swallowedDownAt, now - downAt > GestureConstants.clickBlockMaxDuration {
            state.swallowedDownAt = nil
        }
    }

    /// Called for every touch frame, so the tap thread can tell if touch data stops.
    func noteTouchFrame() {
        state.withLock { $0.lastTouchFrame = ProcessInfo.processInfo.systemUptime }
    }

    // MARK: - Tap thread

    fileprivate func handleTapEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS turned the tap off; turn it back on if we're still frozen.
            if state.withLock({ $0.needsTap }), let port = tap.withLock({ $0 }) {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            return Unmanaged.passUnretained(event)

        case .leftMouseDown, .leftMouseUp:
            return handleClick(type: type, event: event)

        case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
            let current = state.withLock { $0 }
            guard current.frozen else {
                return type == .mouseMoved ? holdForClickGuard(event: event) : Unmanaged.passUnretained(event)
            }

            // Independent safety net, in case the main thread is busy: release if touch data
            // stopped or a required key (Command, plus Shift for space swipes and scrolls) is
            // no longer held. Reads the keyboard's own key state (ModifierKeys), never the
            // event's flags or `flagsState`, which our own scroll events reset.
            let stale = ProcessInfo.processInfo.systemUptime - current.lastTouchFrame
                > GestureConstants.frameTimeout
            let keysHeld = ModifierKeys.shared.current.contains(current.requiredFlags)
            if stale || !keysHeld {
                release()
                return Unmanaged.passUnretained(event)
            }

            // Put it straight back, every time (see `warp(to:)`), and swallow the movement.
            Self.warp(to: current.point)
            return nil

        default:
            return Unmanaged.passUnretained(event)
        }
    }

    /// Swallows a left mouse down while the click guard is on, and always its matching up.
    /// Never swallows an up whose down was let through.
    private func handleClick(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        let now = ProcessInfo.processInfo.systemUptime
        // A physical click during a space swipe: give the pointer back now and let the
        // click through untouched (Command + Shift clicks must keep working).
        let clickedDuringSwipe = type == .leftMouseDown && state.withLock { state -> Bool in
            guard state.frozen && state.releaseOnClick else { return false }
            state.releasedByClick = true
            return true
        }
        if clickedDuringSwipe {
            release()
        }
        let swallow = state.withLock { state -> Bool in
            Self.expireLocked(&state, now: now)
            if type == .leftMouseDown {
                if state.clickGuard != nil {
                    state.swallowedDownAt = now
                    return true
                }
                // A down we let through means any earlier swallowed down's up was lost;
                // stop waiting so this click's up isn't swallowed by mistake.
                state.swallowedDownAt = nil
                return false
            }
            // Mouse up: swallow only if its down was swallowed.
            if state.swallowedDownAt != nil {
                state.swallowedDownAt = nil
                return true
            }
            return false
        }
        return swallow ? nil : Unmanaged.passUnretained(event)
    }

    /// While the click guard is on (and no slide is active), swallows movement and keeps the
    /// pointer where it was.
    private func holdForClickGuard(event: CGEvent) -> Unmanaged<CGEvent>? {
        let now = ProcessInfo.processInfo.systemUptime
        let point = state.withLock { state -> CGPoint? in
            Self.expireLocked(&state, now: now)
            return state.clickGuard?.point
        }
        guard let point else { return Unmanaged.passUnretained(event) }
        Self.warpBackIfMoved(to: point)
        return nil
    }
}

/// The modifier keys the user is really holding, safe to read from any thread.
///
/// Why not just `CGEventSource.flagsState`: every scroll event TrackDeck posts (with its
/// flags cleared, so the scroll doesn't turn sideways or into a zoom) also resets the
/// system's modifier state, in `.combinedSessionState` and `.hidSystemState` alike. Read that
/// way, Command and Shift looked released a moment into every Command + Shift scroll, which
/// let the pointer go and ended the scroll.
///
/// Instead, a listen-only event tap follows the keyboard's own "modifier changed" events.
/// Our scroll events are never of that kind, so they can't change what this reports. Until
/// the tap is running (no Accessibility permission yet), it falls back to `flagsState`.
nonisolated final class ModifierKeys: @unchecked Sendable {
    static let shared = ModifierKeys()

    /// The latest modifier flags from the keyboard, or nil while the tap isn't running.
    private let tracked = Mutex<CGEventFlags?>(nil)
    private let tap = Mutex<CFMachPort?>(nil)

    private init() {}

    /// The modifier flags held right now.
    ///
    /// While Secure Input is on (a password field has focus), macOS hides keyboard events
    /// from event taps, so the system's own state is used instead, but only if TrackDeck
    /// hasn't posted a scroll event since the last real key change (a posted scroll event
    /// wipes that state). So the system state can never end or unlock a running scroll.
    var current: CGEventFlags {
        let secure = IsSecureEventInputEnabled()
        return tracked.withLock { tracked -> CGEventFlags in
            let systemTrusted = !postedSinceKeyChange.withLock { $0 }
            if let flags = tracked, !(secure && systemTrusted) { return flags }
            let system = CGEventSource.flagsState(.combinedSessionState)
            if tracked != nil { tracked = system }
            return system
        }
    }

    /// True once TrackDeck has posted a scroll event since the last real key change.
    private let postedSinceKeyChange = Mutex(false)

    /// Called for every scroll event TrackDeck posts.
    func notePostedEvent() {
        postedSinceKeyChange.withLock { $0 = true }
    }

    /// Starts following the keyboard, if permitted. Safe to call more than once.
    @discardableResult
    func startIfPossible() -> Bool {
        if tap.withLock({ $0 != nil }) { return true }
        guard PointerLock.hasPermission else { return false }
        let mask = CGEventMask(1 << CGEventType.flagsChanged.rawValue)
        guard let port = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .tailAppendEventTap,
            options: .listenOnly,
            eventsOfInterest: mask,
            callback: modifierTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        else {
            print("TrackDeck: couldn't create the modifier key tap")
            return false
        }
        guard let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, port, 0) else { return false }
        tap.withLock { $0 = port }
        // Start from the current state; no keys have been posted over it at this point.
        tracked.withLock { $0 = CGEventSource.flagsState(.combinedSessionState) }
        let handoff = RunLoopSourceHandoff(source: source)
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), handoff.source, .commonModes)
            CFRunLoopRun()
        }
        thread.name = "TrackDeck.modifierKeys"
        thread.qualityOfService = .userInteractive
        thread.start()
        CGEvent.tapEnable(tap: port, enable: true)
        return true
    }

    /// Tap thread.
    fileprivate func handleTapEvent(type: CGEventType, event: CGEvent) {
        switch type {
        case .flagsChanged:
            let flags = event.flags
            tracked.withLock { $0 = flags }
            postedSinceKeyChange.withLock { $0 = false }
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS turned the tap off: turn it back on, and don't trust what we have,
            // since a key change may have been missed while it was off.
            if let port = tap.withLock({ $0 }) { CGEvent.tapEnable(tap: port, enable: true) }
            // Only if no scroll event has been posted since the last key change (it would
            // make Command and Shift look released).
            if !postedSinceKeyChange.withLock({ $0 }) {
                tracked.withLock { $0 = CGEventSource.flagsState(.combinedSessionState) }
            }
        default:
            break
        }
    }
}

/// C callback for the modifier key tap. Runs on its own thread; never changes an event.
nonisolated private func modifierTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if let userInfo {
        Unmanaged<ModifierKeys>.fromOpaque(userInfo).takeUnretainedValue()
            .handleTapEvent(type: type, event: event)
    }
    return Unmanaged.passUnretained(event)
}

/// Lets this background app hide the pointer.
///
/// macOS normally ignores CGDisplayHideCursor from apps that aren't in front. The private
/// WindowServer connection property "SetsCursorInBackground" lifts that restriction. It's
/// looked up at runtime; if it's missing, the pointer simply isn't hidden and the put-back
/// behavior still applies. macOS shows the pointer again automatically if the app quits or
/// crashes, because hiding belongs to the app's own WindowServer connection.
nonisolated private enum BackgroundCursor {
    private typealias DefaultConnectionFunction = @convention(c) () -> Int32
    private typealias SetConnectionPropertyFunction =
        @convention(c) (Int32, Int32, CFString, CFTypeRef) -> Int32

    /// Evaluated once, the first time the pointer is frozen.
    static let isAllowed: Bool = {
        let searchAll = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
        guard let connectionSymbol = dlsym(searchAll, "_CGSDefaultConnection"),
              let setPropertySymbol = dlsym(searchAll, "CGSSetConnectionProperty")
        else {
            print("TrackDeck: background pointer hiding unavailable")
            return false
        }
        let defaultConnection = unsafeBitCast(connectionSymbol, to: DefaultConnectionFunction.self)
        let setProperty = unsafeBitCast(setPropertySymbol, to: SetConnectionPropertyFunction.self)
        let connection = defaultConnection()
        let result = setProperty(connection, connection, "SetsCursorInBackground" as CFString,
                                 true as CFBoolean)
        if result != 0 {
            print("TrackDeck: background pointer hiding refused (\(result))")
        }
        return result == 0
    }()
}

/// Moves a run loop source to the tap thread, which becomes its only user.
nonisolated private struct RunLoopSourceHandoff: @unchecked Sendable {
    let source: CFRunLoopSource
}

/// C callback for the event tap. Runs on the tap thread.
nonisolated private func pointerTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let lock = Unmanaged<PointerLock>.fromOpaque(userInfo).takeUnretainedValue()
    return lock.handleTapEvent(type: type, event: event)
}
