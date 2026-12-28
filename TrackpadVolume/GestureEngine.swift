import Foundation

/// Pure gesture logic: turns touch frames + Command-key state into volume or brightness
/// actions. No system calls, so it is fully unit-testable.
nonisolated struct GestureEngine {
    /// What a gesture controls.
    enum Kind: Equatable, Sendable {
        /// Horizontal slide along the top-right strip.
        case volume
        /// Vertical slide along the right edge.
        case brightness
    }

    /// What the caller should do after a frame. Values are 0...1.
    enum Action: Equatable {
        /// Nothing to do.
        case none
        /// A gesture just started (caller should freeze the pointer and show the widget).
        /// `start` is nil when there's nothing to control (no volume or brightness control).
        case began(Kind, start: Double?)
        /// Move the value toward this target (always a whole percent).
        case setTarget(Kind, Double)
        /// The gesture ended (caller must release the pointer and land on `final`).
        case ended(Kind, final: Double?)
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

    /// Identifies one finger on one trackpad.
    private struct FingerKey: Hashable {
        let deviceID: Int
        let fingerID: Int
    }

    /// Where a finger first landed.
    private enum Landing {
        /// Inside a start zone, and not yet used for a gesture.
        case startZone(Kind)
        /// Outside both zones, or already used: can't start a gesture.
        case notEligible
    }

    /// Change per unit of finger travel, measured in trackpad widths
    /// (see GestureConstants.defaultSensitivity).
    var sensitivity: Double = GestureConstants.defaultSensitivity
    /// The trackpad's height divided by its width. Vertical travel is multiplied by this, so
    /// the same physical finger distance gives the same change in both directions.
    var padHeightToWidth: Double = GestureConstants.defaultPadHeightToWidth

    private var active: ActiveGesture?
    /// Every finger currently down, and where it first landed.
    private var fingerLandings: [FingerKey: Landing] = [:]
    /// Target (percent) carried over to the next slide while Command stays held, so you can
    /// lift your finger and slide again to keep going. Only used by a gesture of the same kind.
    private var carried: (kind: Kind, percent: Double)?
    /// Time of the last frame from the active trackpad (for the safety timeout).
    private var lastFrameTime: Double = 0

    var isActive: Bool { active != nil }

    /// What the active gesture controls, if any.
    var activeKind: Kind? { active?.kind }

    /// The pointer must be frozen exactly while a gesture is active, and released otherwise.
    var shouldFreezePointer: Bool { active != nil }

    // MARK: - Zone tests

    /// Volume start zone.
    static func isInStartZone(_ point: TouchPoint) -> Bool {
        point.x >= GestureConstants.zoneMinX && point.x <= GestureConstants.zoneMaxX
            && point.y >= GestureConstants.zoneMinY && point.y <= GestureConstants.zoneMaxY
    }

    static func isInBrightnessStartZone(_ point: TouchPoint) -> Bool {
        point.x >= GestureConstants.brightnessZoneMinX && point.x <= GestureConstants.brightnessZoneMaxX
            && point.y >= GestureConstants.brightnessZoneMinY && point.y <= GestureConstants.brightnessZoneMaxY
    }

    /// Which gesture a finger landing here would start, if any. The zones don't overlap.
    static func startZone(for point: TouchPoint) -> Kind? {
        if isInStartZone(point) { return .volume }
        if isInBrightnessStartZone(point) { return .brightness }
        return nil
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

    /// Finger position along the gesture's axis, in trackpad widths.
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
    ///   - now: current time in seconds (any steady clock), used for the safety timeout.
    ///   - currentVolume: the system volume; only called when a volume gesture starts (and not
    ///     when continuing after lifting the finger). nil means the device has no volume control.
    ///   - currentBrightness: the display brightness; only called when a brightness gesture
    ///     starts. nil means there's no brightness control.
    mutating func process(
        _ frame: TouchFrame,
        commandHeld: Bool,
        now: Double = 0,
        currentVolume: () -> Double?,
        currentBrightness: () -> Double? = { nil }
    ) -> Action {
        updateFingerHistory(with: frame)
        if !commandHeld { carried = nil }

        if var gesture = active {
            // Frames from a different trackpad don't affect a gesture in progress.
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

        // Not active: check whether a gesture should start.
        guard commandHeld,
              frame.touches.count == 1,
              let finger = frame.touches.first,
              case .startZone(let kind)? = fingerLandings[FingerKey(deviceID: frame.deviceID, fingerID: finger.id)],
              Self.startZone(for: finger) == kind
        else {
            return .none
        }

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
        // A finger can only start one gesture; it must lift before starting another.
        fingerLandings[FingerKey(deviceID: frame.deviceID, fingerID: finger.id)] = .notEligible
        lastFrameTime = now
        return .began(kind, start: startPercent.map { $0 / 100 })
    }

    /// Safety check, called about 20 times a second while a gesture is active.
    /// Ends the gesture if Command was released or touch data stopped arriving.
    mutating func tick(now: Double, commandHeld: Bool) -> Action {
        if !commandHeld { carried = nil }
        guard active != nil else { return .none }
        if !commandHeld || now - lastFrameTime > GestureConstants.frameTimeout {
            return endGesture(keepTargetForNextSlide: false)
        }
        return .none
    }

    /// Ends any gesture immediately (sleep, trackpad restart, app disabled, quit).
    mutating func reset() -> Action {
        fingerLandings.removeAll()
        carried = nil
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
    private mutating func updateFingerHistory(with frame: TouchFrame) {
        let present = Set(frame.touches.map { FingerKey(deviceID: frame.deviceID, fingerID: $0.id) })

        // Forget fingers from this trackpad that are no longer touching.
        for key in fingerLandings.keys where key.deviceID == frame.deviceID && !present.contains(key) {
            fingerLandings[key] = nil
        }

        // New fingers are eligible only if they landed inside a start zone.
        for touch in frame.touches {
            let key = FingerKey(deviceID: frame.deviceID, fingerID: touch.id)
            if fingerLandings[key] == nil {
                fingerLandings[key] = Self.startZone(for: touch).map(Landing.startZone) ?? .notEligible
            }
        }
    }
}
