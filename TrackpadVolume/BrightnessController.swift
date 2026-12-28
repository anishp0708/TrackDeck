import CoreGraphics
import Foundation

/// Reads and sets the built-in display's brightness for the menu and the gesture.
///
/// Only the built-in display is controlled. When it's off (lid closed) or the private
/// DisplayServices framework is missing, `isSupported` is false and nothing is changed.
/// Automatic brightness is left alone.
@MainActor
@Observable
final class BrightnessController {
    /// Last known brightness 0...1, or nil when there's no brightness control.
    private(set) var brightness: Double?

    var isSupported: Bool { brightness != nil }

    init() {
        refresh()
    }

    /// Reads the current brightness (for the menu). Cheap: a couple of milliseconds.
    func refresh() {
        brightness = DisplayBrightness.controllableDisplay().flatMap(DisplayBrightness.read)
    }

    /// Reads the brightness once at the start of a gesture. Returns nil (and changes nothing)
    /// if there's no brightness control right now.
    func readForGesture() -> (display: CGDirectDisplayID, value: Double)? {
        guard let display = DisplayBrightness.controllableDisplay(),
              let value = DisplayBrightness.read(display) else {
            brightness = nil
            return nil
        }
        brightness = value
        return (display, value)
    }

    /// Records what the smoother just applied, so the menu shows the current value.
    func updateHeard(_ value: Double) {
        brightness = value
    }
}

/// Thin wrapper around the private DisplayServices brightness functions.
/// Every function is safe to call from any thread and never crashes when something is missing.
nonisolated enum DisplayBrightness {
    private typealias GetBrightness = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetBrightness = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias CanChangeBrightness = @convention(c) (CGDirectDisplayID) -> Bool

    private struct API: Sendable {
        let get: GetBrightness
        let set: SetBrightness
        let canChange: CanChangeBrightness
    }

    private static let frameworkPath =
        "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices"

    /// Loaded once, on first use. nil if the framework or any function is missing.
    private static let api: API? = {
        // The handle is intentionally never closed: the framework stays loaded for the app's life.
        guard let handle = dlopen(frameworkPath, RTLD_NOW) else {
            print("TrackpadVolume: couldn't load DisplayServices; brightness control unavailable")
            return nil
        }
        guard let get = dlsym(handle, "DisplayServicesGetBrightness"),
              let set = dlsym(handle, "DisplayServicesSetBrightness"),
              let canChange = dlsym(handle, "DisplayServicesCanChangeBrightness") else {
            print("TrackpadVolume: DisplayServices brightness functions missing")
            return nil
        }
        return API(get: unsafeBitCast(get, to: GetBrightness.self),
                   set: unsafeBitCast(set, to: SetBrightness.self),
                   canChange: unsafeBitCast(canChange, to: CanChangeBrightness.self))
    }()

    /// The lowest value ever written (1%), so the screen can't go black.
    static let minimum = GestureConstants.brightnessMinPercent / 100

    /// The built-in display, if it's currently online (it isn't when the lid is closed).
    static func builtInDisplay() -> CGDirectDisplayID? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return nil }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &displays, &count) == .success else { return nil }
        return displays.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 }
    }

    /// The built-in display, only if its brightness can be read and changed.
    static func controllableDisplay() -> CGDirectDisplayID? {
        guard let api, let display = builtInDisplay(), api.canChange(display) else { return nil }
        return display
    }

    /// Current brightness 0...1, or nil if it can't be read.
    static func read(_ display: CGDirectDisplayID) -> Double? {
        guard let api else { return nil }
        var value: Float = 0
        let status = api.get(display, &value)
        guard status == 0, value.isFinite else { return nil }
        return min(max(Double(value), 0), 1)
    }

    /// Sets the brightness, never below 1%. Returns true on success.
    @discardableResult
    static func write(_ value: Double, to display: CGDirectDisplayID) -> Bool {
        guard let api else { return false }
        let clamped = min(max(value, minimum), 1)
        let status = api.set(display, Float(clamped))
        if status != 0 {
            print("TrackpadVolume: DisplayServicesSetBrightness failed (\(status))")
        }
        return status == 0
    }
}
