import AppKit
import CoreGraphics
import QuartzCore
import Synchronization

/// Sends the Command + Shift scroll to the window under the pointer, as pixel-based,
/// continuous scroll-wheel events with real trackpad phases.
///
/// Smoothness comes first:
/// - It runs on its own thread, driven by a display link from the screen under the pointer,
///   so it moves exactly once per screen refresh (120 times a second on a 120 Hz screen).
/// - Touch frames come straight from the trackpad's thread (`noteFrame`), not through the
///   main thread, so a busy main thread can never make it stutter.
/// - The scroll path does no logging, no menu updates and no waiting on other threads; the
///   only shared state is behind a mutex that is held for microseconds.
///
/// Every event comes from a private event source with all modifier flags cleared, so the
/// Command and Shift keys the user is holding don't turn the scroll sideways or into a zoom.
/// Our own pointer event tap never sees these events (it only watches pointer movement and
/// left clicks).
nonisolated final class ScrollDriver: NSObject, @unchecked Sendable {
    private struct State {
        var motion: ScrollMotion?
        var deviceID = 0
        var fingerID = 0
        /// Where every event of this scroll (glide included) is sent: the point the pointer
        /// is locked at, so the scroll always goes to the window it started in.
        var location: CGPoint?
        /// The latest touch frames, so a scroll can pick up frames that arrived before the
        /// main thread decided to scroll, and measure the touch frame rate.
        var recent: [TouchFrame] = []
    }

    private static let recentFrameLimit = 48

    private let state = Mutex(State())
    /// Puts the pointer back on its locked point. Called on every screen refresh while the
    /// finger is down. Set once at start.
    var holdPointer: (@Sendable () -> Void)?
    private let source: CGEventSource?
    private let runLoop: CFRunLoop
    /// Only touched on the scroll thread.
    private var link: CADisplayLink?
    /// Only touched on the main thread: the display the link follows.
    private var linkDisplay: CGDirectDisplayID?

    override init() {
        // A private source: its events carry only the flags we give them, never the keys
        // the user is holding.
        source = CGEventSource(stateID: .privateState)
        if let source {
            // Posting must never hold back the real trackpad, mouse or keyboard.
            source.localEventsSuppressionInterval = 0
            let everything: CGEventFilterMask = [.permitLocalMouseEvents, .permitLocalKeyboardEvents,
                                                 .permitSystemDefinedEvents]
            source.setLocalEventsFilterDuringSuppressionState(
                everything, state: .eventSuppressionStateSuppressionInterval)
            source.setLocalEventsFilterDuringSuppressionState(
                everything, state: .eventSuppressionStateRemoteMouseDrag)
        }

        // The scroll thread: a run loop that lives for the life of the app.
        let box = RunLoopBox()
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            box.runLoop = CFRunLoopGetCurrent()
            // A port keeps the run loop alive while the display link is paused.
            RunLoop.current.add(NSMachPort(), forMode: .common)
            ready.signal()
            while true {
                RunLoop.current.run(mode: .default, before: .distantFuture)
            }
        }
        thread.name = "TrackDeck.scroll"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
        runLoop = box.runLoop!
        super.init()
    }

    // MARK: - Touch frames (trackpad thread)

    /// Every touch frame, straight from the trackpad's thread.
    func noteFrame(_ frame: TouchFrame) {
        state.withLock { state in
            state.recent.append(frame)
            if state.recent.count > Self.recentFrameLimit {
                state.recent.removeFirst(state.recent.count - Self.recentFrameLimit)
            }
            guard var motion = state.motion else { return }
            post(motion.handle(frame, deviceID: state.deviceID, fingerID: state.fingerID), at: state.location)
            state.motion = motion.isFinished ? nil : motion
        }
    }

    // MARK: - Control (main thread)

    /// Starts scrolling with the finger described by `start`, sending every event to
    /// `location` (the locked pointer position).
    @MainActor
    func begin(deviceID: Int, fingerID: Int, y: Double, time: Double, location: CGPoint?,
               settings: ScrollMotion.Settings) {
        followScreenUnderPointer()
        state.withLock { state in
            // Anything still running (a glide) ends first, where it was going.
            if var old = state.motion { post(old.stop(), at: state.location) }
            state.location = location
            var settings = settings
            settings.inputDelay = Self.inputDelay(for: deviceID, in: state.recent)
            var motion = ScrollMotion(settings: settings, anchorY: y, anchorTime: time)
            // Frames that arrived after the decision but before this call.
            for frame in state.recent where frame.time > time {
                post(motion.handle(frame, deviceID: deviceID, fingerID: fingerID), at: location)
            }
            state.motion = motion.isFinished ? nil : motion
            state.deviceID = deviceID
            state.fingerID = fingerID
        }
        onScrollThread { [weak self] in
            self?.link?.isPaused = false
        }
    }

    /// The main thread saw the finger lift (the trackpad thread normally sees it first).
    func fingerLifted() {
        state.withLock { state in
            state.motion?.fingerLifted()
        }
    }

    /// Stops at once, glide included, always sending the matching "ended" event.
    func stop() {
        state.withLock { state in
            guard var motion = state.motion else { return }
            post(motion.stop(), at: state.location)
            state.motion = nil
        }
    }

    /// Stops a glide at once (a touch, click, key press or app switch). Does nothing while
    /// the finger is still down.
    func stopGlide() {
        state.withLock { state in
            guard var motion = state.motion else { return }
            post(motion.stopAfterLift(), at: state.location)
            state.motion = motion.isFinished ? nil : motion
        }
    }

    // MARK: - Display link (scroll thread)

    @objc private func step(_ link: CADisplayLink) {
        let time = link.targetTimestamp
        let (idle, fingerDown) = state.withLock { state -> (Bool, Bool) in
            guard var motion = state.motion else { return (true, false) }
            post(motion.frame(at: time), at: state.location)
            state.motion = motion.isFinished ? nil : motion
            return (motion.isFinished, motion.stage == .following)
        }
        // While the finger is down, the pointer goes back on its locked point every frame.
        if fingerDown { holdPointer?() }
        // Nothing to do: stop asking for frames until the next scroll.
        if idle { link.isPaused = true }
    }

    /// Uses a display link from the screen under the pointer (made on the main thread,
    /// run on the scroll thread), so frames match that screen's refresh rate.
    @MainActor
    private func followScreenUnderPointer() {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
                ?? NSScreen.main,
              let display = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        else { return }
        guard display != linkDisplay else { return }
        linkDisplay = display
        let newLink = screen.displayLink(target: self, selector: #selector(step(_:)))
        let fastest = Float(max(screen.maximumFramesPerSecond, 60))
        newLink.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: fastest, preferred: fastest)
        newLink.isPaused = true
        let handoff = LinkHandoff(link: newLink)
        onScrollThread { [weak self] in
            self?.link?.invalidate()
            handoff.link.add(to: .current, forMode: .common)
            self?.link = handoff.link
        }
    }

    private func onScrollThread(_ block: @escaping @Sendable () -> Void) {
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue, block)
        CFRunLoopWakeUp(runLoop)
    }

    /// How far behind real time to replay the finger: 1.25 touch frame intervals, from the
    /// trackpad's recent frames, within the limits in GestureConstants.
    private static func inputDelay(for deviceID: Int, in frames: [TouchFrame]) -> Double {
        let times = frames.filter { $0.deviceID == deviceID }.map(\.time).suffix(12)
        guard times.count >= 3, let first = times.first, let last = times.last, last > first else {
            return GestureConstants.scrollInputDelayMax
        }
        let interval = (last - first) / Double(times.count - 1)
        return min(max(interval * GestureConstants.scrollInputDelayFactor,
                       GestureConstants.scrollInputDelayMin),
                   GestureConstants.scrollInputDelayMax)
    }

    // MARK: - Posting

    /// Posts events in order. Called with the state locked, so events from different
    /// threads can never be sent out of order.
    private func post(_ events: [ScrollMotion.Event], at location: CGPoint?) {
        for event in events {
            Self.makeEvent(event, source: source, location: location)?.post(tap: .cghidEventTap)
            ModifierKeys.shared.notePostedEvent()
        }
    }

    /// A vertical, pixel-based, continuous scroll-wheel event with its phases set and no
    /// modifier flags, aimed at `location` (global display coordinates; nil: wherever the
    /// pointer is).
    static func makeEvent(_ event: ScrollMotion.Event, source: CGEventSource?,
                          location: CGPoint? = nil) -> CGEvent? {
        guard let scroll = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 1,
                                   wheel1: Int32(clamping: event.pixels), wheel2: 0, wheel3: 0)
        else { return nil }
        let (scrollPhase, momentumPhase) = phases(of: event.phase)
        if let location { scroll.location = location }
        scroll.flags = []
        scroll.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        scroll.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: Int64(event.pixels))
        scroll.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: Double(event.pixels))
        scroll.setIntegerValueField(.scrollWheelEventScrollPhase, value: scrollPhase)
        scroll.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentumPhase)
        return scroll
    }

    /// CGScrollPhase and CGMomentumScrollPhase values for a phase.
    static func phases(of phase: ScrollMotion.Phase) -> (scroll: Int64, momentum: Int64) {
        switch phase {
        case .began: (Int64(CGScrollPhase.began.rawValue), Int64(CGMomentumScrollPhase.none.rawValue))
        case .changed: (Int64(CGScrollPhase.changed.rawValue), Int64(CGMomentumScrollPhase.none.rawValue))
        case .ended: (Int64(CGScrollPhase.ended.rawValue), Int64(CGMomentumScrollPhase.none.rawValue))
        case .momentumBegan: (0, Int64(CGMomentumScrollPhase.begin.rawValue))
        case .momentumChanged: (0, Int64(CGMomentumScrollPhase.continuous.rawValue))
        case .momentumEnded: (0, Int64(CGMomentumScrollPhase.end.rawValue))
        }
    }
}

/// Reads System Settings › Trackpad › Natural scrolling.
nonisolated enum ScrollDirectionSetting {
    /// Posted by System Settings when Natural scrolling is switched.
    static let changedNotification = Notification.Name("SwipeScrollDirectionDidChangeNotification")

    /// True when Natural scrolling is on (the default when it has never been changed).
    static func isNatural() -> Bool {
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        let value = CFPreferencesCopyAppValue("com.apple.swipescrolldirection" as CFString,
                                              kCFPreferencesAnyApplication)
        return (value as? Bool) ?? true
    }
}

/// Carries the scroll thread's run loop out of the thread once, at start.
nonisolated private final class RunLoopBox: @unchecked Sendable {
    var runLoop: CFRunLoop?
}

/// Moves a display link from the main thread to the scroll thread, its only user after that.
nonisolated private struct LinkHandoff: @unchecked Sendable {
    let link: CADisplayLink
}
