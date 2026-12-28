import Foundation

/// Pure gesture logic: turns touch frames + Command-key state into volume, brightness and
/// mute actions. No system calls, so it is fully unit-testable.
nonisolated struct GestureEngine {
    /// What a slide controls.
    enum Kind: Equatable, Sendable {
        /// Horizontal slide along the volume bar.
        case volume
        /// Vertical slide along the brightness bar.
        case brightness
    }

    /// The three areas a finger can land in. They never overlap.
    enum Area: Equatable, Sendable {
        case volumeBar
        case muteCorner
        case brightnessBar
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
        /// A finger landed in the mute corner with Command held: block clicks and keep the
        /// pointer still until shortly after it lifts.
        case muteTapBegan
        /// That finger lifted (or tracking stopped). `toggle` is true only for a valid tap,
        /// and is reported at most once per touch.
        case muteTapEnded(toggle: Bool)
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

    /// A finger resting in the mute corner, being watched to see if it's a valid tap.
    private struct MuteTap {
        let deviceID: Int
        let fingerID: Int
        let landedAt: Double
        let start: TouchPoint
        /// Cleared for good as soon as any rule is broken.
        var stillValid = true
    }

    /// Identifies one finger on one trackpad.
    private struct FingerKey: Hashable {
        let deviceID: Int
        let fingerID: Int
    }

    /// Where a finger first landed. Decided once, from the first frame it appears in.
    private enum Landing {
        /// Inside this area, and not yet used for a slide or tap.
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
    private var muteTap: MuteTap?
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

    /// True while a finger that landed in the mute corner is still down.
    var isTrackingMuteTap: Bool { muteTap != nil }

    /// The pointer must be frozen exactly while a slide is active, and released otherwise.
    /// (The mute corner keeps the pointer still through PointerLock's click guard instead.)
    var shouldFreezePointer: Bool { active != nil }

    // MARK: - Areas

    /// The area containing this point, if any. The single source of truth for all areas:
    /// x = 0.90 belongs to the right-hand areas and y = 0.85 to the top ones, so a point
    /// can never be in two areas.
    static func area(for point: TouchPoint) -> Area? {
        if point.x >= GestureConstants.rightEdgeMinX {
            return point.y >= GestureConstants.topStripMinY ? .muteCorner : .brightnessBar
        }
        if point.x >= GestureConstants.zoneMinX && point.y >= GestureConstants.zoneMinY {
            return .volumeBar
        }
        return nil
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
        case .muteCorner, nil: nil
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
    ///   - now: current time in seconds (any steady clock), used for timing taps and the
    ///     safety timeout.
    ///   - currentVolume: the system volume; only called when a volume slide starts (and not
    ///     when continuing after lifting the finger). nil means the device has no volume control.
    ///   - currentBrightness: the display brightness; only called when a brightness slide
    ///     starts. nil means there's no brightness control.
    mutating func process(
        _ frame: TouchFrame,
        commandHeld: Bool,
        now: Double = 0,
        currentVolume: () -> Double?,
        currentBrightness: () -> Double? = { nil }
    ) -> Action {
        let newFingers = updateFingerHistory(with: frame)
        if !commandHeld { carried = nil }

        if muteTap != nil {
            return processMuteTap(frame, commandHeld: commandHeld, now: now)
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

        // Nothing in progress: check whether a slide or a mute tap should start.
        guard commandHeld,
              frame.touches.count == 1,
              let finger = frame.touches.first
        else {
            return .none
        }
        let key = FingerKey(deviceID: frame.deviceID, fingerID: finger.id)
        guard case .area(let area)? = fingerLandings[key] else { return .none }

        // Whatever happens next, this finger can't start anything else until it lifts.
        fingerLandings[key] = .notEligible
        lastFrameTime = now

        let kind: Kind
        switch area {
        case .muteCorner:
            // A tap only counts if Command was already held when the finger landed.
            guard newFingers.contains(key) else { return .none }
            muteTap = MuteTap(deviceID: frame.deviceID, fingerID: finger.id, landedAt: now, start: finger)
            return .muteTapBegan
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

    /// Watches the finger in the mute corner until it lifts.
    private mutating func processMuteTap(_ frame: TouchFrame, commandHeld: Bool, now: Double) -> Action {
        guard var tap = muteTap, frame.deviceID == tap.deviceID else { return .none }
        lastFrameTime = now

        let finger = frame.touches.first { $0.id == tap.fingerID }
        let tooLong = now - tap.landedAt > GestureConstants.muteTapMaxDuration

        // Any broken rule spoils the tap for good, even if things look fine again later.
        if !commandHeld || frame.touches.count > 1 || tooLong {
            tap.stillValid = false
        }
        if let finger {
            let moved = hypot(finger.x - tap.start.x, finger.y - tap.start.y)
            if moved >= GestureConstants.muteTapMaxMovement {
                tap.stillValid = false
            }
        }

        guard finger == nil else {
            muteTap = tap
            return .none
        }

        // The finger lifted: toggle once (the tap is cleared, so it can't fire again).
        muteTap = nil
        return .muteTapEnded(toggle: tap.stillValid)
    }

    /// Safety check, called about 20 times a second while a slide or tap is in progress.
    /// Ends a slide if Command was released or touch data stopped arriving; drops a tap
    /// (without toggling) if touch data stopped.
    mutating func tick(now: Double, commandHeld: Bool) -> Action {
        if !commandHeld { carried = nil }
        let stale = now - lastFrameTime > GestureConstants.frameTimeout
        if muteTap != nil {
            if stale {
                muteTap = nil
                return .muteTapEnded(toggle: false)
            }
            if !commandHeld { muteTap?.stillValid = false }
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
        if muteTap != nil {
            muteTap = nil
            return .muteTapEnded(toggle: false)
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

    /// Records where each finger first landed and forgets fingers that lifted.
    /// Returns the fingers that appeared in this frame.
    private mutating func updateFingerHistory(with frame: TouchFrame) -> Set<FingerKey> {
        let present = Set(frame.touches.map { FingerKey(deviceID: frame.deviceID, fingerID: $0.id) })

        // Forget fingers from this trackpad that are no longer touching.
        for key in fingerLandings.keys where key.deviceID == frame.deviceID && !present.contains(key) {
            fingerLandings[key] = nil
        }

        // The area is decided once, from the first frame the finger appears in.
        var newFingers: Set<FingerKey> = []
        for touch in frame.touches {
            let key = FingerKey(deviceID: frame.deviceID, fingerID: touch.id)
            if fingerLandings[key] == nil {
                fingerLandings[key] = Self.area(for: touch).map(Landing.area) ?? .notEligible
                newFingers.insert(key)
            }
        }
        return newFingers
    }
}
