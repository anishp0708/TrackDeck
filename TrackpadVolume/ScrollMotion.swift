import Foundation

/// What a Command + Shift touch turns into. Decided once per touch, from how the finger
/// first moves. Pure logic with no system calls, so it can be tested.
nonisolated enum CommandShiftChoice: Equatable, Sendable {
    /// Not moved far enough yet, or too close to diagonal.
    case undecided
    /// Mostly up and down.
    case scroll
    /// Mostly sideways.
    case spaceSwipe

    /// Compares sideways and up-and-down travel in the same units (trackpad widths).
    /// Nothing is decided until the finger has moved `scrollDecideDistance`; then one
    /// direction must be at least `scrollDecideRatio` times the other.
    static func choose(from start: TouchPoint, to point: TouchPoint,
                       padHeightToWidth: Double) -> CommandShiftChoice {
        let sideways = point.x - start.x
        let upDown = (point.y - start.y) * padHeightToWidth
        guard hypot(sideways, upDown) >= GestureConstants.scrollDecideDistance else { return .undecided }
        let ratio = GestureConstants.scrollDecideRatio
        if abs(upDown) >= ratio * abs(sideways) { return .scroll }
        if abs(sideways) >= ratio * abs(upDown) { return .spaceSwipe }
        return .undecided
    }
}

/// Turns one scrolling finger into a smooth stream of whole-pixel scroll events, one per
/// screen refresh, followed by a glide after a quick lift. Pure logic with no system calls,
/// so it can be tested with made-up finger data and frame times.
///
/// The steps, in order:
/// 1. Jitter filter: the finger's position only moves once the finger has moved more than
///    `scrollJitter` from it, so a resting finger keeps the page completely still, while
///    slow, steady movement passes through evenly.
/// 2. Acceleration and ease-in: a slow finger moves the page 1:1, a fast one further (see
///    `accelerationGain`); for the first `scrollEaseInDuration`, only part of the movement
///    counts, rising smoothly to all of it, so the page starts gently.
/// 3. The finger's path is replayed `inputDelay` behind real time, interpolating between
///    touch frames, so each screen frame gets an exact, evenly spaced position even
///    though touch frames don't arrive in time with the screen.
/// 4. Light smoothing toward that position, worked out from the elapsed time rather than
///    the number of frames, so 60 Hz and 120 Hz screens give the same motion.
/// 5. Scroll events carry whole pixels: the leftover fraction is kept and added to the
///    next frame, never dropped.
/// 6. After a quick lift, the path carries on at the speed the finger had over the last
///    `scrollVelocityWindow`, slowing down gradually, so the glide starts at exactly the
///    speed the page was moving.
nonisolated struct ScrollMotion {
    struct Settings: Equatable, Sendable {
        /// Scroll distance (pixels) for one trackpad width of finger travel.
        var pixelsPerWidth: Double = GestureConstants.scrollPixelsPerWidth
        /// System Settings › Trackpad › Natural scrolling.
        var naturalScrolling = true
        var padHeightToWidth: Double = GestureConstants.defaultPadHeightToWidth
        var accelerationStartSpeed: Double = GestureConstants.scrollAccelerationStartSpeed
        var accelerationFullSpeed: Double = GestureConstants.scrollAccelerationFullSpeed
        /// 1 turns acceleration off.
        var accelerationMaxGain: Double = GestureConstants.scrollAccelerationMaxGain
        var accelerationSmoothingTime: Double = GestureConstants.scrollAccelerationSmoothingTime
        /// How far behind real time the finger's path is replayed (seconds).
        var inputDelay: Double = GestureConstants.scrollInputDelayMax
        var smoothingTime: Double = GestureConstants.scrollSmoothingTime
        var jitter: Double = GestureConstants.scrollJitter
        var easeInDuration: Double = GestureConstants.scrollEaseInDuration
        var velocityWindow: Double = GestureConstants.scrollVelocityWindow
        var glideDecayTime: Double = GestureConstants.scrollGlideDecayTime
        var glideMinFingerSpeed: Double = GestureConstants.scrollGlideMinFingerSpeed
        var glideStopSpeed: Double = GestureConstants.scrollGlideStopSpeed
        var glideMaxSpeed: Double = GestureConstants.scrollGlideMaxSpeed
        var settleDistance: Double = GestureConstants.scrollSettleDistance
        var staleTimeout: Double = GestureConstants.frameTimeout
    }

    /// Scroll phase of an event, as a real trackpad reports it.
    enum Phase: Equatable, Sendable {
        case began, changed, ended
        case momentumBegan, momentumChanged, momentumEnded
    }

    /// One scroll event. `pixels` is the vertical scroll-wheel amount: positive scrolls
    /// toward the top of the page (the content moves down).
    struct Event: Equatable, Sendable {
        var phase: Phase
        var pixels: Int
    }

    enum Stage: Equatable, Sendable {
        /// The finger is down and being followed.
        case following
        /// The finger lifted slowly: finish the last bit of movement, then end.
        case settling
        /// The finger lifted while moving: gliding.
        case gliding
        /// Done; nothing more is sent.
        case finished
    }

    private struct Sample {
        let time: Double
        /// Scroll position in pixels (after the jitter filter and ease-in).
        let position: Double
    }

    private struct Glide {
        /// Path time the glide starts at (the last finger sample).
        let start: Double
        /// Starting speed in pixels per second.
        let velocity: Double
        /// How long until it's slow enough to stop (seconds).
        let duration: Double
    }

    let settings: Settings
    /// When the scroll was decided; finger data from before this is ignored.
    let anchorTime: Double
    private let anchorWidths: Double
    private var filteredWidths: Double
    private var previousWidths: Double
    private var previousTime: Double
    private var lastInputTime: Double
    /// The finger's speed (trackpad widths per second, after the jitter filter), smoothed.
    private var fingerSpeed = 0.0
    private var easedPixels = 0.0
    private var samples: [Sample]
    private var glide: Glide?
    private(set) var stage: Stage = .following

    private var lastFrameTime: Double
    private var previousTarget = 0.0
    /// Smoothed position in pixels (with its fraction); exposed for tests.
    private(set) var renderedPosition = 0.0
    /// Whole pixels sent so far.
    private(set) var sentPixels = 0
    private var began = false
    private var endedSent = false
    private var endPending = false
    private var momentumStarted = false

    /// Starts following from where the finger is now (`anchorY`, 0...1 up the pad), so the
    /// page never jumps when scrolling is decided.
    init(settings: Settings, anchorY: Double, anchorTime: Double) {
        self.settings = settings
        self.anchorTime = anchorTime
        anchorWidths = anchorY * settings.padHeightToWidth
        filteredWidths = anchorWidths
        previousWidths = anchorWidths
        previousTime = anchorTime
        lastInputTime = anchorTime
        samples = [Sample(time: anchorTime, position: 0)]
        // The first screen frame measures from the moment the path reaches the anchor.
        lastFrameTime = anchorTime + settings.inputDelay
    }

    var isFinished: Bool { stage == .finished }

    /// Where the finger's path has got to (pixels, after the jitter filter and ease-in).
    var fingerPathPosition: Double { samples.last?.position ?? 0 }

    /// Natural scrolling: the content follows the finger (finger up moves the content up).
    private var directionSign: Double { settings.naturalScrolling ? -1 : 1 }

    // MARK: - Finger input

    /// Handles one touch frame from any trackpad. Returns events to send at once (only
    /// when it stops).
    mutating func handle(_ frame: TouchFrame, deviceID: Int, fingerID: Int) -> [Event] {
        switch stage {
        case .following:
            guard frame.deviceID == deviceID, frame.time > anchorTime else { return [] }
            if let finger = frame.touches.first(where: { $0.id == fingerID }) {
                // A second finger stops the scroll (no glide).
                guard frame.touches.count == 1 else { return stop() }
                addSample(y: finger.y, time: frame.time)
            } else if frame.touches.isEmpty {
                fingerLifted()
            } else {
                // Our finger lifted but another is down: stop.
                return stop()
            }
            return []
        case .settling, .gliding:
            // Touching any trackpad again stops the glide at once.
            return frame.touches.isEmpty ? [] : stopAfterLift()
        case .finished:
            return []
        }
    }

    /// Adds a finger position (`y` 0...1 up the pad) at `time` (seconds).
    mutating func addSample(y: Double, time: Double) {
        guard stage == .following, time > lastInputTime else { return }
        lastInputTime = time
        // Jitter filter: the position only moves once the finger is further than
        // `jitter` from it, then trails it by exactly that much.
        let raw = y * settings.padHeightToWidth
        if raw > filteredWidths + settings.jitter {
            filteredWidths = raw - settings.jitter
        } else if raw < filteredWidths - settings.jitter {
            filteredWidths = raw + settings.jitter
        }
        let moved = filteredWidths - previousWidths
        let dt = time - previousTime
        previousWidths = filteredWidths
        previousTime = time
        let smoothing = 1 - exp(-dt / max(settings.accelerationSmoothingTime, 1e-6))
        fingerSpeed += (abs(moved) / dt - fingerSpeed) * smoothing
        let step = moved * settings.pixelsPerWidth * directionSign
        easedPixels += step * accelerationGain(fingerSpeed) * easeGain(at: time)
        samples.append(Sample(time: time, position: easedPixels))
        trimSamples()
    }

    /// The finger lifted. Glides if it was moving fast enough, otherwise settles and ends.
    mutating func fingerLifted() {
        guard stage == .following else { return }
        let velocity = recentVelocity()
        // The finger's own speed at the lift (trackpad widths per second), without acceleration.
        let liftSpeed = abs(velocity) / (settings.pixelsPerWidth * accelerationGain(fingerSpeed))
        guard began, liftSpeed >= settings.glideMinFingerSpeed, let last = samples.last else {
            stage = .settling
            return
        }
        let speed = min(abs(velocity), settings.glideMaxSpeed)
        let duration = speed > settings.glideStopSpeed
            ? settings.glideDecayTime * log(speed / settings.glideStopSpeed) : 0
        glide = Glide(start: last.time, velocity: velocity < 0 ? -speed : speed, duration: duration)
        stage = .gliding
        endPending = true
    }

    /// Stops at once (key released, second finger, touch data stopped, click, sleep, quit,
    /// app turned off). Always ends what was started, so no app is left mid-scroll.
    mutating func stop() -> [Event] {
        guard stage != .finished else { return [] }
        stage = .finished
        if momentumStarted { return [Event(phase: .momentumEnded, pixels: 0)] }
        if began && !endedSent {
            endedSent = true
            return [Event(phase: .ended, pixels: 0)]
        }
        return []
    }

    /// Stops a glide (or the last bit of settling) at once: a touch, click, key press or
    /// app switch. Does nothing while the finger is still down.
    mutating func stopAfterLift() -> [Event] {
        stage == .settling || stage == .gliding ? stop() : []
    }

    // MARK: - Screen frames

    /// Called once per screen refresh with the time the frame will be shown. Returns the
    /// events to send for this frame (usually one, or none while nothing moves).
    mutating func frame(at time: Double) -> [Event] {
        guard stage != .finished else { return [] }
        // Safety net: touch data stopped while the finger was down.
        if stage == .following && time - lastInputTime > settings.staleTimeout {
            return stop()
        }
        let dt = time - lastFrameTime
        guard dt > 0 else { return [] }
        let pathTime = time - settings.inputDelay
        let target = target(at: pathTime)

        // First-order smoothing, solved exactly for a target that moves in a straight
        // line between two frames: the result depends only on elapsed time, so any frame
        // rate gives the same motion, and the speed never jumps.
        let tau = settings.smoothingTime
        let decay = exp(-dt / tau)
        let slope = (target - previousTarget) / dt
        let startGap = previousTarget - renderedPosition
        renderedPosition = target - slope * tau - (startGap - slope * tau) * decay
        previousTarget = target
        lastFrameTime = time

        // Whole pixels only: the fraction stays in `renderedPosition - sentPixels` and is
        // carried into the next frame.
        let wanted = Int(renderedPosition.rounded())
        let pixels = wanted - sentPixels
        sentPixels = wanted

        var events: [Event] = []
        let settled = abs(target - renderedPosition) < settings.settleDistance
        let pathDone = pathTime >= (samples.last?.time ?? anchorTime)
        switch stage {
        case .following, .settling:
            if pixels != 0 {
                events.append(Event(phase: began ? .changed : .began, pixels: pixels))
                began = true
            }
            if stage == .settling && pathDone && settled {
                if began && !endedSent {
                    endedSent = true
                    events.append(Event(phase: .ended, pixels: 0))
                }
                stage = .finished
            }
        case .gliding:
            if endPending {
                // The frame the lift is noticed: this frame's movement, then "ended";
                // the glide's movement follows from the next frame on.
                if pixels != 0 { events.append(Event(phase: .changed, pixels: pixels)) }
                events.append(Event(phase: .ended, pixels: 0))
                endPending = false
                endedSent = true
            } else if pixels != 0 {
                events.append(Event(phase: momentumStarted ? .momentumChanged : .momentumBegan,
                                    pixels: pixels))
                momentumStarted = true
            }
            if let glide, pathTime >= glide.start + glide.duration && settled && !endPending {
                if momentumStarted { events.append(Event(phase: .momentumEnded, pixels: 0)) }
                stage = .finished
            }
        case .finished:
            break
        }
        return events
    }

    // MARK: - Helpers

    /// How many times further than 1:1 the page moves at a finger speed (trackpad widths per
    /// second): 1 up to the start speed, rising smoothly to the maximum at the full speed.
    func accelerationGain(_ speed: Double) -> Double {
        let span = settings.accelerationFullSpeed - settings.accelerationStartSpeed
        guard settings.accelerationMaxGain > 1, span > 0 else { return 1 }
        let x = min(max((speed - settings.accelerationStartSpeed) / span, 0), 1)
        return 1 + (settings.accelerationMaxGain - 1) * x * x * (3 - 2 * x)
    }

    /// Ease-in weight for movement at `time`: rises smoothly from 0 to 1.
    private func easeGain(at time: Double) -> Double {
        guard settings.easeInDuration > 0 else { return 1 }
        let x = min(max((time - anchorTime) / settings.easeInDuration, 0), 1)
        return x * x * (3 - 2 * x)
    }

    /// The scroll position the finger's path reaches at `pathTime`: interpolated between
    /// touch frames, held at the last one while the finger is down, and extended by the
    /// glide after a quick lift.
    private func target(at pathTime: Double) -> Double {
        guard let last = samples.last, let first = samples.first else { return 0 }
        if pathTime >= last.time {
            guard let glide else { return last.position }
            let elapsed = min(pathTime - glide.start, glide.duration)
            let decay = settings.glideDecayTime
            return last.position + glide.velocity * decay * (1 - exp(-elapsed / decay))
        }
        if pathTime <= first.time { return first.position }
        var index = samples.count - 1
        while index > 0 && samples[index - 1].time > pathTime { index -= 1 }
        let before = samples[index - 1]
        let after = samples[index]
        let span = after.time - before.time
        guard span > 0 else { return after.position }
        return before.position + (after.position - before.position) * (pathTime - before.time) / span
    }

    /// The speed (pixels per second) at the last sample, worked out from the last
    /// `velocityWindow` of movement so one odd frame can't throw it off.
    ///
    /// A straight line through the window gives the average speed, which is too fast for a
    /// finger that's already slowing down (and too slow for one speeding up). So a curve
    /// (position = a + b·t + c·t², with t measured back from the last sample) is fitted
    /// through the same samples, and its speed at the end, b, is used: that's the speed
    /// the page has when the glide takes over. It's kept to the straight line's direction
    /// and to at most 1.5 times its speed, in case the curve overreacts.
    private func recentVelocity() -> Double {
        guard let last = samples.last else { return 0 }
        let recent = samples.filter { $0.time >= last.time - settings.velocityWindow }
        guard recent.count >= 2 else { return 0 }
        let line = Self.straightLineSlope(recent.map { ($0.time - last.time, $0.position) })
        guard recent.count >= 4 else { return line }
        // Least squares for a + b·t + c·t²: solve the 3×3 normal equations.
        var s = [Double](repeating: 0, count: 5)   // Σ t^k for k = 0...4
        var r = [Double](repeating: 0, count: 3)   // Σ p·t^k for k = 0...2
        for sample in recent {
            let t = sample.time - last.time
            var power = 1.0
            for k in 0..<5 {
                s[k] += power
                if k < 3 { r[k] += sample.position * power }
                power *= t
            }
        }
        let matrix = [[s[0], s[1], s[2]], [s[1], s[2], s[3]], [s[2], s[3], s[4]]]
        func determinant(_ m: [[Double]]) -> Double {
            m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1])
                - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0])
                + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0])
        }
        let whole = determinant(matrix)
        guard abs(whole) > 1e-18 else { return line }
        // Cramer's rule for b (the second unknown).
        var forB = matrix
        for row in 0..<3 { forB[row][1] = r[row] }
        let curve = determinant(forB) / whole
        guard curve.isFinite else { return line }
        // Opposite directions: the finger was turning round as it lifted, so no glide.
        guard curve * line > 0 else { return 0 }
        return min(abs(curve), 1.5 * abs(line)) * (line < 0 ? -1 : 1)
    }

    /// Slope of the straight line through (time, position) points.
    private static func straightLineSlope(_ points: [(Double, Double)]) -> Double {
        let count = Double(points.count)
        let meanTime = points.reduce(0) { $0 + $1.0 } / count
        let meanPosition = points.reduce(0) { $0 + $1.1 } / count
        var covariance = 0.0
        var variance = 0.0
        for (time, position) in points {
            covariance += (time - meanTime) * (position - meanPosition)
            variance += (time - meanTime) * (time - meanTime)
        }
        return variance > 0 ? covariance / variance : 0
    }

    /// Keeps only what interpolation and the speed estimate still need.
    private mutating func trimSamples() {
        guard let last = samples.last, samples.count > 64 else { return }
        let keepFrom = last.time - max(settings.velocityWindow, settings.inputDelay) - 0.1
        if let firstKept = samples.firstIndex(where: { $0.time >= keepFrom }), firstKept > 1 {
            samples.removeFirst(firstKept - 1)
        }
    }
}
