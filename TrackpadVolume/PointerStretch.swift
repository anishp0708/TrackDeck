import CoreGraphics
import Foundation

/// The stretch and spring of the pointer picture during Command + Shift gestures. Pure logic
/// with no system calls, so it can be tested with made-up finger data and frame times.
///
/// The stretch is kept as extra length on each axis (sideways, up and down), each its own
/// spring, so any change of direction passes smoothly through normal. Positive is right and
/// up. While the finger is down, a firm spring follows a target worked out from how far the
/// finger has moved; after lifting, a softer spring brings it back to normal with one small
/// overshoot. Each frame is solved exactly for the time that has passed, so 60 and 120 Hz
/// screens give the same motion.
nonisolated struct PointerStretch {
    struct Settings: Equatable, Sendable {
        var maxStretch = GestureConstants.pointerStretchMax
        var pullDistance = GestureConstants.pointerStretchPullDistance
        var thinning = GestureConstants.pointerStretchThinning
        var followFrequency = GestureConstants.pointerStretchFollowFrequency
        var springFrequency = GestureConstants.pointerSpringFrequency
        var springDamping = GestureConstants.pointerSpringDamping
        var restStretch = GestureConstants.pointerSpringRestStretch
        var restSpeed = GestureConstants.pointerSpringRestSpeed
        /// Reduce Motion is on, or the menu switch is off: no stretch at all.
        var stretchOff = false
    }

    /// Which way the gesture was decided.
    enum Axis: Equatable, Sendable {
        /// A space swipe.
        case horizontal
        /// A scroll.
        case vertical
    }

    /// How far the finger has moved from where it landed, along the decided direction, in
    /// trackpad widths: positive is right (space swipe) or up (scroll).
    struct Pull: Equatable, Sendable {
        var axis: Axis
        var distance: Double
    }

    enum Phase: Equatable, Sendable {
        /// Nothing to show: the real pointer is visible.
        case idle
        /// The finger is down: following it.
        case following
        /// Lifted: springing back to normal.
        case springingBack
    }

    /// Every way a Command + Shift gesture can end.
    enum Ending: Equatable, Sendable, CaseIterable {
        case lift
        case keyRelease
        case secondFinger
        case click
        case touchDataStopped
        case sleep
        case quit
        case appTurnedOff
        /// The pointer was moved during the spring back.
        case pointerMoved
    }

    let settings: Settings
    /// Extra length on each axis (x: right positive, y: up positive).
    private(set) var stretch = CGVector.zero
    /// Its speed, in extra length per second.
    private(set) var velocity = CGVector.zero
    private(set) var target = CGVector.zero
    private(set) var phase: Phase = .idle

    init(settings: Settings = Settings()) {
        self.settings = settings
    }

    /// True while the real pointer should be hidden and the picture shown.
    var showsPicture: Bool { phase != .idle }

    // MARK: - Input

    /// A Command + Shift finger landed: show the picture (unstretched until the direction
    /// is decided). During a spring back it carries on from the current shape and speed.
    mutating func fingerLanded() {
        if phase == .idle {
            stretch = .zero
            velocity = .zero
            target = .zero
            phase = .following
        }
        // During a spring back: keep springing until the new direction is decided, so the
        // shape never jumps.
    }

    /// The finger moved. `pull` is nil while the direction isn't decided yet (no stretch).
    mutating func follow(_ pull: Pull?) {
        guard phase != .idle else { return }
        guard let pull else { return }
        target = stretchTarget(for: pull)
        phase = .following
    }

    /// The gesture ended. A lift springs back; every other ending (and anything with the
    /// stretch turned off) brings the real pointer back at once.
    mutating func end(_ ending: Ending) {
        guard phase != .idle else { return }
        if ending == .lift && !settings.stretchOff && !isAtRest {
            target = .zero
            phase = .springingBack
        } else {
            finish()
        }
    }

    /// Advances by `dt` seconds (one screen frame).
    mutating func step(_ dt: Double) {
        guard phase != .idle, dt > 0 else { return }
        if settings.stretchOff {
            stretch = .zero
            velocity = .zero
            return
        }
        let (frequency, damping) = phase == .following
            ? (settings.followFrequency, 1.0)
            : (settings.springFrequency, settings.springDamping)
        let x = Self.spring(position: stretch.dx, velocity: velocity.dx, target: target.dx,
                            frequency: frequency, damping: damping, dt: dt)
        let y = Self.spring(position: stretch.dy, velocity: velocity.dy, target: target.dy,
                            frequency: frequency, damping: damping, dt: dt)
        stretch = CGVector(dx: x.position, dy: y.position)
        velocity = CGVector(dx: x.velocity, dy: y.velocity)
        if phase == .springingBack && isAtRest {
            finish()
        }
    }

    /// Back to exactly normal, with the real pointer showing.
    private mutating func finish() {
        stretch = .zero
        velocity = .zero
        target = .zero
        phase = .idle
    }

    /// Close enough to normal and slow enough to stop.
    private var isAtRest: Bool {
        abs(stretch.dx) < settings.restStretch && abs(stretch.dy) < settings.restStretch
            && abs(velocity.dx) < settings.restSpeed && abs(velocity.dy) < settings.restSpeed
    }

    /// Grows quickly at first, then gets harder to pull, never past the longest stretch.
    func stretchTarget(for pull: Pull) -> CGVector {
        guard !settings.stretchOff, settings.pullDistance > 0 else { return .zero }
        let amount = settings.maxStretch * (1 - exp(-abs(pull.distance) / settings.pullDistance))
        let signed = pull.distance < 0 ? -amount : amount
        return pull.axis == .horizontal ? CGVector(dx: signed, dy: 0) : CGVector(dx: 0, dy: signed)
    }

    // MARK: - Shape

    /// Where the picture goes, given where the unstretched picture is (`base`, with y up).
    /// It gets longer toward the swipe while the opposite end stays put, and a little
    /// thinner the longer it gets.
    func frame(for base: CGRect) -> CGRect {
        let limit = settings.maxStretch
        let ex = min(max(Double(stretch.dx), -limit), limit)
        let ey = min(max(Double(stretch.dy), -limit), limit)
        let (x, width) = Self.side(origin: base.minX, length: base.width, extra: ex,
                                   thinning: thinFactor(ey))
        let (y, height) = Self.side(origin: base.minY, length: base.height, extra: ey,
                                    thinning: thinFactor(ex))
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private func thinFactor(_ extra: Double) -> Double {
        pow(1 + abs(extra), -settings.thinning)
    }

    /// One axis: lengthen by `extra` with the trailing end fixed, then thin about the middle.
    private static func side(origin: Double, length: Double, extra: Double,
                             thinning: Double) -> (Double, Double) {
        let stretched = length * (1 + abs(extra))
        let start = extra >= 0 ? origin : origin + length - stretched
        let thinned = stretched * thinning
        return (start + (stretched - thinned) / 2, thinned)
    }

    // MARK: - Spring

    /// A damped spring toward `target`, solved exactly over `dt` (so splitting the time into
    /// more, shorter frames gives the same result).
    static func spring(position: Double, velocity: Double, target: Double, frequency: Double,
                       damping: Double, dt: Double) -> (position: Double, velocity: Double) {
        let w = frequency
        let e0 = position - target
        let v0 = velocity
        if damping >= 1 {
            // Critically damped (the follow spring): no overshoot.
            let b = v0 + w * e0
            let decay = exp(-w * dt)
            let e = (e0 + b * dt) * decay
            let v = (v0 - w * b * dt) * decay
            return (target + e, v)
        }
        let wd = w * (1 - damping * damping).squareRoot()
        let decay = exp(-damping * w * dt)
        let c = cos(wd * dt)
        let s = sin(wd * dt)
        let b = (v0 + damping * w * e0) / wd
        let e = decay * (e0 * c + b * s)
        let v = decay * (v0 * c - (e0 * wd + damping * w * b) * s)
        return (target + e, v)
    }
}
