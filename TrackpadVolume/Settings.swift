import Foundation

/// All tunable gesture numbers live here, in one place.
///
/// Trackpad coordinates are normalized: x runs 0 (left) to 1 (right),
/// y runs 0 (edge nearest you) to 1 (top edge, near the keyboard).
nonisolated enum GestureConstants {
    /// Left edge of the volume zone (right half of the pad).
    static let zoneMinX: Double = 0.5
    /// Right edge of the volume zone.
    static let zoneMaxX: Double = 1.0
    /// Bottom edge of the volume zone (top 15% of the pad).
    static let zoneMinY: Double = 0.85
    /// Top edge of the volume zone.
    static let zoneMaxY: Double = 1.0
    /// Once a gesture has started, the finger may drift down to this y and still be tracked.
    static let trackingMinY: Double = 0.70

    /// Brightness start zone: a strip along the right edge, below the volume zone.
    static let brightnessZoneMinX: Double = 0.90
    static let brightnessZoneMaxX: Double = 1.0
    static let brightnessZoneMinY: Double = 0.28
    static let brightnessZoneMaxY: Double = 0.55
    /// Once a brightness gesture has started, it's tracked anywhere right of this x, at any
    /// height, so a slide can run past the strip.
    static let brightnessTrackingMinX: Double = 0.75
    /// Brightness never goes below this (percent), so the screen can't go black.
    static let brightnessMinPercent: Double = 1
    /// Trackpad height divided by width, used when the real size can't be read. Vertical
    /// travel is multiplied by this so the same finger distance gives the same change.
    static let defaultPadHeightToWidth: Double = 0.62
    /// Default change per unit of finger travel, measured in trackpad widths (the menu slider
    /// can change it). Used for both volume (horizontal) and brightness (vertical).
    /// 0.5 means sliding across the full zone (half the pad's width) changes the volume by 25%:
    /// 1% of volume for every 2% of the trackpad's width.
    static let defaultSensitivity: Double = 0.5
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
