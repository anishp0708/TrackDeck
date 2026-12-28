import Testing
@testable import TrackpadVolume

/// Tests for the pure gesture logic in GestureEngine.
struct GestureEngineTests {
    // MARK: Helpers

    private func finger(_ x: Double, _ y: Double, id: Int = 1) -> TouchPoint {
        TouchPoint(id: id, x: x, y: y)
    }

    private func frame(_ touches: TouchPoint..., device: Int = 1) -> TouchFrame {
        TouchFrame(deviceID: device, touches: touches)
    }

    /// Feeds a frame with Command held (unless told otherwise) and a fixed system volume.
    private func feed(_ engine: inout GestureEngine, _ frame: TouchFrame,
                      command: Bool = true, volume: Double? = 0.5) -> GestureEngine.Action {
        engine.process(frame, commandHeld: command, currentVolume: { volume })
    }

    /// The target in whole percent, if the action sets one.
    private func percent(of action: GestureEngine.Action) -> Int? {
        if case .setTarget(.volume, let value) = action { return Int((value * 100).rounded()) }
        return nil
    }

    // MARK: Starting

    @Test func startsWhenFingerLandsInsideZoneWithCommand() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.75, 0.9))) == .began(.volume, start: 0.5))
        #expect(engine.isActive)
        // 4% of the pad's width at the default sensitivity is 2% of volume.
        #expect(percent(of: feed(&engine, frame(finger(0.79, 0.9)))) == 52)
    }

    @Test func touchingNeverMakesVolumeJump() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.95, 0.95)), volume: 0.2) == .began(.volume, start: 0.2))
        #expect(feed(&engine, frame(finger(0.95, 0.95)), volume: 0.2) == .none)
    }

    @Test func doesNotStartOutsideZone() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.3, 0.9))) == .none)
        #expect(feed(&engine, frame(finger(0.31, 0.9))) == .none)

        var lower = GestureEngine()
        #expect(feed(&lower, frame(finger(0.75, 0.5))) == .none)
        #expect(!lower.isActive)
    }

    @Test func fingerSlidingInFromOutsideDoesNotStart() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.75, 0.5))) == .none)   // lands below the zone
        #expect(feed(&engine, frame(finger(0.75, 0.9))) == .none)   // slides into the zone
        #expect(feed(&engine, frame(finger(0.85, 0.9))) == .none)
        #expect(!engine.isActive)

        // Lifting and landing again inside the zone does start.
        #expect(feed(&engine, frame()) == .none)
        #expect(feed(&engine, frame(finger(0.75, 0.9, id: 2))) == .began(.volume, start: 0.5))
    }

    @Test func doesNotStartWithoutCommand() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.75, 0.9)), command: false) == .none)
        #expect(feed(&engine, frame(finger(0.85, 0.9)), command: false) == .none)
        #expect(!engine.isActive)
    }

    @Test func doesNotStartWithTwoFingers() {
        var engine = GestureEngine()
        let action = feed(&engine, frame(finger(0.7, 0.9, id: 1), finger(0.9, 0.9, id: 2)))
        #expect(action == .none)
        #expect(!engine.isActive)
    }

    @Test func deviceWithoutVolumeControlNeverSetsVolume() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.6, 0.9)), volume: nil) == .began(.volume, start: nil))
        #expect(feed(&engine, frame(finger(0.9, 0.9)), volume: nil) == .none)
        #expect(feed(&engine, frame(), volume: nil) == .ended(.volume, final: nil))
    }

    // MARK: Sensitivity and whole percents

    @Test func fullZoneSwipeChangesVolumeBy25Percent() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.5, 0.9))) == .began(.volume, start: 0.5))
        #expect(percent(of: feed(&engine, frame(finger(1.0, 0.9)))) == 75)
    }

    @Test func slowMovementHitsEverySinglePercent() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.6, 0.9)), volume: 0.4) == .began(.volume, start: 0.4))

        // Creep right by 0.1% of volume per frame for a total of 10%.
        var reached: [Int] = []
        for step in 1...100 {
            let x = 0.6 + Double(step) * 0.002
            if let value = percent(of: feed(&engine, frame(finger(x, 0.9)), volume: 0.4)) {
                reached.append(value)
            }
        }
        #expect(reached == Array(41...50))
    }

    @Test func slowAndFastMovementGiveSameChange() {
        var slow = GestureEngine()
        var fast = GestureEngine()
        _ = feed(&slow, frame(finger(0.6, 0.9)))
        _ = feed(&fast, frame(finger(0.6, 0.9)))

        var slowLast: Int?
        for step in 1...50 {
            if let value = percent(of: feed(&slow, frame(finger(0.6 + Double(step) * 0.004, 0.9)))) {
                slowLast = value
            }
        }
        let fastLast = percent(of: feed(&fast, frame(finger(0.8, 0.9))))
        #expect(slowLast == 60)
        #expect(fastLast == 60)
    }

    @Test func fractionalStartVolumeSettlesOnWholePercent() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.75, 0.9)), volume: 0.625) == .began(.volume, start: 0.625))
        // +1.25% raw: no jump, just the next whole percent.
        #expect(percent(of: feed(&engine, frame(finger(0.775, 0.9)), volume: 0.625)) == 64)
    }

    @Test func ignoresTinyMovementAndJitter() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.75, 0.9))) == .began(.volume, start: 0.5))
        // Resting finger: sub-dead-zone wobble does nothing.
        #expect(feed(&engine, frame(finger(0.755, 0.9))) == .none)
        #expect(feed(&engine, frame(finger(0.745, 0.9))) == .none)

        // Move to 51%, then wobble around the 51/52 boundary (51.5% is x = 0.78).
        #expect(percent(of: feed(&engine, frame(finger(0.77, 0.9)))) == 51)
        for x in [0.781, 0.779, 0.782, 0.778, 0.781] {
            #expect(feed(&engine, frame(finger(x, 0.9))) == .none)
        }
        // A real move still advances.
        #expect(percent(of: feed(&engine, frame(finger(0.785, 0.9)))) == 52)
    }

    @Test func slidingLeftLowersVolume() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.75, 0.9))) == .began(.volume, start: 0.5))
        #expect(percent(of: feed(&engine, frame(finger(0.65, 0.9)))) == 45)
    }

    @Test func clampsAtFullVolumeAndReversesImmediately() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.6, 0.9)), volume: 0.9) == .began(.volume, start: 0.9))
        #expect(percent(of: feed(&engine, frame(finger(1.0, 0.9)), volume: 0.9)) == 100)
        // Moving back left lowers the volume right away, with no dead travel.
        #expect(percent(of: feed(&engine, frame(finger(0.98, 0.9)), volume: 0.9)) == 99)
    }

    @Test func clampsAtZeroVolume() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.9, 0.9)), volume: 0.05) == .began(.volume, start: 0.05))
        #expect(percent(of: feed(&engine, frame(finger(0.5, 0.9)), volume: 0.05)) == 0)
        #expect(feed(&engine, frame(finger(0.5, 0.95)), volume: 0.05) == .none)
    }

    @Test func sensitivitySettingIsUsed() {
        var engine = GestureEngine()
        engine.sensitivity = 1.0
        #expect(feed(&engine, frame(finger(0.5, 0.9))) == .began(.volume, start: 0.5))
        #expect(percent(of: feed(&engine, frame(finger(0.6, 0.9)))) == 60)
    }

    // MARK: Lifting and sliding again

    @Test func liftAndSlideAgainContinuesWhileCommandHeld() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.6, 0.9))) == .began(.volume, start: 0.5))
        #expect(percent(of: feed(&engine, frame(finger(0.8, 0.9)))) == 60)
        #expect(feed(&engine, frame()) == .ended(.volume, final: 0.6))

        // New finger, Command still held: continues from 60% (the system volume isn't re-read).
        #expect(feed(&engine, frame(finger(0.6, 0.9, id: 2)), volume: 0.9) == .began(.volume, start: 0.6))
        #expect(percent(of: feed(&engine, frame(finger(0.7, 0.9, id: 2)), volume: 0.9)) == 65)
    }

    @Test func releasingCommandBetweenSlidesReadsVolumeAgain() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.6, 0.9))) == .began(.volume, start: 0.5))
        #expect(percent(of: feed(&engine, frame(finger(0.8, 0.9)))) == 60)
        #expect(feed(&engine, frame()) == .ended(.volume, final: 0.6))
        #expect(feed(&engine, frame(), command: false) == .none)

        #expect(feed(&engine, frame(finger(0.6, 0.9, id: 2)), volume: 0.3) == .began(.volume, start: 0.3))
    }

    // MARK: Ending

    @Test func liftingFingerEndsGesture() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.75, 0.9))) == .began(.volume, start: 0.5))
        #expect(feed(&engine, frame()) == .ended(.volume, final: 0.5))
        #expect(!engine.isActive)
    }

    @Test func secondFingerEndsGesture() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.75, 0.9))) == .began(.volume, start: 0.5))
        #expect(percent(of: feed(&engine, frame(finger(0.79, 0.9)))) == 52)
        #expect(feed(&engine, frame(finger(0.79, 0.9), finger(0.3, 0.4, id: 2))) == .ended(.volume, final: 0.52))
        #expect(!engine.isActive)

        // After the second finger lifts, the first one must not restart the gesture.
        #expect(feed(&engine, frame(finger(0.79, 0.9))) == .none)
        #expect(!engine.isActive)
    }

    @Test func keepsTrackingWhenDriftingSlightlyDown() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.75, 0.9))) == .began(.volume, start: 0.5))
        #expect(percent(of: feed(&engine, frame(finger(0.79, 0.75)))) == 52)
        #expect(engine.isActive)

        // Too far down ends it.
        #expect(feed(&engine, frame(finger(0.79, 0.65))) == .ended(.volume, final: 0.52))
        #expect(!engine.isActive)
    }

    @Test func releasingCommandMidwayEndsGesture() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.75, 0.9))) == .began(.volume, start: 0.5))
        #expect(percent(of: feed(&engine, frame(finger(0.79, 0.9)))) == 52)
        #expect(feed(&engine, frame(finger(0.80, 0.9)), command: false) == .ended(.volume, final: 0.52))
        // Pressing Command again with the same finger down does not resume.
        #expect(feed(&engine, frame(finger(0.81, 0.9))) == .none)
        #expect(!engine.isActive)
    }

    @Test func framesFromAnotherTrackpadAreIgnoredDuringGesture() {
        var engine = GestureEngine()
        #expect(feed(&engine, frame(finger(0.75, 0.9), device: 1)) == .began(.volume, start: 0.5))
        #expect(feed(&engine, frame(device: 2)) == .none)
        #expect(engine.isActive)
    }

    @Test func resetEndsActiveGesture() {
        var engine = GestureEngine()
        #expect(engine.reset() == .none)
        #expect(feed(&engine, frame(finger(0.75, 0.9))) == .began(.volume, start: 0.5))
        #expect(engine.reset() == .ended(.volume, final: 0.5))
        #expect(!engine.isActive)
    }

    // MARK: Pointer freeze and release

    /// Starts a gesture at time 0 and moves the target to 52%.
    private func startedEngine() -> GestureEngine {
        var engine = GestureEngine()
        _ = engine.process(frame(finger(0.75, 0.9)), commandHeld: true, now: 0) { 0.5 }
        _ = engine.process(frame(finger(0.79, 0.9)), commandHeld: true, now: 0.01) { 0.5 }
        return engine
    }

    @Test func pointerFreezesAsSoonAsGestureStartsBeforeVolumeMoves() {
        var engine = GestureEngine()
        #expect(!engine.shouldFreezePointer)
        #expect(feed(&engine, frame(finger(0.75, 0.9))) == .began(.volume, start: 0.5))
        #expect(engine.shouldFreezePointer)
        // Still inside the dead zone: frozen, no volume change yet.
        #expect(feed(&engine, frame(finger(0.752, 0.9))) == .none)
        #expect(engine.shouldFreezePointer)
    }

    @Test func pointerNotFrozenWithoutValidGesture() {
        var engine = GestureEngine()
        _ = feed(&engine, frame(finger(0.75, 0.9)), command: false)
        #expect(!engine.shouldFreezePointer)
        _ = feed(&engine, frame(finger(0.3, 0.9, id: 2)))
        #expect(!engine.shouldFreezePointer)
    }

    @Test func pointerReleasedWhenFingerLifts() {
        var engine = startedEngine()
        #expect(engine.process(frame(), commandHeld: true, now: 0.02) { 0.5 } == .ended(.volume, final: 0.52))
        #expect(!engine.shouldFreezePointer)
    }

    @Test func pointerReleasedWhenCommandReleasedDuringFrame() {
        var engine = startedEngine()
        let action = engine.process(frame(finger(0.79, 0.9)), commandHeld: false, now: 0.02) { 0.5 }
        #expect(action == .ended(.volume, final: 0.52))
        #expect(!engine.shouldFreezePointer)
    }

    @Test func pointerReleasedWhenCommandReleasedWithoutFrames() {
        var engine = startedEngine()
        #expect(engine.tick(now: 0.05, commandHeld: true) == .none)
        #expect(engine.shouldFreezePointer)
        #expect(engine.tick(now: 0.06, commandHeld: false) == .ended(.volume, final: 0.52))
        #expect(!engine.shouldFreezePointer)
    }

    @Test func pointerReleasedWhenSecondFingerTouches() {
        var engine = startedEngine()
        let action = engine.process(frame(finger(0.79, 0.9), finger(0.2, 0.2, id: 2)),
                                    commandHeld: true, now: 0.02) { 0.5 }
        #expect(action == .ended(.volume, final: 0.52))
        #expect(!engine.shouldFreezePointer)
    }

    @Test func pointerReleasedWhenFingerDriftsTooLow() {
        var engine = startedEngine()
        let action = engine.process(frame(finger(0.79, 0.6)), commandHeld: true, now: 0.02) { 0.5 }
        #expect(action == .ended(.volume, final: 0.52))
        #expect(!engine.shouldFreezePointer)
    }

    @Test func pointerReleasedWhenTouchDataStopsFor300ms() {
        var engine = startedEngine()
        #expect(engine.tick(now: 0.25, commandHeld: true) == .none)
        #expect(engine.shouldFreezePointer)
        #expect(engine.tick(now: 0.32, commandHeld: true) == .ended(.volume, final: 0.52))
        #expect(!engine.shouldFreezePointer)
    }

    @Test func steadyTouchDataKeepsPointerFrozen() {
        var engine = startedEngine()
        var time = 0.01
        for _ in 0..<50 {
            time += 0.01
            _ = engine.process(frame(finger(0.79, 0.9)), commandHeld: true, now: time) { 0.5 }
            #expect(engine.tick(now: time + 0.005, commandHeld: true) == .none)
        }
        #expect(engine.shouldFreezePointer)
    }

    @Test func pointerReleasedWhenTrackingStopsSleepOrQuit() {
        // Tracking restart, sleep, disabling the app and quitting all go through reset().
        var engine = startedEngine()
        #expect(engine.reset() == .ended(.volume, final: 0.52))
        #expect(!engine.shouldFreezePointer)
    }

    @Test func timeoutDoesNotCarryTargetToNextSlide() {
        var engine = startedEngine()
        #expect(engine.tick(now: 1.0, commandHeld: true) == .ended(.volume, final: 0.52))
        // Lift, then land again: the volume is read fresh rather than continuing.
        _ = engine.process(frame(), commandHeld: true, now: 1.01) { 0.3 }
        let action = engine.process(frame(finger(0.75, 0.9, id: 2)), commandHeld: true, now: 1.02) { 0.3 }
        #expect(action == .began(.volume, start: 0.3))
    }

    // MARK: Brightness

    /// Feeds a frame with fixed volume and brightness readings.
    private func feedBoth(_ engine: inout GestureEngine, _ frame: TouchFrame, command: Bool = true,
                          volume: Double? = 0.5, brightness: Double? = 0.5) -> GestureEngine.Action {
        engine.process(frame, commandHeld: command, currentVolume: { volume },
                       currentBrightness: { brightness })
    }

    /// The brightness target in whole percent, if the action sets one.
    private func brightnessPercent(of action: GestureEngine.Action) -> Int? {
        if case .setTarget(.brightness, let value) = action { return Int((value * 100).rounded()) }
        return nil
    }

    @Test func startsInBrightnessZone() {
        var engine = GestureEngine()
        #expect(feedBoth(&engine, frame(finger(0.95, 0.4)), volume: 0.8, brightness: 0.3)
                == .began(.brightness, start: 0.3))
        #expect(engine.activeKind == .brightness)

        // Just outside the strip (too far left, too high, too low) doesn't start anything.
        for (x, y) in [(0.88, 0.4), (0.95, 0.6), (0.95, 0.25)] {
            var outside = GestureEngine()
            #expect(feedBoth(&outside, frame(finger(x, y))) == .none)
            #expect(!outside.isActive)
        }
    }

    @Test func brightnessNeedsCommandAndOneFinger() {
        var engine = GestureEngine()
        #expect(feedBoth(&engine, frame(finger(0.95, 0.4)), command: false) == .none)
        var two = GestureEngine()
        #expect(feedBoth(&two, frame(finger(0.95, 0.4), finger(0.3, 0.3, id: 2))) == .none)
        #expect(!engine.isActive && !two.isActive)
    }

    @Test func slidingUpBrightensAndDownDims() {
        var engine = GestureEngine()
        engine.padHeightToWidth = 0.5
        #expect(feedBoth(&engine, frame(finger(0.95, 0.4))) == .began(.brightness, start: 0.5))
        // 0.08 of the height = 0.04 of the width = 2% at the default sensitivity.
        #expect(brightnessPercent(of: feedBoth(&engine, frame(finger(0.95, 0.48)))) == 52)
        #expect(brightnessPercent(of: feedBoth(&engine, frame(finger(0.95, 0.32)))) == 48)
        // Sideways movement alone does nothing.
        #expect(feedBoth(&engine, frame(finger(0.80, 0.32))) == .none)
    }

    @Test func brightnessNeverGoesBelowOnePercent() {
        var engine = GestureEngine()
        engine.padHeightToWidth = 0.5
        #expect(feedBoth(&engine, frame(finger(0.95, 0.5)), brightness: 0.05) == .began(.brightness, start: 0.05))
        #expect(brightnessPercent(of: feedBoth(&engine, frame(finger(0.95, 0.0)), brightness: 0.05)) == 1)
        #expect(feedBoth(&engine, frame(finger(0.95, 0.0)), brightness: 0.05) == .none)
        // Reversing responds immediately.
        #expect(brightnessPercent(of: feedBoth(&engine, frame(finger(0.95, 0.04)), brightness: 0.05)) == 2)
        #expect(feedBoth(&engine, frame(), brightness: 0.05) == .ended(.brightness, final: 0.02))
    }

    @Test func brightnessStopsAt100Percent() {
        var engine = GestureEngine()
        engine.padHeightToWidth = 0.5
        #expect(feedBoth(&engine, frame(finger(0.95, 0.3)), brightness: 0.95) == .began(.brightness, start: 0.95))
        #expect(brightnessPercent(of: feedBoth(&engine, frame(finger(0.95, 1.0)), brightness: 0.95)) == 100)
        #expect(brightnessPercent(of: feedBoth(&engine, frame(finger(0.95, 0.96)), brightness: 0.95)) == 99)
    }

    @Test func sameFingerDistanceGivesSameChange() {
        // This Mac's pad: 124.8 x 76.8 mm. A 2.5 cm slide is 0.2 of the width, or
        // 0.2 / 0.615 of the height.
        let heightToWidth = 76.8 / 124.8
        for sensitivity in [0.5, 1.0] {
            var volumeEngine = GestureEngine()
            var brightnessEngine = GestureEngine()
            volumeEngine.sensitivity = sensitivity
            brightnessEngine.sensitivity = sensitivity
            brightnessEngine.padHeightToWidth = heightToWidth

            _ = feedBoth(&volumeEngine, frame(finger(0.6, 0.9)), volume: 0.3)
            _ = feedBoth(&brightnessEngine, frame(finger(0.95, 0.3)), brightness: 0.3)
            let volume = percent(of: feedBoth(&volumeEngine, frame(finger(0.8, 0.9)), volume: 0.3))
            let brightness = brightnessPercent(of: feedBoth(
                &brightnessEngine, frame(finger(0.95, 0.3 + 0.2 / heightToWidth)), brightness: 0.3))
            #expect(volume != nil)
            #expect(volume == brightness)
        }
    }

    @Test func brightnessKeepsTrackingAlongTheRightSideOnly() {
        var engine = GestureEngine()
        engine.padHeightToWidth = 0.5
        #expect(feedBoth(&engine, frame(finger(0.95, 0.4))) == .began(.brightness, start: 0.5))
        // Past the strip, at any height, as long as x >= 0.75.
        #expect(brightnessPercent(of: feedBoth(&engine, frame(finger(0.76, 0.12)))) == 43)
        #expect(engine.isActive)
        #expect(feedBoth(&engine, frame(finger(0.70, 0.12))) == .ended(.brightness, final: 0.43))
    }

    @Test func brightnessSlideIntoVolumeZoneNeverChangesVolume() {
        var engine = GestureEngine()
        engine.padHeightToWidth = 0.5
        let readVolume: () -> Double? = {
            Issue.record("volume must not be read during a brightness gesture")
            return 0.5
        }
        var actions: [GestureEngine.Action] = []
        actions.append(engine.process(frame(finger(0.95, 0.5)), commandHeld: true,
                                      currentVolume: readVolume, currentBrightness: { 0.5 }))
        for y in stride(from: 0.52, through: 1.0, by: 0.02) {
            actions.append(engine.process(frame(finger(0.95, y)), commandHeld: true,
                                          currentVolume: readVolume, currentBrightness: { 0.5 }))
        }
        // Sideways inside the volume zone: still brightness, still no volume change.
        actions.append(engine.process(frame(finger(0.80, 1.0)), commandHeld: true,
                                      currentVolume: readVolume, currentBrightness: { 0.5 }))
        #expect(engine.activeKind == .brightness)
        for action in actions {
            switch action {
            case .began(let kind, _), .setTarget(let kind, _), .ended(let kind, _):
                #expect(kind == .brightness)
            case .none:
                break
            }
        }
        // Brightness did go up (by about 12%).
        #expect(actions.contains { action in
            if case .setTarget(.brightness, let value) = action { return value >= 0.6 }
            return false
        })
    }

    @Test func volumeSlideDownIntoBrightnessZoneNeverChangesBrightness() {
        var engine = GestureEngine()
        let readBrightness: () -> Double? = {
            Issue.record("brightness must not be read during a volume gesture")
            return 0.5
        }
        #expect(engine.process(frame(finger(0.95, 0.9)), commandHeld: true,
                               currentVolume: { 0.5 }, currentBrightness: readBrightness)
                == .began(.volume, start: 0.5))
        // Dropping below the volume tracking area ends the volume gesture...
        #expect(engine.process(frame(finger(0.95, 0.6)), commandHeld: true,
                               currentVolume: { 0.5 }, currentBrightness: readBrightness)
                == .ended(.volume, final: 0.5))
        // ...and the same finger can't start brightness, even inside the brightness strip.
        for y in [0.5, 0.4, 0.3] {
            #expect(engine.process(frame(finger(0.95, y)), commandHeld: true,
                                   currentVolume: { 0.5 }, currentBrightness: readBrightness) == .none)
        }
        #expect(!engine.isActive)
    }

    @Test func liftAndSlideAgainContinuesBrightness() {
        var engine = GestureEngine()
        engine.padHeightToWidth = 0.5
        #expect(feedBoth(&engine, frame(finger(0.95, 0.3))) == .began(.brightness, start: 0.5))
        #expect(brightnessPercent(of: feedBoth(&engine, frame(finger(0.95, 0.5)))) == 55)
        #expect(feedBoth(&engine, frame()) == .ended(.brightness, final: 0.55))
        #expect(feedBoth(&engine, frame(finger(0.95, 0.3, id: 2)), brightness: 0.9)
                == .began(.brightness, start: 0.55))
    }

    @Test func carriedValueNeverPassesBetweenVolumeAndBrightness() {
        var engine = GestureEngine()
        // Volume to 60%, lift with Command held.
        #expect(feedBoth(&engine, frame(finger(0.6, 0.9)), volume: 0.5) == .began(.volume, start: 0.5))
        #expect(percent(of: feedBoth(&engine, frame(finger(0.8, 0.9)), volume: 0.5)) == 60)
        #expect(feedBoth(&engine, frame()) == .ended(.volume, final: 0.6))

        // Brightness starts from its own reading, not the carried 60%.
        #expect(feedBoth(&engine, frame(finger(0.95, 0.3, id: 2)), volume: 0.5, brightness: 0.3)
                == .began(.brightness, start: 0.3))
        #expect(feedBoth(&engine, frame(), brightness: 0.3) == .ended(.brightness, final: 0.3))

        // And volume afterwards reads the system volume again rather than reusing either value.
        #expect(feedBoth(&engine, frame(finger(0.6, 0.9, id: 3)), volume: 0.45, brightness: 0.3)
                == .began(.volume, start: 0.45))
        #expect(feedBoth(&engine, frame()) == .ended(.volume, final: 0.45))

        // The same in the other direction: carried brightness never becomes the volume.
        engine.padHeightToWidth = 0.5
        #expect(feedBoth(&engine, frame(finger(0.95, 0.3, id: 4)), brightness: 0.3) == .began(.brightness, start: 0.3))
        #expect(brightnessPercent(of: feedBoth(&engine, frame(finger(0.95, 0.5, id: 4)), brightness: 0.3)) == 35)
        #expect(feedBoth(&engine, frame()) == .ended(.brightness, final: 0.35))
        #expect(feedBoth(&engine, frame(finger(0.6, 0.9, id: 5)), volume: 0.7) == .began(.volume, start: 0.7))
    }

    @Test func brightnessUnavailableChangesNothing() {
        var engine = GestureEngine()
        #expect(feedBoth(&engine, frame(finger(0.95, 0.4)), brightness: nil) == .began(.brightness, start: nil))
        #expect(feedBoth(&engine, frame(finger(0.95, 0.9)), brightness: nil) == .none)
        #expect(feedBoth(&engine, frame(), brightness: nil) == .ended(.brightness, final: nil))
    }
}
