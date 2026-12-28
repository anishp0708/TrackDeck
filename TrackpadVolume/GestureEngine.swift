import Foundation

/// Pure gesture logic: turns touch frames + modifier-key state into volume, brightness,
/// play/pause and space-switching actions. No system calls, so it is fully unit-testable.
nonisolated struct GestureEngine {
    /// What a slide controls.
    enum Kind: Equatable, Sendable {
        /// Horizontal slide along the volume bar.
        case volume
        /// Vertical slide along the brightness bar.
        case brightness
    }

    /// The areas a finger can land in. They never overlap.
    enum Area: Equatable, Sendable {
        case volumeBar
        case playPauseCorner
        case brightnessBar
        /// The bottom edge, for scrubbing through media.
        case mediaBar
    }

    /// What the media pill shows when a scrub starts.
    enum MediaDisplay: Equatable, Sendable {
        /// Scrubbing: the position and length in seconds.
        case position(Double, duration: Double)
        case nothingPlaying
        case cantSkip
        case unavailable
    }

    /// A jump to make when a scrub ends.
    struct MediaSeek: Equatable, Sendable {
        /// The track the jump belongs to; it's cancelled if a different one is playing.
        let trackID: String
        /// Where to jump, in seconds.
        let position: Double
    }

    /// Which way to switch spaces.
    enum SpaceDirection: Equatable, Sendable {
        /// To the space on the left (finger swiped left).
        case left
        /// To the space on the right (finger swiped right).
        case right
    }

    /// Where a Command + Shift scroll starts: the finger and its position at the moment
    /// scrolling was decided, so the page never jumps.
    struct ScrollStart: Equatable, Sendable {
        let deviceID: Int
        let fingerID: Int
        /// Finger height, 0 (near edge) ... 1 (top edge).
        let y: Double
        /// The touch frame's time (TouchFrame.time).
        let time: Double
    }

    /// What the caller should do after a frame. Values are 0...1.
    enum Action: Equatable {
        /// Nothing to do.
        case none
        /// A slide just started (caller should freeze the pointer and show the widget).
        /// `start` is nil when there's nothing to control (no volume or brightness control).
        case began(Kind, start: Double?)
        /// Move the value toward this target (always a whole percent).
        case setTarget(Kind, Double)
        /// The slide ended (caller must release the pointer and land on `final`).
        case ended(Kind, final: Double?)
        /// A finger landed in the play/pause corner with Command held: block clicks and keep the
        /// pointer still until shortly after it lifts.
        case playPauseTapBegan
        /// That finger lifted (or tracking stopped). `toggle` is true only when it completes
        /// a valid double tap, and is reported at most once per double tap.
        case playPauseTapEnded(toggle: Bool)
        /// A finger landed with Command + Shift held: hold the pointer. It becomes a space
        /// swipe or a scroll once it has moved far enough to tell which.
        case spaceSwipeBegan
        /// Switch one space (at most once per swipe).
        case switchSpace(SpaceDirection)
        /// The swipe is over or given up (and it never became a scroll): give the pointer back.
        case spaceSwipeEnded
        /// The Command + Shift touch is mostly up and down: scroll from here. The pointer
        /// stays held.
        case scrollBegan(ScrollStart)
        /// The scroll is over: give the pointer back. `lifted` is true when the finger lifted
        /// (it may glide); false means stop at once.
        case scrollEnded(lifted: Bool)
        /// A finger landed on the media bar with Command held: freeze the pointer and show
        /// the media pill.
        case mediaScrubBegan(MediaDisplay)
        /// The scrub moved: update the pill only (nothing is jumped yet).
        case mediaScrubMoved(position: Double, duration: Double)
        /// The scrub is over: give the pointer back, and jump if `seek` isn't nil. nil means
        /// it was cancelled or never moved, and the media is left where it is.
        case mediaScrubEnded(seek: MediaSeek?)
    }

    /// The slide currently in progress.
    private struct ActiveGesture {
        let kind: Kind
        let deviceID: Int
        let fingerID: Int
        /// Finger position along the slide axis (in trackpad widths) and value (in percent)
        /// that movement is measured from.
        var anchorTravel: Double
        var anchorPercent: Double
        /// Current target in percent; nil when there's nothing to control.
        var targetPercent: Double?
        var passedDeadZone = false
    }

    /// A finger resting in the play/pause corner, being watched to see if it's a valid tap.
    private struct CornerTap {
        let deviceID: Int
        let fingerID: Int
        let landedAt: Double
        let start: TouchPoint
        /// True if this is the second tap of a possible double tap.
        let isSecondTap: Bool
        /// Cleared for good as soon as any rule is broken.
        var stillValid = true
    }

    /// A finger that landed with Command + Shift held: a space swipe or a scroll.
    private struct SpaceSwipe {
        let deviceID: Int
        let fingerID: Int
        let start: TouchPoint
        /// Decided once, then kept until the finger lifts.
        var choice: CommandShiftChoice = .undecided
        /// Set once the space has been switched; nothing more happens until the finger lifts.
        var switched = false
        /// While scrolling: when Command or Shift was released (the scroll stops unless the
        /// finger lifts within scrollKeyReleaseGrace).
        var keysReleasedAt: Double?
    }

    /// A finger scrubbing on the media bar.
    private struct MediaScrub {
        let deviceID: Int
        let fingerID: Int
        /// nil when there's nothing to scrub (only a message is shown).
        let track: MediaTrack?
        /// Where the scrub started, in seconds.
        let startPosition: Double
        /// Finger x and position (seconds) that movement is measured from.
        var anchorX: Double
        var anchorPosition: Double
        /// Where the jump would go, in seconds.
        var target: Double
        var passedDeadZone = false
    }

    /// Where the last jump went, so lifting and sliding again carries on from there even
    /// before the app reports the new position. Kept only while Command stays held.
    private struct CarriedMedia {
        let trackID: String
        let position: Double
        let at: Double
        let rate: Double
    }

    /// A good first tap in the play/pause corner, waiting for its second tap.
    private struct FirstTap {
        let deviceID: Int
        let liftedAt: Double
    }

    /// Identifies one finger on one trackpad.
    private struct FingerKey: Hashable {
        let deviceID: Int
        let fingerID: Int
    }

    /// What a finger is for. Decided once, from the first frame it appears in, and kept until
    /// it lifts, so pressing or releasing a key later never turns it into something else.
    private enum Landing {
        /// Landed with Command + Shift held (and no Control or Option): a space swipe,
        /// wherever it is on the pad.
        case spaceSwipe
        /// Landed inside this area without Command + Shift, and not yet used for a slide or
        /// tap. These need Command without Shift.
        case area(Area)
        /// Outside every area, or already used: can't start anything.
        case notEligible
    }

    /// Change per unit of finger travel, measured in trackpad widths
    /// (see GestureConstants.defaultSensitivity).
    var sensitivity: Double = GestureConstants.defaultSensitivity
    /// The trackpad's height divided by its width. Vertical travel is multiplied by this, so
    /// the same physical finger distance gives the same change in both directions.
    var padHeightToWidth: Double = GestureConstants.defaultPadHeightToWidth

    private var active: ActiveGesture?
    private var cornerTap: CornerTap?
    private var firstTap: FirstTap?
    private var spaceSwipe: SpaceSwipe?
    private var mediaScrub: MediaScrub?
    private var carriedMedia: CarriedMedia?
    /// Every finger currently down, and where it first landed.
    private var fingerLandings: [FingerKey: Landing] = [:]
    /// Target (percent) carried over to the next slide while Command stays held, so you can
    /// lift your finger and slide again to keep going. Only used by a slide of the same kind.
    private var carried: (kind: Kind, percent: Double)?
    /// Time of the last frame from the active trackpad (for the safety timeout).
    private var lastFrameTime: Double = 0

    /// True while a slide is in progress.
    var isActive: Bool { active != nil }

    /// What the active slide controls, if any.
    var activeKind: Kind? { active?.kind }

    /// True while a finger that landed in the play/pause corner is still down.
    var isTrackingPlayPauseTap: Bool { cornerTap != nil }

    /// True after a good first tap, while a second tap would still count.
    var isWaitingForSecondTap: Bool { firstTap != nil }

    /// True while a Command + Shift touch (space swipe or scroll) is in progress (the
    /// pointer is held).
    var isTrackingSpaceSwipe: Bool { spaceSwipe != nil }

    /// True while a Command + Shift touch is scrolling.
    var isScrolling: Bool { spaceSwipe?.choice == .scroll }

    /// How far the Command + Shift finger has moved from where it landed, along the decided
    /// direction (for the pointer stretch). nil while undecided, or when there's no such touch
    /// or its finger isn't in `frame`. Only reads; never changes the gesture.
    func commandShiftPull(in frame: TouchFrame) -> PointerStretch.Pull? {
        guard let swipe = spaceSwipe, frame.deviceID == swipe.deviceID,
              let finger = frame.touches.first(where: { $0.id == swipe.fingerID }) else { return nil }
        switch swipe.choice {
        case .undecided:
            return nil
        case .spaceSwipe:
            return PointerStretch.Pull(axis: .horizontal, distance: finger.x - swipe.start.x)
        case .scroll:
            return PointerStretch.Pull(axis: .vertical,
                                       distance: (finger.y - swipe.start.y) * padHeightToWidth)
        }
    }

    /// True while a media scrub is in progress.
    var isTrackingMediaScrub: Bool { mediaScrub != nil }

    /// The pointer must be frozen exactly while a slide, space swipe or media scrub is
    /// active, and released otherwise. (The play/pause corner keeps the pointer still through
    /// PointerLock's click guard instead.)
    var shouldFreezePointer: Bool { active != nil || spaceSwipe != nil || mediaScrub != nil }

    // MARK: - Areas

    /// The area containing this point, if any. The single source of truth for all areas:
    /// x = 0.90 belongs to the right-hand areas and y = 0.85 to the top ones, so a point
    /// can never be in two areas.
    static func area(for point: TouchPoint) -> Area? {
        if point.x >= GestureConstants.rightEdgeMinX {
            return point.y >= GestureConstants.topStripMinY ? .playPauseCorner : .brightnessBar
        }
        if point.x >= GestureConstants.zoneMinX && point.y >= GestureConstants.zoneMinY {
            return .volumeBar
        }
        if point.x >= GestureConstants.mediaZoneMinX && point.x < GestureConstants.mediaZoneMaxX
            && point.y >= GestureConstants.mediaZoneMinY && point.y <= GestureConstants.mediaZoneMaxY {
            return .mediaBar
        }
        return nil
    }

    static func isInMediaStartZone(_ point: TouchPoint) -> Bool {
        area(for: point) == .mediaBar
    }

    /// Where a media scrub keeps being tracked after it starts.
    static func isInMediaTrackingZone(_ point: TouchPoint) -> Bool {
        point.y <= GestureConstants.mediaTrackingMaxY
    }

    /// Volume bar.
    static func isInStartZone(_ point: TouchPoint) -> Bool {
        area(for: point) == .volumeBar
    }

    static func isInBrightnessStartZone(_ point: TouchPoint) -> Bool {
        area(for: point) == .brightnessBar
    }

    /// Which slide a finger landing here would start, if any.
    static func startZone(for point: TouchPoint) -> Kind? {
        switch area(for: point) {
        case .volumeBar: .volume
        case .brightnessBar: .brightness
        case .playPauseCorner, .mediaBar, nil: nil
        }
    }

    /// Volume tracking zone.
    static func isInTrackingZone(_ point: TouchPoint) -> Bool {
        point.y >= GestureConstants.trackingMinY
    }

    static func isInTrackingZone(_ point: TouchPoint, for kind: Kind) -> Bool {
        switch kind {
        case .volume: isInTrackingZone(point)
        case .brightness: point.x >= GestureConstants.brightnessTrackingMinX
        }
    }

    /// Lowest allowed target in percent.
    private static func minPercent(for kind: Kind) -> Double {
        kind == .brightness ? GestureConstants.brightnessMinPercent : 0
    }

    /// Finger position along the slide's axis, in trackpad widths.
    /// Volume: x (right is louder). Brightness: y scaled to widths (up is brighter).
    private func travel(of point: TouchPoint, for kind: Kind) -> Double {
        switch kind {
        case .volume: point.x
        case .brightness: point.y * padHeightToWidth
        }
    }

    // MARK: - Frame processing

    /// Processes one touch frame.
    /// - Parameters:
    ///   - frame: fingers currently touching one trackpad.
    ///   - commandHeld: live state of the Command key.
    ///   - shiftHeld: live state of the Shift key. With Command + Shift held when a finger
    ///     lands, it can only switch spaces; the other gestures need Command without Shift.
    ///   - controlOrOptionHeld: Control or Option is held (stops a space swipe or a scrub).
    ///   - now: current time in seconds (any steady clock), used for timing taps and the
    ///     safety timeout.
    ///   - currentVolume: the system volume; only called when a volume slide starts (and not
    ///     when continuing after lifting the finger). nil means the device has no volume control.
    ///   - currentBrightness: the display brightness; only called when a brightness slide
    ///     starts. nil means there's no brightness control.
    ///   - currentMedia: what's playing; only called when a media scrub starts.
    mutating func process(
        _ frame: TouchFrame,
        commandHeld: Bool,
        shiftHeld: Bool = false,
        controlOrOptionHeld: Bool = false,
        now: Double = 0,
        currentVolume: () -> Double?,
        currentBrightness: () -> Double? = { nil },
        currentMedia: () -> MediaStart = { .unavailable }
    ) -> Action {
        let newFingers = updateFingerHistory(
            with: frame, spaceKeysHeld: commandHeld && shiftHeld && !controlOrOptionHeld)
        if !commandHeld {
            carried = nil
            carriedMedia = nil
        }
        updateFirstTap(frame, newFingers: newFingers, commandHeld: commandHeld, shiftHeld: shiftHeld, now: now)

        if cornerTap != nil {
            return processCornerTap(frame, commandHeld: commandHeld, shiftHeld: shiftHeld, now: now)
        }

        if spaceSwipe != nil {
            return processSpaceSwipe(frame, commandHeld: commandHeld, shiftHeld: shiftHeld,
                                     controlOrOptionHeld: controlOrOptionHeld, now: now)
        }

        if mediaScrub != nil {
            return processMediaScrub(frame, commandHeld: commandHeld, now: now)
        }

        if var gesture = active {
            // Frames from a different trackpad don't affect a slide in progress.
            guard frame.deviceID == gesture.deviceID else { return .none }
            lastFrameTime = now

            guard commandHeld,
                  frame.touches.count == 1,
                  let finger = frame.touches.first,
                  finger.id == gesture.fingerID,
                  Self.isInTrackingZone(finger, for: gesture.kind)
            else {
                return endGesture(keepTargetForNextSlide: commandHeld)
            }

            guard let target = gesture.targetPercent else { return .none }

            let position = travel(of: finger, for: gesture.kind)
            if !gesture.passedDeadZone {
                guard abs(position - gesture.anchorTravel) >= GestureConstants.deadZone else { return .none }
                gesture.passedDeadZone = true
            }

            // Absolute mapping from finger travel to value: no acceleration, so the same
            // distance always gives the same change regardless of speed.
            let lowest = Self.minPercent(for: gesture.kind)
            var raw = gesture.anchorPercent + (position - gesture.anchorTravel) * sensitivity * 100
            // At the limits, move the anchor so reversing direction responds immediately.
            if raw > 100 {
                gesture.anchorTravel = position
                gesture.anchorPercent = 100
                raw = 100
            } else if raw < lowest {
                gesture.anchorTravel = position
                gesture.anchorPercent = lowest
                raw = lowest
            }

            // Settle on whole percents. Hysteresis ignores jitter around a boundary, but a
            // slow, steady movement still passes through every single percent.
            let snapped = raw.rounded()
            var newTarget = target
            if snapped != target && abs(raw - target) >= 0.5 + GestureConstants.percentHysteresis {
                newTarget = snapped
            }
            gesture.targetPercent = newTarget
            active = gesture
            return newTarget == target ? .none : .setTarget(gesture.kind, newTarget / 100)
        }

        // Nothing in progress: check whether a slide or a play/pause tap should start.
        guard commandHeld,
              frame.touches.count == 1,
              let finger = frame.touches.first
        else {
            return .none
        }
        let key = FingerKey(deviceID: frame.deviceID, fingerID: finger.id)
        guard let landing = fingerLandings[key] else { return .none }

        // Whatever happens next, this finger can't start anything else until it lifts.
        fingerLandings[key] = .notEligible
        lastFrameTime = now

        let area: Area
        switch landing {
        case .notEligible:
            return .none
        case .spaceSwipe:
            // Landed with both keys held: a space swipe, wherever it is. Both keys must still
            // be held now, with nothing else.
            guard newFingers.contains(key), shiftHeld, !controlOrOptionHeld else { return .none }
            spaceSwipe = SpaceSwipe(deviceID: frame.deviceID, fingerID: finger.id, start: finger)
            return .spaceSwipeBegan
        case .area(let landedIn):
            // Volume, brightness, the timeline and the corner need Command without Shift.
            guard !shiftHeld else { return .none }
            area = landedIn
        }

        let kind: Kind
        switch area {
        case .playPauseCorner:
            // A tap only counts if Command was already held when the finger landed.
            guard newFingers.contains(key) else { return .none }
            // updateFirstTap has already dropped a first tap that is too old.
            cornerTap = CornerTap(deviceID: frame.deviceID, fingerID: finger.id, landedAt: now,
                              start: finger, isSecondTap: firstTap != nil)
            return .playPauseTapBegan
        case .mediaBar:
            // Command alone: Shift, Control or Option means it's meant for something else.
            guard !shiftHeld, !controlOrOptionHeld, Self.isInMediaTrackingZone(finger) else { return .none }
            return startMediaScrub(frame: frame, finger: finger, now: now, media: currentMedia())
        case .volumeBar:
            kind = .volume
        case .brightnessBar:
            kind = .brightness
        }

        // The area comes from where the finger first landed. If it has since drifted out
        // of the slide's tracking zone (Command pressed late), don't start.
        guard Self.isInTrackingZone(finger, for: kind) else { return .none }

        // Continue from the previous slide of the same kind if Command was held throughout;
        // otherwise read the current value once, now. A carried value never crosses over
        // between volume and brightness.
        let carriedPercent = carried?.kind == kind ? carried?.percent : nil
        carried = nil
        let startPercent = carriedPercent ?? {
            let read = kind == .volume ? currentVolume() : currentBrightness()
            return read.map { min(max($0, 0), 1) * 100 }
        }()

        active = ActiveGesture(kind: kind, deviceID: frame.deviceID, fingerID: finger.id,
                               anchorTravel: travel(of: finger, for: kind),
                               anchorPercent: startPercent ?? 0,
                               targetPercent: startPercent)
        return .began(kind, start: startPercent.map { $0 / 100 })
    }

    /// Watches the finger in the play/pause corner until it lifts.
    private mutating func processCornerTap(_ frame: TouchFrame, commandHeld: Bool, shiftHeld: Bool,
                                           now: Double) -> Action {
        guard var tap = cornerTap, frame.deviceID == tap.deviceID else { return .none }
        lastFrameTime = now

        let finger = frame.touches.first { $0.id == tap.fingerID }
        let tooLong = now - tap.landedAt > GestureConstants.playPauseTapMaxDuration

        // Any broken rule spoils the tap for good, even if things look fine again later.
        if !commandHeld || shiftHeld || frame.touches.count > 1 || tooLong {
            tap.stillValid = false
        }
        if let finger {
            let moved = hypot(finger.x - tap.start.x, finger.y - tap.start.y)
            if moved >= GestureConstants.playPauseTapMaxMovement {
                tap.stillValid = false
            }
        }

        guard finger == nil else {
            cornerTap = tap
            return .none
        }

        // The finger lifted.
        cornerTap = nil
        guard tap.stillValid else {
            // A broken tap resets the count.
            firstTap = nil
            return .playPauseTapEnded(toggle: false)
        }
        if tap.isSecondTap {
            // Second good tap: toggle once, then count from zero again.
            firstTap = nil
            return .playPauseTapEnded(toggle: true)
        }
        firstTap = FirstTap(deviceID: tap.deviceID, liftedAt: now)
        return .playPauseTapEnded(toggle: false)
    }

    /// Resets the double-tap count when the gap is too long, Command is released, Shift is
    /// pressed, or any other touch happens between the taps.
    private mutating func updateFirstTap(_ frame: TouchFrame, newFingers: Set<FingerKey>,
                                         commandHeld: Bool, shiftHeld: Bool, now: Double) {
        guard let first = firstTap else { return }
        if !commandHeld || shiftHeld || now - first.liftedAt > GestureConstants.playPauseDoubleTapWindow {
            firstTap = nil
            return
        }
        guard !frame.touches.isEmpty else { return }
        // The only touch allowed now is a single new finger landing in the corner.
        let isSecondTapLanding = frame.deviceID == first.deviceID
            && frame.touches.count == 1
            && newFingers.count == 1
            && Self.area(for: frame.touches[0]) == .playPauseCorner
        if !isSecondTapLanding {
            firstTap = nil
        }
    }

    /// Watches a Command + Shift touch: decides between a space swipe and a scroll, then
    /// follows it until it lifts or is stopped.
    private mutating func processSpaceSwipe(_ frame: TouchFrame, commandHeld: Bool, shiftHeld: Bool,
                                            controlOrOptionHeld: Bool, now: Double) -> Action {
        guard var swipe = spaceSwipe, frame.deviceID == swipe.deviceID else { return .none }
        lastFrameTime = now
        let keysHeld = commandHeld && shiftHeld && !controlOrOptionHeld
        let finger = frame.touches.first { $0.id == swipe.fingerID }

        if swipe.choice == .scroll {
            // The finger lifted (even with the keys just released): it may glide.
            guard finger != nil else { return endSpaceSwipe(lifted: true) }
            // A second finger stops the scroll.
            guard frame.touches.count == 1 else { return endSpaceSwipe(lifted: false) }
            if keysHeld {
                swipe.keysReleasedAt = nil
            } else {
                // A key was released: stop, unless the finger lifts within the grace time.
                let releasedAt = swipe.keysReleasedAt ?? now
                swipe.keysReleasedAt = releasedAt
                if now - releasedAt > GestureConstants.scrollKeyReleaseGrace {
                    return endSpaceSwipe(lifted: false)
                }
            }
            spaceSwipe = swipe
            return .none
        }

        guard keysHeld, frame.touches.count == 1, let finger else {
            return endSpaceSwipe(lifted: false)
        }
        guard !swipe.switched else { return .none }

        if swipe.choice == .undecided {
            swipe.choice = CommandShiftChoice.choose(from: swipe.start, to: finger,
                                                     padHeightToWidth: padHeightToWidth)
            spaceSwipe = swipe
            if swipe.choice == .scroll {
                // Scroll from where the finger is now, so the page doesn't jump.
                return .scrollBegan(ScrollStart(deviceID: frame.deviceID, fingerID: finger.id,
                                                y: finger.y, time: frame.time))
            }
            guard swipe.choice == .spaceSwipe else { return .none }
        }

        // A space swipe: switches once the finger is far enough sideways from where it
        // landed, however much it drifts up or down. It never scrolls.
        let sideways = finger.x - swipe.start.x
        if abs(sideways) >= GestureConstants.spaceSwipeDistance {
            spaceSwipe?.switched = true
            return .switchSpace(sideways < 0 ? .left : .right)
        }
        return .none
    }

    /// Ends the Command + Shift touch. A scroll reports how it ended; anything else just
    /// gives the pointer back.
    private mutating func endSpaceSwipe(lifted: Bool) -> Action {
        guard let swipe = spaceSwipe else { return .none }
        spaceSwipe = nil
        return swipe.choice == .scroll ? .scrollEnded(lifted: lifted) : .spaceSwipeEnded
    }

    /// Gives up the space swipe or scroll at once (the user physically clicked). The finger
    /// does nothing more until it lifts.
    mutating func cancelSpaceSwipe() -> Action {
        endSpaceSwipe(lifted: false)
    }

    // MARK: - Media scrub

    /// Starts a scrub from the current playback position, so touching never jumps.
    private mutating func startMediaScrub(frame: TouchFrame, finger: TouchPoint, now: Double,
                                          media: MediaStart) -> Action {
        let display: MediaDisplay
        switch media {
        case .seekable(var reading):
            // Carry on from the last jump if Command stayed held and it's the same track:
            // the app may not have reported the new position yet.
            if let carry = carriedMedia, carry.trackID == reading.trackID {
                let position = carry.position + max(0, now - carry.at) * carry.rate
                reading = MediaTrack(trackID: reading.trackID, position: position,
                                     duration: reading.duration, rate: carry.rate)
            }
            let start = min(max(reading.position, 0), Self.latestPosition(in: reading.duration))
            mediaScrub = MediaScrub(deviceID: frame.deviceID, fingerID: finger.id, track: reading,
                                    startPosition: start, anchorX: finger.x, anchorPosition: start,
                                    target: start)
            return .mediaScrubBegan(.position(start, duration: reading.duration))
        case .nothingPlaying:
            display = .nothingPlaying
        case .cantSkip:
            display = .cantSkip
        case .unavailable:
            display = .unavailable
        }
        // Nothing to scrub: show why, and change nothing.
        carriedMedia = nil
        mediaScrub = MediaScrub(deviceID: frame.deviceID, fingerID: finger.id, track: nil,
                                startPosition: 0, anchorX: finger.x, anchorPosition: 0, target: 0)
        return .mediaScrubBegan(display)
    }

    /// The latest position a jump may land on: 1 second before the end (or the start, for
    /// media shorter than that).
    static func latestPosition(in duration: Double) -> Double {
        max(0, duration - GestureConstants.mediaEndMargin)
    }

    /// Follows the scrub finger. Only the pill changes while sliding; the jump happens once,
    /// when the finger lifts.
    private mutating func processMediaScrub(_ frame: TouchFrame, commandHeld: Bool, now: Double) -> Action {
        guard var scrub = mediaScrub, frame.deviceID == scrub.deviceID else { return .none }
        lastFrameTime = now

        // Command released or a second finger: cancel, leaving the media where it was.
        guard commandHeld, frame.touches.count <= 1 else { return cancelMediaScrub() }

        guard let finger = frame.touches.first, finger.id == scrub.fingerID else {
            // The finger lifted: jump.
            return finishMediaScrub(now: now)
        }
        // Leaving the bottom area counts as lifting.
        guard Self.isInMediaTrackingZone(finger) else { return finishMediaScrub(now: now) }

        guard let track = scrub.track else { return .none }
        if !scrub.passedDeadZone {
            guard abs(finger.x - scrub.anchorX) >= GestureConstants.deadZone else { return .none }
            scrub.passedDeadZone = true
        }

        // A full width covers the whole length, up to 10 minutes. The volume Sensitivity
        // setting isn't used here.
        let secondsPerWidth = min(track.duration, GestureConstants.mediaMaxSecondsPerWidth)
        let latest = Self.latestPosition(in: track.duration)
        var raw = scrub.anchorPosition + (finger.x - scrub.anchorX) * secondsPerWidth
        // At the limits, move the anchor so reversing direction responds immediately.
        if raw > latest {
            scrub.anchorX = finger.x
            scrub.anchorPosition = latest
            raw = latest
        } else if raw < 0 {
            scrub.anchorX = finger.x
            scrub.anchorPosition = 0
            raw = 0
        }
        // Settle on whole seconds (what the pill shows), still within the limits.
        let target = min(max(raw.rounded(), 0), latest)
        let previous = scrub.target
        scrub.target = target
        mediaScrub = scrub
        guard target != previous else { return .none }
        return .mediaScrubMoved(position: target, duration: track.duration)
    }

    /// The finger lifted: jump once to the target (unless it barely moved).
    private mutating func finishMediaScrub(now: Double) -> Action {
        guard let scrub = mediaScrub else { return .none }
        mediaScrub = nil
        guard let track = scrub.track, scrub.passedDeadZone,
              abs(scrub.target - scrub.startPosition) >= GestureConstants.mediaMinJump else {
            return .mediaScrubEnded(seek: nil)
        }
        carriedMedia = CarriedMedia(trackID: track.trackID, position: scrub.target, at: now, rate: track.rate)
        return .mediaScrubEnded(seek: MediaSeek(trackID: track.trackID, position: scrub.target))
    }

    /// Ends the scrub without jumping.
    private mutating func cancelMediaScrub() -> Action {
        guard mediaScrub != nil else { return .none }
        mediaScrub = nil
        return .mediaScrubEnded(seek: nil)
    }

    /// The app reported a different track (or nothing playing). A scrub in progress is
    /// cancelled, since its target belongs to the old track.
    mutating func mediaTrackChanged(to trackID: String?) -> Action {
        if let carry = carriedMedia, carry.trackID != trackID {
            carriedMedia = nil
        }
        guard let track = mediaScrub?.track, track.trackID != trackID else { return .none }
        return cancelMediaScrub()
    }

    /// Safety check, called about 20 times a second while a slide, tap or swipe is in
    /// progress. Ends a slide if Command was released or touch data stopped arriving; drops
    /// a tap (without toggling) if touch data stopped; ends a space swipe if a key changed or
    /// touch data stopped, and a scroll if touch data stopped or a key stayed released for
    /// longer than the grace time.
    mutating func tick(now: Double, commandHeld: Bool, shiftHeld: Bool = false,
                       controlOrOptionHeld: Bool = false) -> Action {
        if !commandHeld {
            carried = nil
            carriedMedia = nil
        }
        if let first = firstTap,
           !commandHeld || shiftHeld || now - first.liftedAt > GestureConstants.playPauseDoubleTapWindow {
            // Shift pressed between the taps also breaks the double tap.
            firstTap = nil
        }
        let stale = now - lastFrameTime > GestureConstants.frameTimeout
        if mediaScrub != nil {
            // Command released or touch data stopped before the lift: cancel, no jump.
            return stale || !commandHeld ? cancelMediaScrub() : .none
        }
        if let swipe = spaceSwipe {
            if stale { return endSpaceSwipe(lifted: false) }
            let keysHeld = commandHeld && shiftHeld && !controlOrOptionHeld
            guard swipe.choice == .scroll else {
                return keysHeld ? .none : endSpaceSwipe(lifted: false)
            }
            // Scrolling: a released key stops it once the grace time has passed without a lift.
            if keysHeld {
                spaceSwipe?.keysReleasedAt = nil
                return .none
            }
            let releasedAt = swipe.keysReleasedAt ?? now
            spaceSwipe?.keysReleasedAt = releasedAt
            return now - releasedAt > GestureConstants.scrollKeyReleaseGrace
                ? endSpaceSwipe(lifted: false) : .none
        }
        if cornerTap != nil {
            if stale {
                cornerTap = nil
                return .playPauseTapEnded(toggle: false)
            }
            if !commandHeld || shiftHeld { cornerTap?.stillValid = false }
            return .none
        }
        guard active != nil else { return .none }
        if !commandHeld || stale {
            return endGesture(keepTargetForNextSlide: false)
        }
        return .none
    }

    /// Ends any slide or tap immediately (sleep, trackpad restart, app disabled, quit).
    mutating func reset() -> Action {
        fingerLandings.removeAll()
        carried = nil
        carriedMedia = nil
        firstTap = nil
        if mediaScrub != nil {
            return cancelMediaScrub()
        }
        if spaceSwipe != nil {
            return endSpaceSwipe(lifted: false)
        }
        if cornerTap != nil {
            cornerTap = nil
            return .playPauseTapEnded(toggle: false)
        }
        return active == nil ? .none : endGesture(keepTargetForNextSlide: false)
    }

    // MARK: - Helpers

    private mutating func endGesture(keepTargetForNextSlide: Bool) -> Action {
        guard let gesture = active else { return .none }
        let finalPercent = gesture.targetPercent
        carried = keepTargetForNextSlide ? finalPercent.map { (gesture.kind, $0) } : nil
        active = nil
        return .ended(gesture.kind, final: finalPercent.map { $0 / 100 })
    }

    /// Records what each finger is for, from where it first landed and the keys held then,
    /// and forgets fingers that lifted. Returns the fingers that appeared in this frame.
    private mutating func updateFingerHistory(with frame: TouchFrame, spaceKeysHeld: Bool) -> Set<FingerKey> {
        let present = Set(frame.touches.map { FingerKey(deviceID: frame.deviceID, fingerID: $0.id) })

        // Forget fingers from this trackpad that are no longer touching.
        for key in fingerLandings.keys where key.deviceID == frame.deviceID && !present.contains(key) {
            fingerLandings[key] = nil
        }

        // Decided once, from the first frame the finger appears in. With Command + Shift
        // held it's a space swipe anywhere on the pad; otherwise its area decides.
        var newFingers: Set<FingerKey> = []
        for touch in frame.touches {
            let key = FingerKey(deviceID: frame.deviceID, fingerID: touch.id)
            if fingerLandings[key] == nil {
                fingerLandings[key] = spaceKeysHeld
                    ? .spaceSwipe
                    : Self.area(for: touch).map(Landing.area) ?? .notEligible
                newFingers.insert(key)
            }
        }
        return newFingers
    }
}
