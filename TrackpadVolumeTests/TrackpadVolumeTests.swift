import Foundation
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
        #expect(feed(&engine, frame(finger(0.85, 0.95)), volume: 0.2) == .began(.volume, start: 0.2))
        #expect(feed(&engine, frame(finger(0.85, 0.95)), volume: 0.2) == .none)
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
        #expect(feed(&engine, frame(finger(0.89, 0.9)), volume: 0.05) == .began(.volume, start: 0.05))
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

        // Just outside the bar (too far left, or up in the play/pause corner) doesn't start a slide.
        for (x, y) in [(0.88, 0.4), (0.89, 0.1), (0.95, 0.9)] {
            var outside = GestureEngine()
            #expect(feedBoth(&outside, frame(finger(x, y))) != .began(.brightness, start: 0.5))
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
            case .playPauseTapBegan, .playPauseTapEnded:
                Issue.record("a brightness slide must never trigger play/pause")
            case .spaceSwipeBegan, .switchSpace, .spaceSwipeEnded:
                Issue.record("a brightness slide must never switch spaces")
            case .mediaScrubBegan, .mediaScrubMoved, .mediaScrubEnded:
                Issue.record("a brightness slide must never scrub media")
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
        #expect(engine.process(frame(finger(0.85, 0.9)), commandHeld: true,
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

    // MARK: Areas

    @Test func everyPointBelongsToAtMostOneArea() {
        // The areas share their borders instead of having separate numbers.
        #expect(GestureConstants.zoneMaxX == GestureConstants.rightEdgeMinX)
        #expect(GestureConstants.zoneMinY == GestureConstants.topStripMinY)
        #expect(GestureConstants.brightnessZoneMaxY == GestureConstants.topStripMinY)

        // A fine grid that includes the exact borders 0.5, 0.85 and 0.9.
        for xi in 0...200 {
            for yi in 0...200 {
                let point = finger(Double(xi) / 200, Double(yi) / 200)
                let memberships = [
                    GestureEngine.isInStartZone(point),
                    GestureEngine.area(for: point) == .playPauseCorner,
                    GestureEngine.isInBrightnessStartZone(point),
                    GestureEngine.isInMediaStartZone(point),
                ].filter { $0 }.count
                #expect(memberships <= 1)
            }
        }
    }

    @Test func areasAndTheirBorders() {
        let cases: [(Double, Double, GestureEngine.Area?)] = [
            (0.50, 0.85, .volumeBar),       // bottom-left corner of the volume bar
            (0.4999, 0.95, nil),            // just left of it
            (0.8999, 0.85, .volumeBar),     // right up against the corner
            (0.75, 0.8499, nil),            // just below the volume bar
            (0.90, 0.85, .playPauseCorner),      // the corner's bottom-left point
            (0.90, 1.0, .playPauseCorner),
            (1.0, 0.85, .playPauseCorner),
            (0.90, 0.8499, .brightnessBar), // just below the corner
            (1.0, 0.0, .brightnessBar),
            (0.95, 0.0, .brightnessBar),
            (0.8999, 0.5, nil),             // just left of the brightness bar
        ]
        for (x, y, expected) in cases {
            #expect(GestureEngine.area(for: finger(x, y)) == expected, "(\(x), \(y))")
        }

        // And the engine starts the matching thing for a finger landing on each border.
        var corner = GestureEngine()
        #expect(feedBoth(&corner, frame(finger(0.90, 0.85))) == .playPauseTapBegan)
        var bright = GestureEngine()
        #expect(feedBoth(&bright, frame(finger(0.90, 0.8499))) == .began(.brightness, start: 0.5))
        var vol = GestureEngine()
        #expect(feedBoth(&vol, frame(finger(0.8999, 0.85))) == .began(.volume, start: 0.5))
    }

    /// True if any action is a play/pause corner action.
    private func containsPlayPause(_ actions: [GestureEngine.Action]) -> Bool {
        actions.contains { action in
            switch action {
            case .playPauseTapBegan, .playPauseTapEnded: true
            default: false
            }
        }
    }

    @Test func volumeSlideRunsThroughTheCornerAndStaysVolume() {
        var engine = GestureEngine()
        var actions = [feedBoth(&engine, frame(finger(0.8, 0.9)))]
        #expect(actions[0] == .began(.volume, start: 0.5))
        for x in [0.85, 0.9, 0.95, 1.0] {
            actions.append(feedBoth(&engine, frame(finger(x, 0.95))))
            #expect(engine.activeKind == .volume)
        }
        // 0.2 of the width at the default sensitivity is +10%.
        #expect(actions.last == .setTarget(.volume, 0.6))
        let end = feedBoth(&engine, frame())
        #expect(end == .ended(.volume, final: 0.6))
        #expect(!containsPlayPause(actions + [end]))
    }

    @Test func brightnessSlideRunsThroughTheCornerAndStaysBrightness() {
        var engine = GestureEngine()
        engine.padHeightToWidth = 0.5
        var actions = [feedBoth(&engine, frame(finger(0.95, 0.6)))]
        #expect(actions[0] == .began(.brightness, start: 0.5))
        for y in [0.7, 0.8, 0.9, 1.0] {
            actions.append(feedBoth(&engine, frame(finger(0.95, y))))
            #expect(engine.activeKind == .brightness)
        }
        // 0.4 of the height = 0.2 of the width = +10%.
        #expect(actions.last == .setTarget(.brightness, 0.6))
        let end = feedBoth(&engine, frame())
        #expect(end == .ended(.brightness, final: 0.6))
        #expect(!containsPlayPause(actions + [end]))
    }

    @Test func cornerSlidingIntoVolumeBarDoesNothing() {
        var engine = GestureEngine()
        let noRead: () -> Double? = { Issue.record("nothing must be read"); return 0.5 }
        func step(_ touches: TouchPoint..., at time: Double) -> GestureEngine.Action {
            engine.process(TouchFrame(deviceID: 1, touches: touches), commandHeld: true, now: time,
                           currentVolume: noRead, currentBrightness: noRead)
        }
        #expect(step(finger(0.95, 0.95), at: 0) == .playPauseTapBegan)
        #expect(step(finger(0.85, 0.95), at: 0.05) == .none)
        #expect(step(finger(0.6, 0.95), at: 0.1) == .none)
        #expect(!engine.isActive)
        #expect(step(at: 0.15) == .playPauseTapEnded(toggle: false))
    }

    @Test func cornerSlidingIntoBrightnessBarDoesNothing() {
        var engine = GestureEngine()
        let noRead: () -> Double? = { Issue.record("nothing must be read"); return 0.5 }
        func step(_ touches: TouchPoint..., at time: Double) -> GestureEngine.Action {
            engine.process(TouchFrame(deviceID: 1, touches: touches), commandHeld: true, now: time,
                           currentVolume: noRead, currentBrightness: noRead)
        }
        #expect(step(finger(0.95, 0.95), at: 0) == .playPauseTapBegan)
        #expect(step(finger(0.95, 0.6), at: 0.05) == .none)
        #expect(step(finger(0.95, 0.3), at: 0.1) == .none)
        #expect(!engine.isActive)
        #expect(step(at: 0.15) == .playPauseTapEnded(toggle: false))
    }

    // MARK: Play/pause double tap

    /// Feeds a timed frame for the play/pause-tap tests.
    private func tap(_ engine: inout GestureEngine, _ touches: TouchPoint..., at time: Double,
                     command: Bool = true) -> GestureEngine.Action {
        engine.process(TouchFrame(deviceID: 1, touches: touches), commandHeld: command, now: time,
                       currentVolume: { 0.5 }, currentBrightness: { 0.5 })
    }

    /// A good first tap: lands at `time`, lifts 0.1 s later.
    private func goodFirstTap(_ engine: inout GestureEngine, at time: Double = 0, id: Int = 1) {
        #expect(tap(&engine, finger(0.95, 0.95, id: id), at: time) == .playPauseTapBegan)
        #expect(tap(&engine, at: time + 0.1) == .playPauseTapEnded(toggle: false))
        #expect(engine.isWaitingForSecondTap)
    }

    @Test func singleTapDoesNothing() {
        var engine = GestureEngine()
        goodFirstTap(&engine)
        // No second tap: the chance passes and nothing happens.
        #expect(engine.tick(now: 0.6, commandHeld: true) == .none)
        #expect(!engine.isWaitingForSecondTap)
    }

    @Test func twoGoodTapsTogglePlayPauseOnceOnSecondLift() {
        var engine = GestureEngine()
        goodFirstTap(&engine)
        #expect(tap(&engine, finger(0.96, 0.955, id: 2), at: 0.3) == .playPauseTapBegan)
        #expect(!engine.shouldFreezePointer)   // the corner uses the click guard instead
        // A small wobble is fine.
        #expect(tap(&engine, finger(0.955, 0.95, id: 2), at: 0.35) == .none)
        #expect(tap(&engine, at: 0.4) == .playPauseTapEnded(toggle: true))
        // Never again for the same double tap.
        #expect(tap(&engine, at: 0.41) == .none)
        #expect(engine.tick(now: 0.45, commandHeld: true) == .none)
        #expect(engine.reset() == .none)
        #expect(!engine.isTrackingPlayPauseTap && !engine.isWaitingForSecondTap)
    }

    @Test func tapsTooFarApartDoNothing() {
        var engine = GestureEngine()
        goodFirstTap(&engine)                       // lifts at 0.1
        // Lands 0.45 s after the first lift: it's a new first tap, not a second one.
        #expect(tap(&engine, finger(0.95, 0.95, id: 2), at: 0.55) == .playPauseTapBegan)
        #expect(tap(&engine, at: 0.65) == .playPauseTapEnded(toggle: false))
        #expect(engine.isWaitingForSecondTap)
    }

    @Test func threeQuickTapsToggleOnce() {
        var engine = GestureEngine()
        goodFirstTap(&engine, at: 0, id: 1)
        #expect(tap(&engine, finger(0.95, 0.95, id: 2), at: 0.2) == .playPauseTapBegan)
        #expect(tap(&engine, at: 0.3) == .playPauseTapEnded(toggle: true))
        // The third tap starts counting from zero.
        #expect(tap(&engine, finger(0.95, 0.95, id: 3), at: 0.4) == .playPauseTapBegan)
        #expect(tap(&engine, at: 0.5) == .playPauseTapEnded(toggle: false))
        // A fourth makes a new pair.
        #expect(tap(&engine, finger(0.95, 0.95, id: 4), at: 0.6) == .playPauseTapBegan)
        #expect(tap(&engine, at: 0.7) == .playPauseTapEnded(toggle: true))
    }

    @Test func commandReleasedBetweenTapsResetsCount() {
        var engine = GestureEngine()
        goodFirstTap(&engine)
        #expect(tap(&engine, at: 0.15, command: false) == .none)
        #expect(!engine.isWaitingForSecondTap)
        #expect(tap(&engine, finger(0.95, 0.95, id: 2), at: 0.25) == .playPauseTapBegan)
        #expect(tap(&engine, at: 0.35) == .playPauseTapEnded(toggle: false))

        // Released and pressed again between frames: the watchdog's tick catches it.
        var ticked = GestureEngine()
        goodFirstTap(&ticked)
        #expect(ticked.tick(now: 0.15, commandHeld: false) == .none)
        #expect(tap(&ticked, finger(0.95, 0.95, id: 2), at: 0.25) == .playPauseTapBegan)
        #expect(tap(&ticked, at: 0.35) == .playPauseTapEnded(toggle: false))
    }

    @Test func touchElsewhereBetweenTapsResetsCount() {
        var engine = GestureEngine()
        goodFirstTap(&engine)
        // A finger anywhere else (here, the middle of the pad) in between.
        #expect(tap(&engine, finger(0.4, 0.4, id: 5), at: 0.15) == .none)
        #expect(tap(&engine, at: 0.2) == .none)
        #expect(!engine.isWaitingForSecondTap)
        #expect(tap(&engine, finger(0.95, 0.95, id: 2), at: 0.25) == .playPauseTapBegan)
        #expect(tap(&engine, at: 0.35) == .playPauseTapEnded(toggle: false))
    }

    @Test func tapHeldTooLongDoesNothing() {
        // Second tap held too long.
        var engine = GestureEngine()
        goodFirstTap(&engine)
        #expect(tap(&engine, finger(0.95, 0.95, id: 2), at: 0.2) == .playPauseTapBegan)
        #expect(tap(&engine, finger(0.95, 0.95, id: 2), at: 0.45) == .none)
        #expect(tap(&engine, at: 0.55) == .playPauseTapEnded(toggle: false))

        // First tap held too long: the second can't complete a double tap.
        var first = GestureEngine()
        #expect(tap(&first, finger(0.95, 0.95), at: 0) == .playPauseTapBegan)
        #expect(tap(&first, at: 0.35) == .playPauseTapEnded(toggle: false))
        #expect(tap(&first, finger(0.95, 0.95, id: 2), at: 0.45) == .playPauseTapBegan)
        #expect(tap(&first, at: 0.5) == .playPauseTapEnded(toggle: false))
    }

    @Test func tapThatMovesTooFarDoesNothing() {
        var engine = GestureEngine()
        goodFirstTap(&engine)
        #expect(tap(&engine, finger(0.95, 0.92, id: 2), at: 0.2) == .playPauseTapBegan)
        #expect(tap(&engine, finger(0.95, 0.96, id: 2), at: 0.25) == .none)  // moved 0.04
        // Coming back doesn't make it valid again.
        #expect(tap(&engine, finger(0.95, 0.92, id: 2), at: 0.3) == .none)
        #expect(tap(&engine, at: 0.35) == .playPauseTapEnded(toggle: false))
    }

    @Test func tapWithTwoFingersDoesNothing() {
        // A second finger during the second tap spoils it, even if it lifts first.
        var engine = GestureEngine()
        goodFirstTap(&engine)
        #expect(tap(&engine, finger(0.95, 0.95, id: 2), at: 0.2) == .playPauseTapBegan)
        #expect(tap(&engine, finger(0.95, 0.95, id: 2), finger(0.3, 0.3, id: 3), at: 0.25) == .none)
        #expect(tap(&engine, finger(0.95, 0.95, id: 2), at: 0.28) == .none)
        #expect(tap(&engine, at: 0.3) == .playPauseTapEnded(toggle: false))

        // Two fingers landing together never start a tap.
        var both = GestureEngine()
        #expect(tap(&both, finger(0.95, 0.95), finger(0.3, 0.3, id: 2), at: 0) == .none)
        #expect(tap(&both, at: 0.1) == .none)
        #expect(!both.isTrackingPlayPauseTap)
    }

    @Test func tapWithoutCommandDoesNothing() {
        // No Command when landing: nothing at all, even if Command is pressed before lifting.
        var engine = GestureEngine()
        #expect(tap(&engine, finger(0.95, 0.95), at: 0, command: false) == .none)
        #expect(tap(&engine, finger(0.95, 0.95), at: 0.05) == .none)
        #expect(tap(&engine, at: 0.1) == .none)
        #expect(!engine.isTrackingPlayPauseTap)

        // Command released during the second tap: no toggle.
        var released = GestureEngine()
        goodFirstTap(&released)
        #expect(tap(&released, finger(0.95, 0.95, id: 2), at: 0.2) == .playPauseTapBegan)
        #expect(tap(&released, finger(0.95, 0.95, id: 2), at: 0.25, command: false) == .none)
        #expect(tap(&released, at: 0.3) == .playPauseTapEnded(toggle: false))
    }

    @Test func tapIsDroppedIfTouchDataStops() {
        var engine = GestureEngine()
        goodFirstTap(&engine)
        #expect(tap(&engine, finger(0.95, 0.95, id: 2), at: 0.2) == .playPauseTapBegan)
        #expect(engine.tick(now: 0.4, commandHeld: true) == .none)
        #expect(engine.tick(now: 0.6, commandHeld: true) == .playPauseTapEnded(toggle: false))
        #expect(tap(&engine, at: 0.65) == .none)
    }

    @Test func resetDuringTapNeverToggles() {
        var engine = GestureEngine()
        goodFirstTap(&engine)
        #expect(tap(&engine, finger(0.95, 0.95, id: 2), at: 0.2) == .playPauseTapBegan)
        #expect(engine.reset() == .playPauseTapEnded(toggle: false))
        #expect(tap(&engine, at: 0.25) == .none)
        #expect(!engine.isWaitingForSecondTap)
    }

    // MARK: Switching spaces

    /// Feeds a timed frame with Command + Shift held (unless told otherwise). Volume and
    /// brightness must never be read by a space swipe.
    private func swipe(_ engine: inout GestureEngine, _ touches: TouchPoint..., at time: Double = 0,
                       command: Bool = true, shift: Bool = true, controlOrOption: Bool = false)
        -> GestureEngine.Action {
        engine.process(TouchFrame(deviceID: 1, touches: touches), commandHeld: command,
                       shiftHeld: shift, controlOrOptionHeld: controlOrOption, now: time,
                       currentVolume: { Issue.record("volume read during a space swipe"); return 0.5 },
                       currentBrightness: { Issue.record("brightness read during a space swipe"); return 0.5 })
    }

    @Test func swipeLeftAndRightSwitchSpaces() {
        var left = GestureEngine()
        #expect(swipe(&left, finger(0.5, 0.5)) == .spaceSwipeBegan)
        #expect(left.shouldFreezePointer)
        #expect(swipe(&left, finger(0.44, 0.5)) == .none)
        #expect(swipe(&left, finger(0.37, 0.51)) == .switchSpace(.left))
        #expect(swipe(&left) == .spaceSwipeEnded)
        #expect(!left.shouldFreezePointer)

        // The Sensitivity setting doesn't change the distance.
        var right = GestureEngine()
        right.sensitivity = 2.0
        #expect(swipe(&right, finger(0.5, 0.5)) == .spaceSwipeBegan)
        #expect(swipe(&right, finger(0.6, 0.5)) == .none)
        #expect(swipe(&right, finger(0.63, 0.49)) == .switchSpace(.right))
    }

    @Test func tooShortSwipeDoesNothing() {
        var engine = GestureEngine()
        #expect(swipe(&engine, finger(0.5, 0.5)) == .spaceSwipeBegan)
        #expect(swipe(&engine, finger(0.39, 0.5)) == .none)   // 0.11 of the width
        #expect(swipe(&engine) == .spaceSwipeEnded)
    }

    @Test func mostlyVerticalSwipeGivesUpAndReleasesPointer() {
        var engine = GestureEngine()
        #expect(swipe(&engine, finger(0.5, 0.4)) == .spaceSwipeBegan)
        // 0.1 of the height up is 0.062 of the width; 0.01 sideways.
        #expect(swipe(&engine, finger(0.51, 0.5)) == .spaceSwipeEnded)
        #expect(!engine.shouldFreezePointer)
        // Nothing more until the finger lifts, even a big sideways move.
        #expect(swipe(&engine, finger(0.8, 0.5)) == .none)
        #expect(swipe(&engine) == .none)
    }

    @Test func diagonalSwipeNeedsTwiceAsMuchSideways() {
        var engine = GestureEngine()
        engine.padHeightToWidth = 0.5
        #expect(swipe(&engine, finger(0.5, 0.3)) == .spaceSwipeBegan)
        // 0.13 sideways, 0.16 * 0.5 = 0.08 up: only 1.6 times, so no switch yet.
        #expect(swipe(&engine, finger(0.63, 0.46)) == .none)
        // 0.2 sideways, 0.08 up: 2.5 times.
        #expect(swipe(&engine, finger(0.7, 0.46)) == .switchSpace(.right))
    }

    @Test func swipeStartsAnywhereIncludingEdgesAndCorners() {
        // The four corners, the four edges, and places outside the old middle zone.
        let starts = [(0.0, 0.0), (1.0, 0.0), (0.0, 1.0), (1.0, 1.0),
                      (0.0, 0.5), (1.0, 0.5), (0.5, 0.0), (0.5, 1.0),
                      (0.15, 0.5), (0.85, 0.5), (0.5, 0.15), (0.5, 0.8)]
        for (x, y) in starts {
            var engine = GestureEngine()
            #expect(swipe(&engine, finger(x, y)) == .spaceSwipeBegan, "(\(x), \(y))")
            // Swipe towards the middle: from the right half to the left, and vice versa.
            let towards = x >= 0.5 ? x - 0.14 : x + 0.14
            #expect(swipe(&engine, finger(towards, y)) == .switchSpace(x >= 0.5 ? .left : .right), "(\(x), \(y))")
            #expect(swipe(&engine) == .spaceSwipeEnded)
        }
    }

    @Test func swipeNeedsShiftAndCommandAtLanding() {
        // Command only.
        var noShift = GestureEngine()
        #expect(swipe(&noShift, finger(0.5, 0.5), shift: false) == .none)
        #expect(swipe(&noShift, finger(0.36, 0.5)) == .none)   // Shift pressed afterwards
        #expect(!noShift.isTrackingSpaceSwipe)

        // Shift only.
        var noCommand = GestureEngine()
        #expect(swipe(&noCommand, finger(0.5, 0.5), command: false) == .none)
        #expect(swipe(&noCommand, finger(0.36, 0.5)) == .none)

        // Control or Option as well.
        var extra = GestureEngine()
        #expect(swipe(&extra, finger(0.5, 0.5), controlOrOption: true) == .none)
        #expect(!extra.isTrackingSpaceSwipe)
    }

    @Test func swipeEndsWhenAKeyChanges() {
        for change in 0..<3 {
            var engine = GestureEngine()
            #expect(swipe(&engine, finger(0.5, 0.5)) == .spaceSwipeBegan)
            let action = swipe(&engine, finger(0.36, 0.5), command: change != 0, shift: change != 1,
                               controlOrOption: change == 2)
            #expect(action == .spaceSwipeEnded)
            // Pressing it again doesn't resume.
            #expect(swipe(&engine, finger(0.2, 0.5)) == .none)
        }
        // Between frames, the watchdog's tick catches it.
        var ticked = GestureEngine()
        #expect(swipe(&ticked, finger(0.5, 0.5), at: 0) == .spaceSwipeBegan)
        #expect(ticked.tick(now: 0.05, commandHeld: true, shiftHeld: true) == .none)
        #expect(ticked.tick(now: 0.1, commandHeld: true, shiftHeld: false) == .spaceSwipeEnded)
        // And when touch data stops for 0.3 s.
        var stale = GestureEngine()
        #expect(swipe(&stale, finger(0.5, 0.5), at: 0) == .spaceSwipeBegan)
        #expect(stale.tick(now: 0.35, commandHeld: true, shiftHeld: true) == .spaceSwipeEnded)
    }

    @Test func secondFingerEndsSwipe() {
        var engine = GestureEngine()
        #expect(swipe(&engine, finger(0.5, 0.5)) == .spaceSwipeBegan)
        #expect(swipe(&engine, finger(0.45, 0.5), finger(0.3, 0.3, id: 2)) == .spaceSwipeEnded)
        #expect(swipe(&engine, finger(0.3, 0.5)) == .none)

        var together = GestureEngine()
        #expect(swipe(&together, finger(0.5, 0.5), finger(0.3, 0.3, id: 2)) == .none)
    }

    @Test func oneSpacePerSwipe() {
        var engine = GestureEngine()
        #expect(swipe(&engine, finger(0.6, 0.5)) == .spaceSwipeBegan)
        #expect(swipe(&engine, finger(0.45, 0.5)) == .switchSpace(.left))
        // Keeps going, even back and forth: nothing more, pointer still held.
        for x in [0.3, 0.2, 0.5, 0.75] {
            #expect(swipe(&engine, finger(x, 0.5)) == .none)
        }
        #expect(engine.shouldFreezePointer)
        #expect(swipe(&engine) == .spaceSwipeEnded)

        // Lift and swipe again: another space.
        #expect(swipe(&engine, finger(0.6, 0.5, id: 2)) == .spaceSwipeBegan)
        #expect(swipe(&engine, finger(0.45, 0.5, id: 2)) == .switchSpace(.left))
    }

    @Test func clickGivesUpTheSwipe() {
        var engine = GestureEngine()
        #expect(swipe(&engine, finger(0.5, 0.5)) == .spaceSwipeBegan)
        #expect(engine.cancelSpaceSwipe() == .spaceSwipeEnded)
        #expect(!engine.shouldFreezePointer)
        #expect(swipe(&engine, finger(0.3, 0.5)) == .none)
        #expect(engine.cancelSpaceSwipe() == .none)
    }

    @Test func swipeCrossingOtherAreasOnlySwitchesSpaces() {
        var engine = GestureEngine()
        var actions = [swipe(&engine, finger(0.7, 0.7))]
        // Right, then on through the volume bar, the play/pause corner and the brightness bar.
        for point in [finger(0.75, 0.7), finger(0.85, 0.72), finger(0.8, 0.95), finger(0.95, 0.95),
                      finger(0.95, 0.5), finger(0.97, 0.2)] {
            actions.append(swipe(&engine, point))
        }
        actions.append(swipe(&engine))
        #expect(actions == [.spaceSwipeBegan, .none, .switchSpace(.right), .none, .none, .none, .none,
                            .spaceSwipeEnded])

        // And to the left, into the empty left side of the pad.
        var left = GestureEngine()
        #expect(swipe(&left, finger(0.25, 0.5)) == .spaceSwipeBegan)
        #expect(swipe(&left, finger(0.05, 0.5)) == .switchSpace(.left))
    }

    @Test func noCarryOverBetweenBarsWhenSwitchingWithCommandHeld() {
        var engine = GestureEngine()
        engine.padHeightToWidth = 0.5
        // Volume 50 -> 60, lift (Command held), then the brightness bar.
        #expect(feedBoth(&engine, frame(finger(0.6, 0.9)), volume: 0.5) == .began(.volume, start: 0.5))
        #expect(percent(of: feedBoth(&engine, frame(finger(0.8, 0.9)))) == 60)
        #expect(feedBoth(&engine, frame()) == .ended(.volume, final: 0.6))
        #expect(feedBoth(&engine, frame(finger(0.95, 0.3, id: 2)), brightness: 0.2)
                == .began(.brightness, start: 0.2))
        #expect(brightnessPercent(of: feedBoth(&engine, frame(finger(0.95, 0.5, id: 2)), brightness: 0.2)) == 25)
        #expect(feedBoth(&engine, frame()) == .ended(.brightness, final: 0.25))
        // Back to volume: read fresh, not 60 and not 25.
        #expect(feedBoth(&engine, frame(finger(0.6, 0.9, id: 3)), volume: 0.4) == .began(.volume, start: 0.4))
    }

    // MARK: Keys decide

    @Test func middleOfThePadIsNoAreaAndCommandAloneDoesNothingThere() {
        // The old middle zone is gone: it belongs to no area.
        for (x, y) in [(0.5, 0.5), (0.23, 0.28), (0.74, 0.79)] {
            #expect(GestureEngine.area(for: finger(x, y)) == nil, "(\(x), \(y))")
            var engine = GestureEngine()
            #expect(swipe(&engine, finger(x, y), shift: false) == .none)
            #expect(swipe(&engine, finger(x - 0.2, y), shift: false) == .none)
            #expect(!engine.isTrackingSpaceSwipe && !engine.shouldFreezePointer)
        }
    }

    @Test func swipeMayRunAnywhereAfterLanding() {
        // Lands near the left edge and finishes at the very edge.
        var left = GestureEngine()
        #expect(swipe(&left, finger(0.13, 0.5)) == .spaceSwipeBegan)
        #expect(swipe(&left, finger(0.0, 0.5)) == .switchSpace(.left))
        // Lands near the top and runs right along the volume bar.
        var right = GestureEngine()
        #expect(swipe(&right, finger(0.7, 0.9)) == .spaceSwipeBegan)
        #expect(swipe(&right, finger(0.83, 0.92)) == .switchSpace(.right))
    }
}

// MARK: - Space switch queue

/// Drives a SpaceSwitchQueue the way the app does, with a fake clock and a fake macOS:
/// each switch is reported `slideTime` after it's sent, and a switch sent while a slide is
/// still running is ignored (as measured on a real Mac).
private struct FakeSpaces {
    typealias Direction = GestureEngine.SpaceDirection

    var queue = SpaceSwitchQueue()
    var now = 0.0
    /// Current space index and how many there are.
    var position: Int
    let count: Int
    /// nil makes macOS never report a change (to test the timeout).
    var slideTime: Double? = 0.85
    /// Every switch sent, with its time.
    private(set) var sent: [(direction: Direction, at: Double)] = []
    /// Switches sent while a slide was still running (macOS would ignore them).
    private(set) var ignored = 0
    private var reportAt: Double?
    private var arriving = 0

    init(position: Int = 0, count: Int = 10) {
        self.position = position
        self.count = count
    }

    mutating func swipe(_ direction: Direction) {
        perform(queue.add(direction, now: now))
    }

    /// Lets time pass in 10 ms steps.
    mutating func wait(_ seconds: Double) {
        let end = now + seconds
        while now < end - 1e-9 {
            now += 0.01
            if let at = reportAt, now >= at - 1e-9 {
                reportAt = nil
                position += arriving
                perform(queue.activeSpaceDidChange(now: now))
            }
            perform(queue.tick(now: now))
        }
    }

    /// Someone changed space another way (keyboard, Mission Control...).
    mutating func changedElsewhere() {
        perform(queue.activeSpaceDidChange(now: now))
    }

    private mutating func perform(_ command: SpaceSwitchQueue.Command) {
        guard case .switchNow(let direction) = command else { return }
        sent.append((direction, now))
        if reportAt != nil {
            ignored += 1
            return
        }
        let step = direction == .left ? -1 : 1
        guard (0..<count).contains(position + step) else {
            // First or last space: the app doesn't send anything.
            queue.switchCouldNotStart()
            return
        }
        guard let slideTime else { return }
        arriving = step
        reportAt = now + slideTime
    }
}

struct SpaceSwitchQueueTests {
    @Test func twoQuickSwipesTheSameWayMoveTwoSpaces() {
        var spaces = FakeSpaces(position: 0)
        spaces.swipe(.right)
        spaces.wait(0.2)
        spaces.swipe(.right)            // while the first slide is still running
        spaces.wait(2.0)
        #expect(spaces.position == 2)
        #expect(spaces.sent.map(\.direction) == [.right, .right])
        #expect(spaces.ignored == 0)
        #expect(spaces.queue.isIdle)
    }

    @Test func slowSlidesStillQueueWithoutTimingOut() {
        // The built-in display here reports each change about 1.04 s after the shortcut.
        var spaces = FakeSpaces(position: 0)
        spaces.slideTime = 1.04
        spaces.swipe(.right)
        spaces.swipe(.right)
        spaces.swipe(.right)
        spaces.wait(4.0)
        #expect(spaces.position == 3)
        #expect(spaces.ignored == 0)
    }

    @Test func threeQuickSwipesMoveThreeSpacesOneAfterAnother() {
        var spaces = FakeSpaces(position: 5)
        for _ in 0..<3 {
            spaces.swipe(.left)
            spaces.wait(0.15)
        }
        spaces.wait(3.0)
        #expect(spaces.position == 2)
        #expect(spaces.ignored == 0)
        // Each starts as soon as the previous one is reported, not later.
        let times = spaces.sent.map(\.at)
        for (earlier, later) in zip(times, times.dropFirst()) {
            #expect(abs(later - earlier - 0.85) < 0.011)
        }
    }

    @Test func oppositeSwipeCancelsAWaitingOne() {
        var spaces = FakeSpaces(position: 5)
        spaces.swipe(.left)             // starts now
        spaces.wait(0.1)
        spaces.swipe(.left)             // waits
        spaces.wait(0.1)
        spaces.swipe(.right)            // cancels the waiting left
        #expect(spaces.queue.waiting.isEmpty)
        spaces.wait(2.0)
        // Only the switch that was already happening is made.
        #expect(spaces.position == 4)
        #expect(spaces.sent.map(\.direction) == [.left])

        // With nothing waiting, a right during a left switch is queued and runs afterwards.
        var back = FakeSpaces(position: 5)
        back.swipe(.left)
        back.wait(0.1)
        back.swipe(.right)
        back.wait(2.0)
        #expect(back.position == 5)
        #expect(back.sent.map(\.direction) == [.left, .right])
    }

    @Test func swipeDuringASwitchWaitsForItAndThenRunsAtOnce() {
        var spaces = FakeSpaces(position: 0)
        spaces.swipe(.right)
        spaces.wait(0.5)
        spaces.swipe(.right)
        // Not sent mid-slide...
        #expect(spaces.sent.count == 1)
        #expect(spaces.queue.waiting == [.right])
        spaces.wait(0.4)
        // ...but straight after the first one is reported (at 0.85 s).
        #expect(spaces.sent.count == 2)
        #expect(abs(spaces.sent[1].at - 0.85) < 0.011)
        spaces.wait(1.0)
        #expect(spaces.position == 2)
    }

    @Test func atMostFiveSwitchesWait() {
        var spaces = FakeSpaces(position: 0, count: 20)
        spaces.swipe(.right)            // in progress
        for _ in 0..<8 {
            spaces.swipe(.right)
        }
        #expect(spaces.queue.waiting.count == 5)
        spaces.wait(10)
        #expect(spaces.position == 6)   // 1 in progress + 5 waiting
        #expect(spaces.ignored == 0)
    }

    @Test func switchThatTimesOutClearsTheQueueAndNeverSticks() {
        var spaces = FakeSpaces(position: 0)
        spaces.slideTime = nil          // macOS never reports a change
        spaces.swipe(.right)
        spaces.swipe(.right)
        spaces.swipe(.right)
        spaces.wait(spaces.queue.timeout - 0.05)
        #expect(!spaces.queue.isIdle)
        spaces.wait(0.1)                // past the timeout
        #expect(spaces.queue.isIdle)
        #expect(spaces.sent.count == 1)

        // Carries on normally afterwards.
        spaces.slideTime = 0.85
        spaces.swipe(.right)
        spaces.wait(1.0)
        #expect(spaces.position == 1)
    }

    @Test func lastSpaceClearsTheQueue() {
        var spaces = FakeSpaces(position: 1, count: 3)
        for _ in 0..<4 {
            spaces.swipe(.right)
        }
        spaces.wait(3.0)
        #expect(spaces.position == 2)
        #expect(spaces.queue.isIdle)
    }

    @Test func clearingOnSleepOrTurningOffDropsEverything() {
        // Sleep and turning the app off both call clear().
        var spaces = FakeSpaces(position: 0)
        spaces.swipe(.right)
        spaces.swipe(.right)
        spaces.swipe(.right)
        spaces.queue.clear()
        #expect(spaces.queue.isIdle)
        spaces.wait(2.0)
        // The slide already started finishes, but nothing waiting is sent.
        #expect(spaces.position == 1)
        #expect(spaces.sent.count == 1)
        #expect(spaces.queue.isIdle)

        // A new swipe afterwards works normally.
        spaces.swipe(.right)
        spaces.wait(1.0)
        #expect(spaces.position == 2)
    }

    @Test func changingSpaceAnotherWayClearsWaitingSwitches() {
        var queue = SpaceSwitchQueue()
        queue.settleDelay = 0.1
        #expect(queue.add(.right, now: 0) == .switchNow(.right))
        #expect(queue.add(.right, now: 0.1) == .none)
        #expect(queue.activeSpaceDidChange(now: 0.85) == .none)     // our switch; settling
        #expect(queue.waiting == [.right])
        #expect(queue.activeSpaceDidChange(now: 0.9) == .none)      // someone else's change
        #expect(queue.isIdle)
        #expect(queue.tick(now: 1.0) == .none)
    }
}

// MARK: - Media scrub

struct MediaScrubTests {
    /// A 3:50 song, 1:00 in, playing.
    private let song = MediaTrack(trackID: "song", position: 60, duration: 230, rate: 1)

    private func finger(_ x: Double, _ y: Double, id: Int = 1) -> TouchPoint {
        TouchPoint(id: id, x: x, y: y)
    }

    /// Feeds a frame with Command held (unless told otherwise). Volume and brightness must
    /// never be read during a scrub.
    private func scrub(_ engine: inout GestureEngine, _ touches: TouchPoint..., at time: Double = 0,
                       command: Bool = true, shift: Bool = false, controlOrOption: Bool = false,
                       media: MediaStart? = nil, device: Int = 1) -> GestureEngine.Action {
        let reading = media ?? .seekable(song)
        return engine.process(TouchFrame(deviceID: device, touches: touches), commandHeld: command,
                              shiftHeld: shift, controlOrOptionHeld: controlOrOption, now: time,
                              currentVolume: { Issue.record("volume read during a media scrub"); return 0.5 },
                              currentBrightness: { Issue.record("brightness read during a media scrub"); return 0.5 },
                              currentMedia: { reading })
    }

    private func seekTarget(_ action: GestureEngine.Action) -> Double? {
        if case .mediaScrubEnded(let seek) = action { return seek?.position }
        return nil
    }

    // MARK: Zone

    @Test func zoneAndItsBorders() {
        let cases: [(Double, Double, GestureEngine.Area?)] = [
            (0.0, 0.0, .mediaBar),          // bottom-left corner
            (0.5, 0.15, .mediaBar),         // top border belongs to the media bar
            (0.0, 0.15, .mediaBar),
            (0.8999, 0.0, .mediaBar),       // right up against the brightness bar
            (0.8999, 0.15, .mediaBar),
            (0.90, 0.0, .brightnessBar),    // the brightness bar keeps x >= 0.90
            (0.90, 0.15, .brightnessBar),
            (0.5, 0.1501, nil),             // just above
            (0.1, 0.2, nil),
        ]
        for (x, y, expected) in cases {
            #expect(GestureEngine.area(for: finger(x, y)) == expected, "(\(x), \(y))")
        }
        // Built from the shared border.
        #expect(GestureConstants.mediaZoneMaxX == GestureConstants.rightEdgeMinX)

        // Never overlaps another area.
        for xi in 0...200 {
            for yi in 0...200 {
                let point = finger(Double(xi) / 200, Double(yi) / 200)
                if GestureEngine.isInMediaStartZone(point) {
                    #expect(!GestureEngine.isInStartZone(point))
                    #expect(!GestureEngine.isInBrightnessStartZone(point))
                    #expect(GestureEngine.area(for: point) != .playPauseCorner)
                }
            }
        }
    }

    @Test func startsOnTheBorderButNotJustOutside() {
        var onBorder = GestureEngine()
        #expect(scrub(&onBorder, finger(0.8999, 0.15)) == .mediaScrubBegan(.position(60, duration: 230)))
        var above = GestureEngine()
        #expect(scrub(&above, finger(0.5, 0.16)) == .none)
        #expect(!above.isTrackingMediaScrub)
    }

    @Test func needsCommandWithoutOtherModifiers() {
        var noCommand = GestureEngine()
        #expect(scrub(&noCommand, finger(0.5, 0.1), command: false) == .none)
        // With Shift as well, it's a space swipe instead (never a scrub).
        var shift = GestureEngine()
        #expect(scrub(&shift, finger(0.5, 0.1), shift: true) == .spaceSwipeBegan)
        var control = GestureEngine()
        #expect(scrub(&control, finger(0.5, 0.1), controlOrOption: true) == .none)
        #expect(!shift.isTrackingMediaScrub && !control.isTrackingMediaScrub && !noCommand.isTrackingMediaScrub)
    }

    // MARK: Moving

    @Test func touchingNeverJumps() {
        var engine = GestureEngine()
        #expect(scrub(&engine, finger(0.5, 0.1)) == .mediaScrubBegan(.position(60, duration: 230)))
        // Within the dead zone: nothing moves.
        #expect(scrub(&engine, finger(0.505, 0.1)) == .none)
        #expect(scrub(&engine, finger(0.497, 0.11)) == .none)
        #expect(scrub(&engine) == .mediaScrubEnded(seek: nil))
    }

    @Test func slideRightGoesForwardAndLeftGoesBack() {
        // Media shorter than 10 minutes: a full width covers its whole length (230 s).
        var forward = GestureEngine()
        _ = scrub(&forward, finger(0.5, 0.1))
        #expect(scrub(&forward, finger(0.6, 0.1)) == .mediaScrubMoved(position: 83, duration: 230))
        #expect(seekTarget(scrub(&forward)) == 83)

        var back = GestureEngine()
        _ = scrub(&back, finger(0.5, 0.1))
        #expect(scrub(&back, finger(0.4, 0.1)) == .mediaScrubMoved(position: 37, duration: 230))
        #expect(seekTarget(scrub(&back)) == 37)
    }

    @Test func jumpsOnlyOnceOnLift() {
        var engine = GestureEngine()
        var actions = [scrub(&engine, finger(0.2, 0.05))]
        for x in stride(from: 0.22, through: 0.6, by: 0.02) {
            actions.append(scrub(&engine, finger(x, 0.05)))
        }
        // While sliding, only the pill moves.
        #expect(!actions.contains { if case .mediaScrubEnded = $0 { return true }; return false })
        let lift = scrub(&engine)
        #expect(seekTarget(lift) != nil)
        #expect(scrub(&engine) == .none)
    }

    @Test func longMediaIsCappedAtTenMinutesPerWidth() {
        let movie = MediaTrack(trackID: "movie", position: 600, duration: 7200, rate: 1)
        var engine = GestureEngine()
        #expect(scrub(&engine, finger(0.5, 0.1), media: .seekable(movie))
                == .mediaScrubBegan(.position(600, duration: 7200)))
        // 0.1 of the width = 60 s, not 720 s.
        #expect(scrub(&engine, finger(0.6, 0.1)) == .mediaScrubMoved(position: 660, duration: 7200))
        #expect(seekTarget(scrub(&engine)) == 660)
    }

    @Test func shortMediaUsesItsWholeLength() {
        let clip = MediaTrack(trackID: "clip", position: 10, duration: 30, rate: 1)
        var engine = GestureEngine()
        _ = scrub(&engine, finger(0.5, 0.1), media: .seekable(clip))
        // 0.5 of the width = 15 s.
        #expect(scrub(&engine, finger(1.0, 0.1)) == .mediaScrubMoved(position: 25, duration: 30))
        #expect(seekTarget(scrub(&engine)) == 25)
    }

    @Test func clampsBetweenStartAndOneSecondBeforeTheEnd() {
        var end = GestureEngine()
        _ = scrub(&end, finger(0.2, 0.1))
        // 0.75 of the width would be 60 + 172.5 s: stops 1 second before the end.
        #expect(scrub(&end, finger(0.95, 0.1)) == .mediaScrubMoved(position: 229, duration: 230))
        #expect(scrub(&end, finger(1.0, 0.1)) == .none)
        // Reversing at the limit responds straight away.
        #expect(scrub(&end, finger(0.9, 0.1)) == .mediaScrubMoved(position: 206, duration: 230))
        #expect(scrub(&end, finger(1.0, 0.1)) == .mediaScrubMoved(position: 229, duration: 230))
        #expect(seekTarget(scrub(&end)) == 229)

        var start = GestureEngine()
        _ = scrub(&start, finger(0.5, 0.1))
        #expect(scrub(&start, finger(0.0, 0.1)) == .mediaScrubMoved(position: 0, duration: 230))
        #expect(seekTarget(scrub(&start)) == 0)

        // Starting in the last second shows (and starts from) 1 second before the end.
        let nearEnd = MediaTrack(trackID: "song", position: 229.7, duration: 230, rate: 1)
        var late = GestureEngine()
        #expect(scrub(&late, finger(0.5, 0.1), media: .seekable(nearEnd)) == .mediaScrubBegan(.position(229, duration: 230)))
    }

    @Test func slidingBackToTheStartDoesNotJump() {
        var engine = GestureEngine()
        _ = scrub(&engine, finger(0.5, 0.1))
        _ = scrub(&engine, finger(0.6, 0.1))
        _ = scrub(&engine, finger(0.5, 0.1))
        #expect(scrub(&engine) == .mediaScrubEnded(seek: nil))
    }

    // MARK: Lift and slide again

    @Test func liftAndSlideAgainContinuesWhileCommandHeld() {
        var engine = GestureEngine()
        _ = scrub(&engine, finger(0.5, 0.1), at: 0)
        _ = scrub(&engine, finger(0.6, 0.1), at: 0.5)
        #expect(seekTarget(scrub(&engine, at: 1)) == 83)
        // Two seconds later the app still reports the old position (60), but the new slide
        // starts from the jump plus the 2 s played since.
        #expect(scrub(&engine, finger(0.5, 0.1, id: 2), at: 3) == .mediaScrubBegan(.position(85, duration: 230)))
        _ = scrub(&engine, finger(0.6, 0.1, id: 2), at: 3.2)
        #expect(seekTarget(scrub(&engine, at: 3.5)) == 108)
    }

    @Test func releasingCommandBetweenSlidesReadsThePositionAgain() {
        var engine = GestureEngine()
        _ = scrub(&engine, finger(0.5, 0.1), at: 0)
        _ = scrub(&engine, finger(0.6, 0.1), at: 0.5)
        #expect(seekTarget(scrub(&engine, at: 1)) == 83)
        _ = scrub(&engine, at: 2, command: false)
        let reported = MediaTrack(trackID: "song", position: 90, duration: 230, rate: 1)
        #expect(scrub(&engine, finger(0.5, 0.1, id: 2), at: 3, media: .seekable(reported))
                == .mediaScrubBegan(.position(90, duration: 230)))
    }

    @Test func carriedPositionIsOnlyForTheSameTrack() {
        var engine = GestureEngine()
        _ = scrub(&engine, finger(0.5, 0.1), at: 0)
        _ = scrub(&engine, finger(0.6, 0.1), at: 0.5)
        _ = scrub(&engine, at: 1)
        let other = MediaTrack(trackID: "other", position: 5, duration: 100, rate: 1)
        #expect(scrub(&engine, finger(0.5, 0.1, id: 2), at: 2, media: .seekable(other))
                == .mediaScrubBegan(.position(5, duration: 100)))
    }

    @Test func pausedMediaCarriesWithoutAdvancing() {
        let paused = MediaTrack(trackID: "song", position: 60, duration: 230, rate: 0)
        var engine = GestureEngine()
        _ = scrub(&engine, finger(0.5, 0.1), at: 0, media: .seekable(paused))
        _ = scrub(&engine, finger(0.6, 0.1), at: 0.5, media: .seekable(paused))
        _ = scrub(&engine, at: 1, media: .seekable(paused))
        #expect(scrub(&engine, finger(0.5, 0.1, id: 2), at: 5, media: .seekable(paused))
                == .mediaScrubBegan(.position(83, duration: 230)))
    }

    // MARK: Cancelling

    @Test func releasingCommandCancels() {
        var engine = GestureEngine()
        _ = scrub(&engine, finger(0.5, 0.1))
        _ = scrub(&engine, finger(0.7, 0.1))
        #expect(scrub(&engine, finger(0.7, 0.1), command: false) == .mediaScrubEnded(seek: nil))
        #expect(!engine.shouldFreezePointer)
        // The same finger does nothing more, even with Command again.
        #expect(scrub(&engine, finger(0.8, 0.1)) == .none)
        #expect(scrub(&engine) == .none)
    }

    @Test func releasingCommandWithoutFramesCancels() {
        var engine = GestureEngine()
        _ = scrub(&engine, finger(0.5, 0.1), at: 0)
        _ = scrub(&engine, finger(0.7, 0.1), at: 0.1)
        #expect(engine.tick(now: 0.15, commandHeld: false) == .mediaScrubEnded(seek: nil))
    }

    @Test func secondFingerCancels() {
        var engine = GestureEngine()
        _ = scrub(&engine, finger(0.5, 0.1))
        _ = scrub(&engine, finger(0.7, 0.1))
        #expect(scrub(&engine, finger(0.7, 0.1), finger(0.3, 0.5, id: 2)) == .mediaScrubEnded(seek: nil))
        #expect(scrub(&engine) == .none)
    }

    @Test func touchDataStoppingCancels() {
        var engine = GestureEngine()
        _ = scrub(&engine, finger(0.5, 0.1), at: 0)
        _ = scrub(&engine, finger(0.7, 0.1), at: 0.1)
        #expect(engine.tick(now: 0.3, commandHeld: true) == .none)
        #expect(engine.tick(now: 0.41, commandHeld: true) == .mediaScrubEnded(seek: nil))
        #expect(!engine.shouldFreezePointer)
    }

    @Test func resetCancels() {
        var engine = GestureEngine()
        _ = scrub(&engine, finger(0.5, 0.1))
        _ = scrub(&engine, finger(0.7, 0.1))
        #expect(engine.reset() == .mediaScrubEnded(seek: nil))
    }

    @Test func trackChangeMidSlideCancels() {
        var engine = GestureEngine()
        _ = scrub(&engine, finger(0.5, 0.1))
        _ = scrub(&engine, finger(0.7, 0.1))
        // A report for the same track changes nothing.
        #expect(engine.mediaTrackChanged(to: "song") == .none)
        #expect(engine.isTrackingMediaScrub)
        #expect(engine.mediaTrackChanged(to: "next song") == .mediaScrubEnded(seek: nil))
        #expect(!engine.isTrackingMediaScrub)
        #expect(scrub(&engine, finger(0.8, 0.1)) == .none)
        #expect(scrub(&engine) == .none)

        // Nothing playing any more cancels too.
        var stopped = GestureEngine()
        _ = scrub(&stopped, finger(0.5, 0.1))
        #expect(stopped.mediaTrackChanged(to: nil) == .mediaScrubEnded(seek: nil))
    }

    @Test func trackChangeForgetsTheCarriedPosition() {
        var engine = GestureEngine()
        _ = scrub(&engine, finger(0.5, 0.1), at: 0)
        _ = scrub(&engine, finger(0.6, 0.1), at: 0.5)
        _ = scrub(&engine, at: 1)
        _ = engine.mediaTrackChanged(to: "next song")
        // Back to the same title later: read fresh, not carried.
        #expect(scrub(&engine, finger(0.5, 0.1, id: 2), at: 2) == .mediaScrubBegan(.position(60, duration: 230)))
    }

    // MARK: Nothing to scrub

    @Test func nothingPlayingLiveOrUnavailableChangeNothing() {
        let cases: [(MediaStart, GestureEngine.MediaDisplay)] = [
            (.nothingPlaying, .nothingPlaying),
            (.cantSkip, .cantSkip),
            (.unavailable, .unavailable),
        ]
        for (media, display) in cases {
            var engine = GestureEngine()
            #expect(scrub(&engine, finger(0.5, 0.1), media: media) == .mediaScrubBegan(display))
            // The pointer is held like any gesture, but nothing moves or jumps.
            #expect(engine.shouldFreezePointer)
            #expect(scrub(&engine, finger(0.8, 0.1), media: media) == .none)
            #expect(scrub(&engine, media: media) == .mediaScrubEnded(seek: nil))
        }
    }

    // MARK: Crossing other areas

    @Test func scrubCrossingIntoOtherAreasStaysAScrub() {
        var engine = GestureEngine()
        _ = scrub(&engine, finger(0.6, 0.1))
        // Into the brightness bar, and up into the bottom of the space zone (y 0.30).
        _ = scrub(&engine, finger(0.95, 0.2))
        #expect(engine.isTrackingMediaScrub && !engine.isActive)
        _ = scrub(&engine, finger(0.5, 0.30))
        #expect(engine.isTrackingMediaScrub && !engine.isTrackingSpaceSwipe)
        // Up to y 0.35 is still tracked.
        _ = scrub(&engine, finger(0.7, 0.35))
        #expect(engine.isTrackingMediaScrub)
        #expect(seekTarget(scrub(&engine)) == 83)
    }

    @Test func leavingTheBottomAreaCountsAsLifting() {
        var engine = GestureEngine()
        _ = scrub(&engine, finger(0.5, 0.1))
        _ = scrub(&engine, finger(0.6, 0.3))
        #expect(seekTarget(scrub(&engine, finger(0.6, 0.36))) == 83)
        // And nothing else starts with that finger.
        #expect(scrub(&engine, finger(0.7, 0.9)) == .none)
        #expect(!engine.isActive)
    }

    @Test func otherSlidesNeverScrub() {
        var engine = GestureEngine()
        engine.padHeightToWidth = 0.5
        // A brightness slide down into the bottom strip stays brightness.
        let noMedia: () -> MediaStart = { Issue.record("media read during brightness"); return .unavailable }
        #expect(engine.process(TouchFrame(deviceID: 1, touches: [finger(0.95, 0.5)]), commandHeld: true,
                               currentVolume: { 0.5 }, currentBrightness: { 0.5 }, currentMedia: noMedia)
                == .began(.brightness, start: 0.5))
        _ = engine.process(TouchFrame(deviceID: 1, touches: [finger(0.8, 0.05)]), commandHeld: true,
                           currentVolume: { 0.5 }, currentBrightness: { 0.5 }, currentMedia: noMedia)
        #expect(!engine.isTrackingMediaScrub)

        // Command + Shift on the media bar only switches spaces, never scrubs.
        var swipe = GestureEngine()
        #expect(scrub(&swipe, finger(0.5, 0.1), shift: true) == .spaceSwipeBegan)
        #expect(scrub(&swipe, finger(0.65, 0.1), shift: true) == .switchSpace(.right))
        #expect(!swipe.isTrackingMediaScrub)
    }

    @Test func framesFromAnotherTrackpadAreIgnored() {
        var engine = GestureEngine()
        _ = scrub(&engine, finger(0.5, 0.1))
        #expect(scrub(&engine, device: 2) == .none)
        #expect(engine.isTrackingMediaScrub)
    }

    @Test func pointerFrozenOnlyDuringTheScrub() {
        var engine = GestureEngine()
        #expect(!engine.shouldFreezePointer)
        _ = scrub(&engine, finger(0.5, 0.1))
        #expect(engine.shouldFreezePointer)
        _ = scrub(&engine, finger(0.6, 0.1))
        #expect(engine.shouldFreezePointer)
        _ = scrub(&engine)
        #expect(!engine.shouldFreezePointer)
    }
}

// MARK: - Now playing

struct NowPlayingTests {
    @Test func positionCountsTimeSinceTheReport() {
        var playing = NowPlaying(title: "Song", duration: 230, elapsed: 10, timestamp: 1000,
                                 playbackRate: 1, playing: true)
        #expect(playing.position(atEpoch: 1000) == 10)
        #expect(playing.position(atEpoch: 1005.5) == 15.5)
        // A clock just before the report never moves it backwards.
        #expect(playing.position(atEpoch: 999) == 10)
        // Faster playback.
        playing.playbackRate = 2
        #expect(playing.position(atEpoch: 1005) == 20)
        // Never past the end.
        #expect(playing.position(atEpoch: 2000) == 230)
        // Paused: stays put.
        playing.playing = false
        #expect(playing.position(atEpoch: 1005) == 10)
        // No position at all.
        #expect(NowPlaying(title: "x", duration: 10).position(atEpoch: 0) == nil)
    }

    @Test func readsAStreamLine() throws {
        let line = #"{"type":"data","diff":false,"payload":{"playing":true,"timestampEpochMicros":1798432586076188,"album":"","elapsedTimeMicros":11673749,"playbackRate":1,"supportedCommands":[{"id":0,"name":"Play","enabled":true},{"id":24,"enabled":true,"name":"SeekToPlaybackPosition"}],"bundleIdentifier":"com.google.Chrome","processIdentifier":477,"title":"A video","artist":"someone","durationMicros":989301000,"contentItemIdentifier":"14420361"}}"#
        guard case .update(let parsed?) = NowPlaying.parse(line: Data(line.utf8)) else {
            Issue.record("line not read")
            return
        }
        #expect(parsed.title == "A video")
        #expect(parsed.bundleIdentifier == "com.google.Chrome")
        #expect(parsed.duration == 989.301)
        #expect(abs((parsed.elapsed ?? 0) - 11.673749) < 1e-9)
        #expect(abs((parsed.timestamp ?? 0) - 1798432586.076188) < 1e-6)
        #expect(parsed.playing)
        #expect(parsed.seekCommandEnabled == true)
        #expect(parsed.canSeek)
        let start = parsed.gestureStart(atEpoch: 1798432586.076188 + 2)
        guard case .seekable(let track) = start else {
            Issue.record("should be seekable")
            return
        }
        #expect(abs(track.position - 13.673749) < 1e-6)
        #expect(track.duration == 989.301)
        #expect(track.rate == 1)
        #expect(track.trackID == parsed.trackID)
    }

    @Test func nothingPlayingAndOtherLines() {
        #expect(NowPlaying.parse(line: Data(#"{"type":"data","diff":false,"payload":null}"#.utf8)) == .update(nil))
        #expect(NowPlaying.parse(line: Data(#"{"type":"data","diff":false,"payload":{}}"#.utf8)) == .update(nil))
        #expect(NowPlaying.parse(line: Data(#"{"type":"data","diff":true,"payload":{"title":"x"}}"#.utf8)) == .ignored)
        #expect(NowPlaying.parse(line: Data(#"{"type":"other"}"#.utf8)) == .ignored)
        #expect(NowPlaying.parse(line: Data("not json".utf8)) == .ignored)
    }

    @Test func liveOrUnskippableMediaCantBeScrubbed() {
        // Live: no length.
        let live = NowPlaying(title: "Live", elapsed: 100, timestamp: 0, playing: true)
        #expect(live.gestureStart(atEpoch: 1) == .cantSkip)
        let zeroLength = NowPlaying(title: "Live", duration: 0, elapsed: 100, timestamp: 0, playing: true)
        #expect(zeroLength.gestureStart(atEpoch: 1) == .cantSkip)
        // The app forbids skipping.
        let ad = NowPlaying(title: "Ad", duration: 30, elapsed: 5, timestamp: 0, playing: true, prohibitsSkip: true)
        #expect(ad.gestureStart(atEpoch: 1) == .cantSkip)
        // The app says it can't seek.
        let noSeek = NowPlaying(title: "x", duration: 30, elapsed: 5, timestamp: 0, playing: true,
                                seekCommandEnabled: false)
        #expect(noSeek.gestureStart(atEpoch: 1) == .cantSkip)
        // An app that doesn't list its commands is allowed.
        let unlisted = NowPlaying(title: "x", duration: 30, elapsed: 5, timestamp: 0, playing: true)
        #expect(unlisted.canSeek)
    }

    @Test func seekCommandFromTheList() {
        func payload(_ commands: [[String: Any]]) -> NowPlaying? {
            NowPlaying(payload: ["title": "x", "durationMicros": 1_000_000, "supportedCommands": commands])
        }
        #expect(payload([["id": 24, "enabled": true]])?.seekCommandEnabled == true)
        #expect(payload([["id": 24, "enabled": false]])?.seekCommandEnabled == false)
        #expect(payload([["id": 0, "enabled": true]])?.seekCommandEnabled == false)
    }

    @Test func trackIDChangesWithTheTrack() {
        let a = NowPlaying(bundleIdentifier: "app", title: "One", duration: 200, elapsed: 5)
        var sameTrackLater = a
        sameTrackLater.elapsed = 50
        sameTrackLater.playing = true
        #expect(a.trackID == sameTrackLater.trackID)
        var next = a
        next.title = "Two"
        #expect(a.trackID != next.trackID)
    }

    @Test func timeText() {
        #expect(MediaTimeText.text(position: 84, duration: 230) == "1:24 / 3:50")
        #expect(MediaTimeText.text(position: 3730, duration: 7500) == "1:02:10 / 2:05:00")
        #expect(MediaTimeText.text(position: 300, duration: 7500) == "0:05:00 / 2:05:00")
        #expect(MediaTimeText.text(position: 0.9, duration: 5) == "0:00 / 0:05")
        #expect(MediaTimeText.text(position: 659.99, duration: 3599) == "10:59 / 59:59")
    }

    @Test func lineSplitterHandlesPartialLines() {
        let splitter = LineSplitter()
        #expect(splitter.append(Data("{\"a\":1}\n{\"b\"".utf8)) == [Data("{\"a\":1}".utf8)])
        #expect(splitter.append(Data(":2}\n\n".utf8)) == [Data("{\"b\":2}".utf8)])
        #expect(splitter.append(Data("x".utf8)) == [])
    }
}

// MARK: - Play/pause

struct PlayPauseToggleTests {
    private let playing = NowPlaying(bundleIdentifier: "com.spotify.client", title: "Song", duration: 200,
                                     elapsed: 10, timestamp: 0, playbackRate: 1, playing: true)
    private var paused: NowPlaying {
        var copy = playing
        copy.playing = false
        return copy
    }

    /// Counts how often something is sent (helper command or media key).
    private func sends(_ effects: [PlayPauseToggle.Effect]) -> Int {
        effects.filter { $0 == .sendToHelper || $0 == .pressMediaKey }.count
    }

    @Test func pausesWhatIsPlayingAndShowsWhatHappened() {
        var toggle = PlayPauseToggle()
        #expect(toggle.doubleTap(helperRunning: true, nowPlaying: playing) == [.sendToHelper])
        #expect(toggle.isWaiting)
        #expect(toggle.helperFinished(.sent, now: 1) == [])
        // An unrelated report (still playing) doesn't count as the result.
        #expect(toggle.reported(playing) == [])
        #expect(toggle.reported(paused) == [.show(.paused)])
        #expect(!toggle.isWaiting)
    }

    @Test func playsWhatIsPaused() {
        var toggle = PlayPauseToggle()
        #expect(toggle.doubleTap(helperRunning: true, nowPlaying: paused) == [.sendToHelper])
        #expect(toggle.helperFinished(.sent, now: 1) == [])
        #expect(toggle.reported(playing) == [.show(.playing)])
    }

    @Test func oneToggleForEachDoubleTap() {
        var engine = GestureEngine()
        var toggle = PlayPauseToggle()
        var sent = 0
        func step(_ touches: TouchPoint..., at time: Double) {
            let action = engine.process(TouchFrame(deviceID: 1, touches: touches), commandHeld: true,
                                        now: time, currentVolume: {
                                            Issue.record("the corner must never read or change the volume")
                                            return 0.5
                                        })
            if action == .playPauseTapEnded(toggle: true) {
                sent += sends(toggle.doubleTap(helperRunning: true, nowPlaying: playing))
            }
        }
        // First double tap.
        step(TouchPoint(id: 1, x: 0.95, y: 0.95), at: 0)
        step(at: 0.1)
        step(TouchPoint(id: 2, x: 0.95, y: 0.95), at: 0.2)
        step(at: 0.3)
        #expect(sent == 1)
        _ = toggle.helperFinished(.sent, now: 0.4)
        _ = toggle.reported(paused)
        // A third quick tap is only the first of the next double tap.
        step(TouchPoint(id: 3, x: 0.95, y: 0.95), at: 0.4)
        step(at: 0.5)
        #expect(sent == 1)
        // Its second tap toggles again, once.
        step(TouchPoint(id: 4, x: 0.95, y: 0.95), at: 0.6)
        step(at: 0.7)
        #expect(sent == 2)
    }

    @Test func singleTapSendsNothing() {
        var engine = GestureEngine()
        var actions: [GestureEngine.Action] = []
        actions.append(engine.process(TouchFrame(deviceID: 1, touches: [TouchPoint(id: 1, x: 0.95, y: 0.95)]),
                                      commandHeld: true, now: 0, currentVolume: { 0.5 }))
        actions.append(engine.process(TouchFrame(deviceID: 1, touches: []), commandHeld: true, now: 0.1,
                                      currentVolume: { 0.5 }))
        // Long after the double-tap window.
        _ = engine.tick(now: 2, commandHeld: true)
        #expect(actions == [.playPauseTapBegan, .playPauseTapEnded(toggle: false)])
        #expect(!engine.isWaitingForSecondTap)
    }

    @Test func nothingPlayingSendsNothing() {
        var toggle = PlayPauseToggle()
        let effects = toggle.doubleTap(helperRunning: true, nowPlaying: nil)
        #expect(effects == [.show(.nothingPlaying)])
        #expect(sends(effects) == 0)
        #expect(!toggle.isWaiting)
    }

    @Test func mediaKeyOnlyWhenTheHelperIsUnavailable() {
        // Helper not running: the media key, and the result can't be read.
        var noHelper = PlayPauseToggle()
        #expect(noHelper.doubleTap(helperRunning: false, nowPlaying: nil) == [.pressMediaKey, .show(.unknown)])
        #expect(!noHelper.isWaiting)

        // Helper running: never the media key while the helper works.
        var withHelper = PlayPauseToggle()
        var effects = withHelper.doubleTap(helperRunning: true, nowPlaying: playing)
        effects += withHelper.helperFinished(.sent, now: 1)
        effects += withHelper.reported(paused)
        #expect(!effects.contains(.pressMediaKey))
        #expect(sends(effects) == 1)
    }

    @Test func mediaKeyWhenTheHelperSentNothing() {
        var toggle = PlayPauseToggle()
        var effects = toggle.doubleTap(helperRunning: true, nowPlaying: playing)
        effects += toggle.helperFinished(.notSent, now: 1)
        #expect(effects == [.sendToHelper, .pressMediaKey])
        // The helper still reports what the key did.
        #expect(toggle.reported(paused) == [.show(.paused)])
        // A late duplicate reply never presses the key again.
        #expect(toggle.helperFinished(.notSent, now: 1.1) == [])
    }

    @Test func neverBothForOneDoubleTap() {
        // The state change arrives before the helper finishes: it was sent, so a failing
        // exit afterwards must not press the key as well.
        var toggle = PlayPauseToggle()
        _ = toggle.doubleTap(helperRunning: true, nowPlaying: playing)
        #expect(toggle.reported(paused) == [.show(.paused)])
        #expect(toggle.helperFinished(.notSent, now: 1) == [])

        // A helper that hung and was stopped may have sent it: no key either.
        var hung = PlayPauseToggle()
        _ = hung.doubleTap(helperRunning: true, nowPlaying: playing)
        #expect(hung.helperFinished(.unknown, now: 3) == [])
        #expect(hung.tick(now: 3 + GestureConstants.playPauseConfirmWindow) == [.show(.unknown)])
    }

    @Test func unreadableResultShowsPlayPause() {
        var toggle = PlayPauseToggle()
        _ = toggle.doubleTap(helperRunning: true, nowPlaying: playing)
        // No deadline until the helper has finished.
        #expect(toggle.tick(now: 100) == [])
        #expect(toggle.helperFinished(.sent, now: 1) == [])
        #expect(toggle.tick(now: 1.5) == [])
        #expect(toggle.tick(now: 1 + GestureConstants.playPauseConfirmWindow) == [.show(.unknown)])
        #expect(!toggle.isWaiting)
        // A report after giving up changes nothing.
        #expect(toggle.reported(paused) == [])
    }

    @Test func doubleTapWhileWaitingIsIgnored() {
        var toggle = PlayPauseToggle()
        _ = toggle.doubleTap(helperRunning: true, nowPlaying: playing)
        #expect(toggle.doubleTap(helperRunning: true, nowPlaying: playing) == [])
        #expect(toggle.doubleTap(helperRunning: false, nowPlaying: nil) == [])
    }

    @Test func clearingForgetsTheWaitingToggle() {
        var toggle = PlayPauseToggle()
        _ = toggle.doubleTap(helperRunning: true, nowPlaying: playing)
        toggle.clear()
        #expect(!toggle.isWaiting)
        #expect(toggle.helperFinished(.notSent, now: 1) == [])
        #expect(toggle.reported(paused) == [])
    }

    @Test func usesTheHelpersTogglePlayPauseCommand() {
        // kMRTogglePlayPause in mediaremote-adapter's MediaRemote.h.
        #expect(PlayPauseToggle.toggleCommand == 2)
    }
}

// MARK: - Keys decide: Command + Shift switches spaces anywhere

struct KeysDecideTests {
    private func finger(_ x: Double, _ y: Double, id: Int = 1) -> TouchPoint {
        TouchPoint(id: id, x: x, y: y)
    }

    /// Feeds a frame. With `strict`, reading the volume, brightness or media is an error
    /// (a space swipe must never touch them).
    private func feed(_ engine: inout GestureEngine, _ touches: TouchPoint..., at time: Double = 0,
                      shift: Bool, command: Bool = true, strict: Bool = false) -> GestureEngine.Action {
        engine.process(
            TouchFrame(deviceID: 1, touches: touches), commandHeld: command, shiftHeld: shift, now: time,
            currentVolume: {
                if strict { Issue.record("volume read") }
                return 0.5
            },
            currentBrightness: {
                if strict { Issue.record("brightness read") }
                return 0.5
            },
            currentMedia: {
                if strict { Issue.record("media read") }
                return .seekable(MediaTrack(trackID: "song", position: 60, duration: 230, rate: 1))
            })
    }

    /// True if the action belongs to a gesture other than the space swipe.
    private func isOtherGesture(_ action: GestureEngine.Action) -> Bool {
        switch action {
        case .none, .spaceSwipeBegan, .switchSpace, .spaceSwipeEnded: false
        default: true
        }
    }

    /// One landing spot in each area, and the way to swipe from it.
    private let areas: [(name: String, x: Double, y: Double, towards: Double)] = [
        ("volume bar", 0.7, 0.95, 0.54),
        ("brightness bar", 0.95, 0.5, 0.79),
        ("timeline strip", 0.3, 0.05, 0.46),
        ("play/pause corner", 0.95, 0.95, 0.79),
    ]

    @Test func commandShiftOnEveryAreaOnlySwitchesSpaces() {
        for area in areas {
            var engine = GestureEngine()
            engine.padHeightToWidth = 0.5
            var actions = [feed(&engine, finger(area.x, area.y), shift: true, strict: true)]
            actions.append(feed(&engine, finger(area.towards, area.y), at: 0.1, shift: true, strict: true))
            actions.append(feed(&engine, at: 0.2, shift: true, strict: true))
            let direction: GestureEngine.SpaceDirection = area.towards < area.x ? .left : .right
            #expect(actions == [.spaceSwipeBegan, .switchSpace(direction), .spaceSwipeEnded], "\(area.name)")
            #expect(!actions.contains(where: isOtherGesture), "\(area.name)")
        }
    }

    @Test func commandAloneOnEveryAreaDoesItsNormalJob() {
        var volume = GestureEngine()
        #expect(feed(&volume, finger(0.7, 0.95), shift: false) == .began(.volume, start: 0.5))
        #expect(feed(&volume, finger(0.8, 0.95), shift: false) == .setTarget(.volume, 0.55))

        var brightness = GestureEngine()
        brightness.padHeightToWidth = 0.5
        #expect(feed(&brightness, finger(0.95, 0.3), shift: false) == .began(.brightness, start: 0.5))
        #expect(feed(&brightness, finger(0.95, 0.5), shift: false) == .setTarget(.brightness, 0.55))

        var timeline = GestureEngine()
        #expect(feed(&timeline, finger(0.5, 0.05), shift: false) == .mediaScrubBegan(.position(60, duration: 230)))
        #expect(feed(&timeline, finger(0.6, 0.05), shift: false) == .mediaScrubMoved(position: 83, duration: 230))

        var corner = GestureEngine()
        #expect(feed(&corner, finger(0.95, 0.95), at: 0, shift: false) == .playPauseTapBegan)
        #expect(feed(&corner, at: 0.1, shift: false) == .playPauseTapEnded(toggle: false))
        #expect(feed(&corner, finger(0.95, 0.95, id: 2), at: 0.2, shift: false) == .playPauseTapBegan)
        #expect(feed(&corner, at: 0.3, shift: false) == .playPauseTapEnded(toggle: true))

        // None of them ever starts a space swipe.
        #expect(!volume.isTrackingSpaceSwipe && !brightness.isTrackingSpaceSwipe
                && !timeline.isTrackingSpaceSwipe && !corner.isTrackingSpaceSwipe)
    }

    // MARK: Shift pressed or released partway through

    @Test func shiftDuringAVolumeSlideChangesNothing() {
        var engine = GestureEngine()
        #expect(feed(&engine, finger(0.6, 0.95), shift: false) == .began(.volume, start: 0.5))
        // Shift pressed: the slide carries on.
        #expect(feed(&engine, finger(0.7, 0.95), shift: true) == .setTarget(.volume, 0.55))
        #expect(engine.activeKind == .volume && !engine.isTrackingSpaceSwipe)
        // Released again: still the same slide.
        #expect(feed(&engine, finger(0.8, 0.95), shift: false) == .setTarget(.volume, 0.6))
        #expect(feed(&engine, shift: true) == .ended(.volume, final: 0.6))
    }

    @Test func shiftDuringABrightnessSlideChangesNothing() {
        var engine = GestureEngine()
        engine.padHeightToWidth = 0.5
        #expect(feed(&engine, finger(0.95, 0.3), shift: false) == .began(.brightness, start: 0.5))
        #expect(feed(&engine, finger(0.95, 0.5), shift: true) == .setTarget(.brightness, 0.55))
        // A big sideways move with Shift held is still brightness, never a space switch.
        #expect(feed(&engine, finger(0.78, 0.5), shift: true) == .none)
        #expect(engine.activeKind == .brightness && !engine.isTrackingSpaceSwipe)
        #expect(feed(&engine, finger(0.95, 0.7), shift: false) == .setTarget(.brightness, 0.6))
    }

    @Test func shiftDuringAScrubChangesNothing() {
        var engine = GestureEngine()
        _ = feed(&engine, finger(0.5, 0.05), shift: false)
        #expect(feed(&engine, finger(0.6, 0.05), shift: true) == .mediaScrubMoved(position: 83, duration: 230))
        #expect(engine.isTrackingMediaScrub && !engine.isTrackingSpaceSwipe)
        #expect(feed(&engine, finger(0.7, 0.05), shift: false) == .mediaScrubMoved(position: 106, duration: 230))
        #expect(feed(&engine, shift: true) == .mediaScrubEnded(seek: GestureEngine.MediaSeek(trackID: "song", position: 106)))
    }

    @Test func releasingShiftDuringASwipeNeverStartsAnotherGesture() {
        // Landed on the volume bar with Command + Shift: a space swipe.
        var engine = GestureEngine()
        #expect(feed(&engine, finger(0.7, 0.95), shift: true, strict: true) == .spaceSwipeBegan)
        // Shift released: the swipe ends, and the finger doesn't become a volume slide.
        #expect(feed(&engine, finger(0.72, 0.95), shift: false, strict: true) == .spaceSwipeEnded)
        #expect(feed(&engine, finger(0.85, 0.95), shift: false, strict: true) == .none)
        #expect(!engine.isActive && !engine.isTrackingSpaceSwipe)
        // Pressing Shift again doesn't bring the swipe back.
        #expect(feed(&engine, finger(0.5, 0.95), shift: true, strict: true) == .none)
    }

    @Test func pressingShiftAfterLandingNeverStartsASwipe() {
        // Landed with Command alone in the middle (no area): nothing, even with Shift later.
        var middle = GestureEngine()
        #expect(feed(&middle, finger(0.5, 0.5), shift: false) == .none)
        #expect(feed(&middle, finger(0.3, 0.5), shift: true) == .none)
        #expect(!middle.isTrackingSpaceSwipe)

        // Landed without Command on the volume bar, then Command + Shift: neither volume nor a
        // swipe, because Shift is held and the keys weren't both held at landing.
        var late = GestureEngine()
        #expect(feed(&late, finger(0.7, 0.95), shift: false, command: false) == .none)
        #expect(feed(&late, finger(0.72, 0.95), shift: true, strict: true) == .none)
        #expect(feed(&late, finger(0.5, 0.95), shift: true, strict: true) == .none)
        #expect(!late.isActive && !late.isTrackingSpaceSwipe)
    }

    // MARK: Play/pause corner and Shift

    @Test func doubleTapWithShiftHeldDoesNothing() {
        var engine = GestureEngine()
        var actions: [GestureEngine.Action] = []
        actions.append(feed(&engine, finger(0.95, 0.95), at: 0, shift: true, strict: true))
        actions.append(feed(&engine, at: 0.1, shift: true, strict: true))
        actions.append(feed(&engine, finger(0.95, 0.95, id: 2), at: 0.2, shift: true, strict: true))
        actions.append(feed(&engine, at: 0.3, shift: true, strict: true))
        #expect(!actions.contains(.playPauseTapEnded(toggle: true)))
        #expect(!actions.contains(.playPauseTapBegan))
    }

    @Test func shiftPressedDuringATapSpoilsIt() {
        var engine = GestureEngine()
        // First tap is fine; Shift is pressed while the second finger is down.
        #expect(feed(&engine, finger(0.95, 0.95), at: 0, shift: false) == .playPauseTapBegan)
        #expect(feed(&engine, at: 0.1, shift: false) == .playPauseTapEnded(toggle: false))
        #expect(feed(&engine, finger(0.95, 0.95, id: 2), at: 0.2, shift: false) == .playPauseTapBegan)
        #expect(feed(&engine, finger(0.95, 0.95, id: 2), at: 0.22, shift: true) == .none)
        #expect(feed(&engine, at: 0.3, shift: false) == .playPauseTapEnded(toggle: false))
    }

    @Test func shiftChangingBetweenTheTapsBreaksTheDoubleTap() {
        // Seen on a touch frame between the taps.
        var framed = GestureEngine()
        #expect(feed(&framed, finger(0.95, 0.95), at: 0, shift: false) == .playPauseTapBegan)
        #expect(feed(&framed, at: 0.1, shift: false) == .playPauseTapEnded(toggle: false))
        _ = feed(&framed, at: 0.15, shift: true)
        #expect(feed(&framed, finger(0.95, 0.95, id: 2), at: 0.2, shift: false) == .playPauseTapBegan)
        #expect(feed(&framed, at: 0.3, shift: false) == .playPauseTapEnded(toggle: false))

        // Seen by the watchdog between the taps (no touch frames then).
        var ticked = GestureEngine()
        #expect(feed(&ticked, finger(0.95, 0.95), at: 0, shift: false) == .playPauseTapBegan)
        #expect(feed(&ticked, at: 0.1, shift: false) == .playPauseTapEnded(toggle: false))
        _ = ticked.tick(now: 0.15, commandHeld: true, shiftHeld: true)
        #expect(!ticked.isWaitingForSecondTap)
        #expect(feed(&ticked, finger(0.95, 0.95, id: 2), at: 0.2, shift: false) == .playPauseTapBegan)
        #expect(feed(&ticked, at: 0.3, shift: false) == .playPauseTapEnded(toggle: false))

        // A Command + Shift tap in between (a swipe that didn't move) breaks it too.
        var swiped = GestureEngine()
        _ = feed(&swiped, finger(0.95, 0.95), at: 0, shift: false)
        _ = feed(&swiped, at: 0.1, shift: false)
        #expect(feed(&swiped, finger(0.95, 0.95, id: 2), at: 0.15, shift: true) == .spaceSwipeBegan)
        #expect(feed(&swiped, at: 0.2, shift: true) == .spaceSwipeEnded)
        #expect(feed(&swiped, finger(0.95, 0.95, id: 3), at: 0.25, shift: false) == .playPauseTapBegan)
        #expect(feed(&swiped, at: 0.3, shift: false) == .playPauseTapEnded(toggle: false))
    }
}
