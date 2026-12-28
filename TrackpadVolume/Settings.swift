import Foundation

/// All tunable gesture numbers live here, in one place.
///
/// Trackpad coordinates are normalized: x runs 0 (left) to 1 (right),
/// y runs 0 (edge nearest you) to 1 (top edge, near the keyboard).
nonisolated enum GestureConstants {
    // MARK: Areas
    //
    // Three areas that never overlap, built from two shared borders:
    //
    //   y >= 0.85  | volume bar (x 0.50 up to 0.90)   | play/pause corner (x >= 0.90) |
    //   y <  0.85  |                                  | brightness bar (x >= 0.90) |
    //   y <= 0.15  | media bar (x 0 up to 0.90)                                  |
    //
    // A finger exactly on a border belongs to the area to its right (x = 0.90) or above
    // it (y = 0.85), so every point is in at most one area. The media bar's top border
    // (y = 0.15) belongs to the media bar.

    /// Shared vertical border: the volume bar ends here; the play/pause corner and brightness bar
    /// start here.
    static let rightEdgeMinX: Double = 0.90
    /// Shared horizontal border: the volume bar and play/pause corner start here; the brightness
    /// bar ends here.
    static let topStripMinY: Double = 0.85
    /// Left edge of the volume bar.
    static let zoneMinX: Double = 0.5
    /// Right edge of the volume bar (not included).
    static let zoneMaxX: Double = rightEdgeMinX
    /// Bottom edge of the volume bar.
    static let zoneMinY: Double = topStripMinY
    /// Bottom edge of the brightness bar.
    static let brightnessZoneMinY: Double = 0
    /// Top edge of the brightness bar (not included).
    static let brightnessZoneMaxY: Double = topStripMinY

    // MARK: Tracking after the start

    /// Once a volume slide has started, the finger may drift down to this y and still be
    /// tracked (at any x, so it can run through the corner to the edge).
    static let trackingMinY: Double = 0.70
    /// Once a brightness slide has started, it's tracked anywhere right of this x, at any
    /// height (so it can run up through the corner to the top).
    static let brightnessTrackingMinX: Double = 0.75

    // MARK: Space swipe

    // There's no start zone: a finger that lands with Command + Shift held starts a space
    // swipe or a scroll anywhere on the pad (edges and corners too). The keys held when it
    // lands decide; the other gestures need Command without Shift.

    /// Sideways travel (in trackpad widths, measured from where the finger landed) that
    /// switches one space.
    static let spaceSwipeDistance: Double = 0.12

    // MARK: Command + Shift: scroll or space swipe

    /// A Command + Shift touch is decided once the finger has moved this far (in trackpad
    /// widths; up-and-down travel is scaled by the pad's height to width).
    static let scrollDecideDistance: Double = 0.03
    /// Then one direction must be at least this many times the other: mostly up and down
    /// scrolls, mostly sideways switches spaces. Closer to diagonal keeps waiting.
    static let scrollDecideRatio: Double = 1.5
    /// Releasing Command or Shift this close (seconds) to lifting the finger still counts
    /// as a normal lift, so the glide works.
    static let scrollKeyReleaseGrace: Double = 0.08

    // MARK: Scrolling feel (tune these after trying it)

    /// At a Scroll speed of 100% and a slow finger, the page moves exactly as far on screen
    /// as the finger moves on the trackpad, worked out from the trackpad's real width and the
    /// screen's real size. These are used when either size can't be read.
    static let defaultPadWidthMillimetres: Double = 125
    static let defaultScreenPointsPerMillimetre: Double = 6
    /// Scroll distance in pixels for one trackpad width of finger travel when the real
    /// sizes can't be read (125 mm × 6 points per mm).
    static let scrollPixelsPerWidth: Double = defaultPadWidthMillimetres * defaultScreenPointsPerMillimetre
    /// Acceleration, like a real trackpad: up to this finger speed (trackpad widths per
    /// second, 0.1 ≈ 1.25 cm/s) the page moves 1:1 with the finger...
    static let scrollAccelerationStartSpeed: Double = 0.1
    /// ...then it moves further for each bit of finger travel, rising smoothly to
    /// `scrollAccelerationMaxGain` times as far at this finger speed and above.
    static let scrollAccelerationFullSpeed: Double = 1.5
    static let scrollAccelerationMaxGain: Double = 3.5
    /// The finger speed used for acceleration is smoothed over about this long (seconds),
    /// so one uneven touch frame can't make the page lurch.
    static let scrollAccelerationSmoothingTime: Double = 0.03
    /// Range offered by the Scroll speed slider (multiplies the number above).
    static let scrollSpeedRange: ClosedRange<Double> = 0.25...3.0
    static let defaultScrollSpeed: Double = 1.0
    /// The finger's path is replayed this far behind real time, so every screen frame falls
    /// between two touch frames. Set from the measured touch frame rate (1.25 frame
    /// intervals), kept within these limits (seconds).
    static let scrollInputDelayFactor: Double = 1.25
    static let scrollInputDelayMin: Double = 0.008
    static let scrollInputDelayMax: Double = 0.018
    /// Smoothing time constant (seconds). The page trails the finger by about this much
    /// time on top of the delay above: 0.008 + at most 0.018 keeps it under 30 ms.
    static let scrollSmoothingTime: Double = 0.008
    /// Finger jitter filter (trackpad widths): a finger that moves less than this from where
    /// it rests doesn't scroll at all.
    static let scrollJitter: Double = 0.0012
    /// The first part of a scroll eases in over this long (seconds).
    static let scrollEaseInDuration: Double = 0.06
    /// The glide's starting speed is measured over this much of the latest movement (seconds).
    static let scrollVelocityWindow: Double = 0.07
    /// The glide slows down with this time constant (seconds): after it, the speed has
    /// dropped to about a third.
    static let scrollGlideDecayTime: Double = 0.45
    /// A lift glides only if the finger was moving at least this fast (trackpad widths per
    /// second, about 2.5 cm/s), so a slow lift never glides.
    static let scrollGlideMinFingerSpeed: Double = 0.15
    /// The glide ends once it's slower than this (pixels per second).
    static let scrollGlideStopSpeed: Double = 12
    /// The glide never starts faster than this (pixels per second).
    static let scrollGlideMaxSpeed: Double = 12000
    /// The scroll ends once the page is this close (pixels) to where it should stop.
    static let scrollSettleDistance: Double = 0.25

    // MARK: Pointer stretch (Command + Shift gestures; tune these after trying it)

    /// The longest stretch, as extra length: 0.6 makes the pointer 1.6 times as long.
    static let pointerStretchMax: Double = 0.6
    /// How quickly the stretch builds with finger travel (trackpad widths): after this much
    /// travel it's at about 63% of the longest, after twice this about 86%, so it grows
    /// quickly at first and then gets harder to pull.
    static let pointerStretchPullDistance: Double = 0.06
    /// How much thinner it gets as it gets longer: width × (1 + stretch)^-thinning, so at the
    /// longest stretch it's about 11% thinner.
    static let pointerStretchThinning: Double = 0.25
    /// While the finger is down, the stretch follows it with a firm, non-bouncy spring of this
    /// angular frequency (per second): about 25 ms behind.
    static let pointerStretchFollowFrequency: Double = 40
    /// After lifting, it springs back with this angular frequency (per second) and damping
    /// ratio: back within about 0.35 s, with one small, soft overshoot (about 7%).
    static let pointerSpringFrequency: Double = 22
    static let pointerSpringDamping: Double = 0.65
    /// The spring back counts as finished once the stretch and its speed are below these
    /// (extra length, and extra length per second); it then snaps exactly to normal.
    static let pointerSpringRestStretch: Double = 0.003
    static let pointerSpringRestSpeed: Double = 0.05

    // MARK: Media scrub

    /// Start area for scrubbing media (Command, without Shift, Control or Option): the
    /// bottom edge, from the left edge up to (not including) the brightness bar.
    static let mediaZoneMinX: Double = 0
    static let mediaZoneMaxX: Double = rightEdgeMinX
    static let mediaZoneMinY: Double = 0
    /// Top of the start area (included).
    static let mediaZoneMaxY: Double = 0.15
    /// Once a scrub has started, it's tracked while the finger stays at or below this y
    /// (at any x, so it may run into the brightness bar and stay a scrub).
    static let mediaTrackingMaxY: Double = 0.35
    /// A full trackpad width covers the whole length of the media, but never more than
    /// this many seconds (10 minutes), so long media stays precise.
    static let mediaMaxSecondsPerWidth: Double = 600
    /// The jump never lands closer than this to the end (seconds), so it can't end the media.
    static let mediaEndMargin: Double = 1
    /// A slide that ends this close to where it started (seconds) doesn't jump at all.
    static let mediaMinJump: Double = 0.5
    /// A media helper command (a jump, or play/pause) that hasn't finished after this many
    /// seconds is stopped.
    static let mediaCommandTimeout: Double = 3
    /// On quit, the media stream gets this long to stop by itself before it's killed.
    static let mediaStopTimeout: Double = 0.3

    // MARK: Space switching

    /// One switch at a time: a swipe made while a switch is running is ignored. A switch
    /// counts as failed (or at the last space) if macOS reports no space change within this
    /// many seconds, so the next swipe can never be blocked for longer.
    /// Measured on this Mac: the change is reported at the end of the slide animation,
    /// 0.82-0.95 s after the shortcut on the external display and 0.98-1.04 s on the
    /// built-in one, so 1 s was too short; 1.5 s leaves a safe margin.
    static let spaceSwitchTimeout: Double = 1.5

    // MARK: Play/pause tap

    /// Each tap: the finger must lift within this many seconds of landing.
    static let playPauseTapMaxDuration: Double = 0.3
    /// Each tap: the finger must move less than this (normalized pad units) between landing
    /// and lifting.
    static let playPauseTapMaxMovement: Double = 0.03
    /// Double tap: the second tap must land within this many seconds of the first lifting.
    static let playPauseDoubleTapWindow: Double = 0.4
    /// After play/pause is sent, wait this long (seconds) for the media helper to report
    /// the new state; if it doesn't, the pill says "Play/Pause" instead of guessing.
    static let playPauseConfirmWindow: Double = 1.0
    /// Clicks stay blocked (and the pointer still) this long after the last finger lifts,
    /// to catch the clicks that tap to click sends after the taps.
    static let clickBlockAfterLift: Double = 0.35
    /// Safety limit: clicks are never blocked for longer than this in one go (seconds).
    static let clickBlockMaxDuration: Double = 3.0

    // MARK: Values

    /// Brightness never goes below this (percent), so the screen can't go black.
    static let brightnessMinPercent: Double = 1
    /// Trackpad height divided by width, used when the real size can't be read. Vertical
    /// travel is multiplied by this so the same finger distance gives the same change.
    static let defaultPadHeightToWidth: Double = 0.62
    /// Default change per unit of finger travel, measured in trackpad widths (the menu slider
    /// can change it). Used for both volume (horizontal) and brightness (vertical).
    /// 0.5 means sliding across half the pad's width changes the volume by 25%:
    /// 1% of volume for every 2% of the trackpad's width.
    static let defaultSensitivity: Double = 0.5
    /// The swipe length (half the pad's width) used for the menu's "per swipe" number.
    static let sensitivityReferenceSwipe: Double = 0.5
    /// Range offered by the Sensitivity slider in the menu (5% ... 100% per full swipe).
    static let sensitivityRange: ClosedRange<Double> = 0.1...2.0
    /// Finger travel (in trackpad widths) ignored at the start so a resting finger does nothing.
    static let deadZone: Double = 0.01
    /// Finger jitter filter, in percent of volume. The target only moves to the next whole
    /// percent once the finger is this far past the halfway point between two percents.
    static let percentHysteresis: Double = 0.15
    /// How often the real volume is moved toward the target (updates per second).
    static let volumeUpdateRate: Double = 60
    /// Smoothing time constant in seconds. 0.03 closes ~95% of a gap in 0.1 s.
    static let volumeSmoothingTime: Double = 0.03
    /// Keep the mouse pointer still while a gesture is active (needs Accessibility permission).
    /// Set to false to leave the pointer completely alone.
    static let freezePointerDuringGesture = true
    /// Safety timeout: end the gesture and release the pointer if no touch data arrives
    /// for this long (seconds).
    static let frameTimeout: Double = 0.3
}

/// User-facing switches shown in the menu. Stored in UserDefaults so they survive relaunches.
@MainActor
@Observable
final class AppSettings {
    private enum Keys {
        static let enabled = "enabled"
        static let showTouchData = "showTouchData"
        static let sensitivity = "sensitivity"
        static let scrollSpeed = "scrollSpeed"
        static let pointerAnimation = "pointerAnimation"
    }

    var isEnabled: Bool {
        didSet { UserDefaults.standard.set(isEnabled, forKey: Keys.enabled) }
    }

    var showTouchData: Bool {
        didSet { UserDefaults.standard.set(showTouchData, forKey: Keys.showTouchData) }
    }

    /// Volume change per unit of trackpad width, chosen with the menu slider.
    var sensitivity: Double {
        didSet { UserDefaults.standard.set(sensitivity, forKey: Keys.sensitivity) }
    }

    /// Multiplies the Command + Shift scroll distance, chosen with the menu slider.
    var scrollSpeed: Double {
        didSet { UserDefaults.standard.set(scrollSpeed, forKey: Keys.scrollSpeed) }
    }

    /// Stretch the pointer during Command + Shift gestures (menu switch, on by default).
    var pointerAnimation: Bool {
        didSet { UserDefaults.standard.set(pointerAnimation, forKey: Keys.pointerAnimation) }
    }

    init() {
        let defaults = UserDefaults.standard
        pointerAnimation = defaults.object(forKey: Keys.pointerAnimation) as? Bool ?? true
        isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        showTouchData = defaults.object(forKey: Keys.showTouchData) as? Bool ?? false
        let savedSensitivity = defaults.object(forKey: Keys.sensitivity) as? Double
            ?? GestureConstants.defaultSensitivity
        let range = GestureConstants.sensitivityRange
        sensitivity = min(max(savedSensitivity, range.lowerBound), range.upperBound)
        let savedScrollSpeed = defaults.object(forKey: Keys.scrollSpeed) as? Double
            ?? GestureConstants.defaultScrollSpeed
        let speeds = GestureConstants.scrollSpeedRange
        scrollSpeed = min(max(savedScrollSpeed, speeds.lowerBound), speeds.upperBound)
    }
}
