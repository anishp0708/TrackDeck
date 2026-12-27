import Foundation

/// Pure gesture logic: turns touch frames + Command-key state into volume actions.
/// No system calls, so it is fully unit-testable.
nonisolated struct GestureEngine {
    /// What the caller should do after a frame.
    enum Action: Equatable {
        /// Nothing to do.
        case none
        /// A gesture just started (caller should freeze the pointer and show the widget).
        /// `startVolume` is nil when the device has no volume control.
        case began(startVolume: Double?)
        /// Move the volume toward this target (0...1, always a whole percent).
        case setTarget(Double)
        /// The gesture ended (caller must release the pointer and land on `finalVolume`).
        case ended(finalVolume: Double?)
    }

    /// The slide currently in progress.
    private struct ActiveGesture {
        let deviceID: Int
        let fingerID: Int
        /// Finger x and volume (in percent) that horizontal movement is measured from.
        var anchorX: Double
        var anchorPercent: Double
        /// Current target in percent; nil when the device has no volume control.
        var targetPercent: Double?
        var passedDeadZone = false
    }

    /// Identifies one finger on one trackpad.
    private struct FingerKey: Hashable {
        let deviceID: Int
        let fingerID: Int
    }

    /// Volume change per unit of trackpad width (see GestureConstants.defaultSensitivity).
    var sensitivity: Double = GestureConstants.defaultSensitivity

    private var active: ActiveGesture?
    /// For every finger currently down: true if it first landed inside the zone and has not
    /// yet been used for (or disqualified from) a gesture.
    private var eligibleFingers: [FingerKey: Bool] = [:]
    /// Target (percent) carried over to the next slide while Command stays held, so you can
    /// lift your finger and slide again to keep going.
    private var carriedPercent: Double?
    /// Time of the last frame from the active trackpad (for the safety timeout).
    private var lastFrameTime: Double = 0

    var isActive: Bool { active != nil }

    /// The pointer must be frozen exactly while a gesture is active, and released otherwise.
    var shouldFreezePointer: Bool { active != nil }

    // MARK: - Zone tests

    static func isInStartZone(_ point: TouchPoint) -> Bool {
        point.x >= GestureConstants.zoneMinX && point.x <= GestureConstants.zoneMaxX
            && point.y >= GestureConstants.zoneMinY && point.y <= GestureConstants.zoneMaxY
    }

    static func isInTrackingZone(_ point: TouchPoint) -> Bool {
        point.y >= GestureConstants.trackingMinY
    }

    // MARK: - Frame processing

    /// Processes one touch frame.
    /// - Parameters:
    ///   - frame: fingers currently touching one trackpad.
    ///   - commandHeld: live state of the Command key.
    ///   - now: current time in seconds (any steady clock), used for the safety timeout.
    ///   - currentVolume: the system volume; only called when a gesture starts (and not at all
    ///     when continuing after lifting the finger). nil means the device has no volume control.
    mutating func process(
        _ frame: TouchFrame,
        commandHeld: Bool,
        now: Double = 0,
        currentVolume: () -> Double?
    ) -> Action {
        updateFingerHistory(with: frame)
        if !commandHeld { carriedPercent = nil }

        if var gesture = active {
            // Frames from a different trackpad don't affect a gesture in progress.
            guard frame.deviceID == gesture.deviceID else { return .none }
            lastFrameTime = now

            guard commandHeld,
                  frame.touches.count == 1,
                  let finger = frame.touches.first,
                  finger.id == gesture.fingerID,
                  Self.isInTrackingZone(finger)
            else {
                return endGesture(keepTargetForNextSlide: commandHeld)
            }

            guard let target = gesture.targetPercent else { return .none }

            let x = finger.x
            if !gesture.passedDeadZone {
                guard abs(x - gesture.anchorX) >= GestureConstants.deadZone else { return .none }
                gesture.passedDeadZone = true
            }

            // Absolute mapping from finger travel to volume: no acceleration, so the same
            // distance always gives the same change regardless of speed.
            var raw = gesture.anchorPercent + (x - gesture.anchorX) * sensitivity * 100
            // At the limits, move the anchor so reversing direction responds immediately.
            if raw > 100 {
                gesture.anchorX = x
                gesture.anchorPercent = 100
                raw = 100
            } else if raw < 0 {
                gesture.anchorX = x
                gesture.anchorPercent = 0
                raw = 0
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
            return newTarget == target ? .none : .setTarget(newTarget / 100)
        }

        // Not active: check whether a gesture should start.
        guard commandHeld,
              frame.touches.count == 1,
              let finger = frame.touches.first,
              Self.isInStartZone(finger),
              eligibleFingers[FingerKey(deviceID: frame.deviceID, fingerID: finger.id)] == true
        else {
            return .none
        }

        // Continue from the previous slide if Command was held throughout; otherwise read
        // the system volume once, now.
        let startPercent = carriedPercent ?? currentVolume().map { min(max($0, 0), 1) * 100 }
        carriedPercent = nil

        active = ActiveGesture(deviceID: frame.deviceID, fingerID: finger.id,
                               anchorX: finger.x, anchorPercent: startPercent ?? 0,
                               targetPercent: startPercent)
        // A finger can only start one gesture; it must lift before starting another.
        eligibleFingers[FingerKey(deviceID: frame.deviceID, fingerID: finger.id)] = false
        lastFrameTime = now
        return .began(startVolume: startPercent.map { $0 / 100 })
    }

    /// Safety check, called about 10 times a second while a gesture is active.
    /// Ends the gesture if Command was released or touch data stopped arriving.
    mutating func tick(now: Double, commandHeld: Bool) -> Action {
        if !commandHeld { carriedPercent = nil }
        guard active != nil else { return .none }
        if !commandHeld || now - lastFrameTime > GestureConstants.frameTimeout {
            return endGesture(keepTargetForNextSlide: false)
        }
        return .none
    }

    /// Ends any gesture immediately (sleep, trackpad restart, app disabled, quit).
    mutating func reset() -> Action {
        eligibleFingers.removeAll()
        carriedPercent = nil
        return active == nil ? .none : endGesture(keepTargetForNextSlide: false)
    }

    // MARK: - Helpers

    private mutating func endGesture(keepTargetForNextSlide: Bool) -> Action {
        let finalPercent = active?.targetPercent
        carriedPercent = keepTargetForNextSlide ? finalPercent : nil
        active = nil
        return .ended(finalVolume: finalPercent.map { $0 / 100 })
    }

    /// Records where each finger first landed and forgets fingers that lifted.
    private mutating func updateFingerHistory(with frame: TouchFrame) {
        let present = Set(frame.touches.map { FingerKey(deviceID: frame.deviceID, fingerID: $0.id) })

        // Forget fingers from this trackpad that are no longer touching.
        for key in eligibleFingers.keys where key.deviceID == frame.deviceID && !present.contains(key) {
            eligibleFingers[key] = nil
        }

        // New fingers are eligible only if they landed inside the zone.
        for touch in frame.touches {
            let key = FingerKey(deviceID: frame.deviceID, fingerID: touch.id)
            if eligibleFingers[key] == nil {
                eligibleFingers[key] = Self.isInStartZone(touch)
            }
        }
    }
}
