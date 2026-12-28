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

    /// Start zone for switching spaces (Command + Shift): the middle of the pad. It doesn't
    /// touch the volume bar (y >= 0.85) or the right-edge areas (x >= 0.90). The finger must
    /// land inside it; the swipe may then run outside it.
    static let spaceZoneMinX: Double = 0.23
    static let spaceZoneMaxX: Double = 0.74
    static let spaceZoneMinY: Double = 0.28
    static let spaceZoneMaxY: Double = 0.79
    /// Sideways travel (in trackpad widths) that switches one space.
    static let spaceSwipeDistance: Double = 0.12
    /// Sideways travel must be at least this many times the up-and-down travel (both in
    /// trackpad widths) to switch.
    static let spaceSwipeMinRatio: Double = 2.0
    /// Once the finger has moved this far (in trackpad widths) and the movement is more up
    /// and down than sideways, the swipe is given up and the pointer released.
    static let spaceSwipeVerticalCheckDistance: Double = 0.03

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

    // MARK: Space switch queue

    /// Most switches that can wait behind the one in progress.
    static let spaceQueueMaxWaiting: Int = 5
    /// A switch counts as failed (or at the last space) if macOS reports no space change
    /// within this many seconds; the queue is then cleared so it can never get stuck.
    /// Measured on this Mac: the change is reported at the end of the slide animation,
    /// 0.82-0.95 s after the shortcut on the external display and 0.98-1.04 s on the
    /// built-in one, so 1 s was too short; 1.5 s leaves a safe margin.
    static let spaceSwitchTimeout: Double = 1.5
    /// Wait this long after a change is reported before sending the next shortcut. Measured
    /// on this Mac: a shortcut sent mid-slide is ignored, but one sent the moment the change
    /// is reported is obeyed, so no extra wait is needed.
    static let spaceSwitchSettleDelay: Double = 0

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

    init() {
        let defaults = UserDefaults.standard
        isEnabled = defaults.object(forKey: Keys.enabled) as? Bool ?? true
        showTouchData = defaults.object(forKey: Keys.showTouchData) as? Bool ?? false
        let savedSensitivity = defaults.object(forKey: Keys.sensitivity) as? Double
            ?? GestureConstants.defaultSensitivity
        let range = GestureConstants.sensitivityRange
        sensitivity = min(max(savedSensitivity, range.lowerBound), range.upperBound)
    }
}
