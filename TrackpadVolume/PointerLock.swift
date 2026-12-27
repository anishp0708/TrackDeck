import ApplicationServices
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
/// 2. If macOS has already moved the pointer before the tap sees the event, the tap puts it
///    straight back with CGWarpMouseCursorPosition (with the post-warp suppression delay at 0,
///    so the pointer doesn't lag afterwards).
/// The tap is disabled whenever no gesture is active, so the pointer, clicks and scrolling
/// are untouched outside a gesture. It runs on its own thread so a busy main thread can never
/// stall the mouse.
///
/// Thread safety: `state` and `tap` are protected by mutexes; the tap callback runs on the
/// tap thread, everything else on the main thread.
nonisolated final class PointerLock: @unchecked Sendable {
    private struct State {
        var frozen = false
        var point = CGPoint.zero
        /// Uptime of the last touch frame, for the tap thread's own safety timeout.
        var lastTouchFrame: TimeInterval = 0
        /// True while we have hidden the pointer (each hide must be matched by one show).
        var cursorHidden = false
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
        guard let port = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: pointerTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque())
        else {
            print("TrackpadVolume: couldn't create the pointer event tap")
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
    func freeze() {
        guard GestureConstants.freezePointerDuringGesture else { return }
        let point = CGEvent(source: nil)?.location ?? .zero
        state.withLock {
            $0.frozen = true
            $0.point = point
            $0.lastTouchFrame = ProcessInfo.processInfo.systemUptime
            // Hide/show calls are counted by macOS, so only hide once per freeze.
            if !$0.cursorHidden && BackgroundCursor.isAllowed {
                $0.cursorHidden = CGDisplayHideCursor(CGMainDisplayID()) == .success
            }
        }
        if let port = tap.withLock({ $0 }) {
            CGEvent.tapEnable(tap: port, enable: true)
        }
    }

    /// True while the pointer is being held still.
    var isFrozen: Bool { state.withLock { $0.frozen } }

    /// While frozen, puts the pointer back if it has moved. Called on every touch frame.
    func holdPosition() {
        let current = state.withLock { $0 }
        guard current.frozen else { return }
        Self.warpBackIfMoved(to: current.point)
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
            if wasFrozen {
                // Make sure it reappears exactly where it disappeared.
                Self.warpBackIfMoved(to: $0.point)
            }
            if $0.cursorHidden {
                CGDisplayShowCursor(CGMainDisplayID())
                $0.cursorHidden = false
            }
        }
        if let port = tap.withLock({ $0 }) {
            CGEvent.tapEnable(tap: port, enable: false)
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
            if state.withLock({ $0.frozen }), let port = tap.withLock({ $0 }) {
                CGEvent.tapEnable(tap: port, enable: true)
            }
            return Unmanaged.passUnretained(event)

        case .mouseMoved:
            let current = state.withLock { $0 }
            guard current.frozen else { return Unmanaged.passUnretained(event) }

            // Independent safety net, in case the main thread is busy: release if touch data
            // stopped or Command is no longer held. Reads the live key state rather than the
            // event's own flags, which trackpad movement events may not carry.
            let stale = ProcessInfo.processInfo.systemUptime - current.lastTouchFrame
                > GestureConstants.frameTimeout
            let commandHeld = CGEventSource.flagsState(.combinedSessionState).contains(.maskCommand)
            if stale || !commandHeld {
                release()
                return Unmanaged.passUnretained(event)
            }

            // If the pointer already moved before we saw the event, put it straight back.
            Self.warpBackIfMoved(to: current.point)
            return nil   // swallow the movement

        default:
            return Unmanaged.passUnretained(event)
        }
    }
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
            print("TrackpadVolume: background pointer hiding unavailable")
            return false
        }
        let defaultConnection = unsafeBitCast(connectionSymbol, to: DefaultConnectionFunction.self)
        let setProperty = unsafeBitCast(setPropertySymbol, to: SetConnectionPropertyFunction.self)
        let connection = defaultConnection()
        let result = setProperty(connection, connection, "SetsCursorInBackground" as CFString,
                                 true as CFBoolean)
        if result != 0 {
            print("TrackpadVolume: background pointer hiding refused (\(result))")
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
