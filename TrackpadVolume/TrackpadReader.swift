import AppKit
import Foundation
import IOKit
import QuartzCore
import Synchronization

// MARK: - Plain touch data handed from the background thread to the app

/// One finger that is currently touching the pad. Coordinates are normalized 0...1.
nonisolated struct TouchPoint: Sendable, Equatable {
    var id: Int
    var x: Double
    var y: Double
}

/// Everything from one trackpad frame that the rest of the app needs.
nonisolated struct TouchFrame: Sendable, Equatable {
    /// Identifies which trackpad sent the frame (several can be connected).
    var deviceID: Int
    /// Fingers that are actually touching (hovering or lifting fingers are excluded).
    var touches: [TouchPoint]
    /// When the frame arrived, in CACurrentMediaTime seconds (the display link's clock).
    var time: Double = 0
}

// MARK: - Background-thread hand-off

/// Thread-safe hand-off point between the MultitouchSupport callback thread and the app.
/// The C callback cannot capture Swift context, so it reaches the app through this singleton.
nonisolated final class TouchFrameRouter: Sendable {
    static let shared = TouchFrameRouter()

    /// The closure is boxed in a struct on purpose. Storing a bare closure in the generic
    /// `Mutex` and reading it back through `withLock`'s inout parameter makes Swift wrap it in
    /// a new conversion thunk on every read, and write that wrapped version back. After
    /// thousands of touch frames the chain of thunks overflowed the stack and crashed the app.
    /// A struct is stored as-is, so no wrapping happens.
    private struct Handler: Sendable {
        let call: @Sendable (TouchFrame) -> Void
    }

    private let handler = Mutex<Handler?>(nil)

    func setHandler(_ newHandler: (@Sendable (TouchFrame) -> Void)?) {
        let boxed = newHandler.map(Handler.init(call:))
        handler.withLock { $0 = boxed }
    }

    func deliver(_ frame: TouchFrame) {
        let current = handler.withLock { $0 }
        current?.call(frame)
    }
}

/// The C callback registered with MultitouchSupport. Runs on a private background thread.
/// It copies the few values we need out of the C buffer immediately, then hands them off.
nonisolated private func contactFrameCallback(
    device: MTDeviceRef?,
    touches: UnsafeMutablePointer<MTTouch>?,
    numTouches: Int32,
    timestamp: Double,
    frame: Int32
) -> Int32 {
    var points: [TouchPoint] = []
    if let touches, numTouches > 0 {
        // Guard against nonsense counts; a trackpad never reports more than ~11 fingers.
        let count = min(Int(numTouches), 32)
        points.reserveCapacity(count)
        for index in 0..<count {
            let touch = touches[index]
            let state = touch.state
            guard state == Int32(MTTouchStateMakeTouch) || state == Int32(MTTouchStateTouching) else {
                continue
            }
            points.append(TouchPoint(
                id: Int(touch.identifier),
                x: Double(touch.normalized.position.x),
                y: Double(touch.normalized.position.y)))
        }
    }
    TouchFrameRouter.shared.deliver(TouchFrame(deviceID: Int(bitPattern: device), touches: points,
                                               time: CACurrentMediaTime()))
    return 0
}

// MARK: - Framework loading

/// Function pointers looked up from MultitouchSupport at runtime.
private struct MultitouchAPI {
    let createList: MTDeviceCreateListFunction
    let registerCallback: MTRegisterContactFrameCallbackFunction
    let unregisterCallback: MTUnregisterContactFrameCallbackFunction?
    let start: MTDeviceStartFunction
    let stop: MTDeviceStopFunction
    let sensorDimensions: MTDeviceGetSensorSurfaceDimensionsFunction?

    static let frameworkPath =
        "/System/Library/PrivateFrameworks/MultitouchSupport.framework/MultitouchSupport"

    /// Loads the framework. Returns a human-readable error instead of crashing.
    static func load() -> Result<MultitouchAPI, LoadError> {
        // The handle is intentionally never closed: the framework stays loaded for the app's life.
        guard let handle = dlopen(frameworkPath, RTLD_NOW) else {
            return .failure(LoadError(message: "Couldn't load MultitouchSupport framework."))
        }

        func symbol<T>(_ name: String, as type: T.Type) -> T? {
            guard let pointer = dlsym(handle, name) else { return nil }
            return unsafeBitCast(pointer, to: type)
        }

        guard let createList = symbol("MTDeviceCreateList", as: MTDeviceCreateListFunction.self) else {
            return .failure(LoadError(message: "Missing trackpad function MTDeviceCreateList."))
        }
        guard let register = symbol("MTRegisterContactFrameCallback",
                                    as: MTRegisterContactFrameCallbackFunction.self) else {
            return .failure(LoadError(message: "Missing trackpad function MTRegisterContactFrameCallback."))
        }
        guard let start = symbol("MTDeviceStart", as: MTDeviceStartFunction.self) else {
            return .failure(LoadError(message: "Missing trackpad function MTDeviceStart."))
        }
        guard let stop = symbol("MTDeviceStop", as: MTDeviceStopFunction.self) else {
            return .failure(LoadError(message: "Missing trackpad function MTDeviceStop."))
        }
        // Optional: used for a cleaner shutdown when available.
        let unregister = symbol("MTUnregisterContactFrameCallback",
                                as: MTUnregisterContactFrameCallbackFunction.self)

        // Optional: the pad's real size, so vertical and horizontal travel can be compared.
        let dimensions = symbol("MTDeviceGetSensorSurfaceDimensions",
                                as: MTDeviceGetSensorSurfaceDimensionsFunction.self)

        return .success(MultitouchAPI(createList: createList, registerCallback: register,
                                      unregisterCallback: unregister, start: start, stop: stop,
                                      sensorDimensions: dimensions))
    }

    struct LoadError: Error {
        let message: String
    }
}

// MARK: - Trackpad reader

/// Starts and stops raw touch delivery from every connected trackpad, and restarts it
/// after sleep/wake or when a trackpad is connected or disconnected.
@MainActor
@Observable
final class TrackpadReader {
    enum Status: Equatable {
        case stopped
        case running(deviceCount: Int)
        case noTrackpad
        case unavailable(String)
    }

    private(set) var status: Status = .stopped
    /// Set if touch coordinates ever fall outside 0...1, which would mean the struct layout is wrong.
    private(set) var layoutLooksWrong = false

    /// Called on the main actor for every touch frame.
    @ObservationIgnored var onFrame: ((TouchFrame) -> Void)?
    /// Called on the main actor whenever tracking stops or restarts, so any gesture can be ended.
    @ObservationIgnored var onReset: (() -> Void)?
    /// Called on the trackpad's own background thread for every frame, before the main
    /// thread sees it, so scrolling never waits for the main thread. Set before `start()`.
    @ObservationIgnored var onFrameDirect: (@Sendable (TouchFrame) -> Void)?

    @ObservationIgnored private var api: MultitouchAPI?
    /// Strong reference to the device list while devices are running.
    @ObservationIgnored private var devices: CFMutableArray?
    /// Stopped device lists are kept alive rather than released, because the framework's
    /// background thread may still be finishing a callback for them. This is a few bytes per
    /// restart (only on wake or plug/unplug), and avoids a use-after-free.
    @ObservationIgnored private var retiredDevices: [CFMutableArray] = []
    @ObservationIgnored private var wakeObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var notificationPort: IONotificationPortRef?
    @ObservationIgnored private var restartWorkItem: DispatchWorkItem?
    /// Height divided by width of each running trackpad, keyed by TouchFrame.deviceID.
    @ObservationIgnored private var heightToWidthByDevice: [Int: Double] = [:]
    /// Physical width (millimetres) of each running trackpad, keyed by TouchFrame.deviceID.
    @ObservationIgnored private var widthMillimetresByDevice: [Int: Double] = [:]

    /// The trackpad's height divided by its width. Uses the real size when the framework
    /// reports it, otherwise GestureConstants.defaultPadHeightToWidth.
    func heightToWidth(forDevice deviceID: Int) -> Double {
        heightToWidthByDevice[deviceID] ?? GestureConstants.defaultPadHeightToWidth
    }

    /// The trackpad's physical width in millimetres, or nil if the framework doesn't say.
    func widthMillimetres(forDevice deviceID: Int) -> Double? {
        widthMillimetresByDevice[deviceID]
    }

    /// Loads the framework and starts all trackpads. Safe to call more than once.
    func start() {
        if api == nil {
            switch MultitouchAPI.load() {
            case .success(let loaded):
                api = loaded
            case .failure(let error):
                status = .unavailable(error.message)
                return
            }
            installRouter()
            installWakeObservers()
            installDeviceNotifications()
        }
        startDevices()
    }

    /// Stops all trackpads (used on quit).
    func stop() {
        stopDevices()
        status = .stopped
    }

    // MARK: Device control

    private func startDevices() {
        guard let api else { return }
        stopDevices()

        guard let unmanagedList = api.createList() else {
            status = .noTrackpad
            return
        }
        let list = unmanagedList.takeRetainedValue()
        let count = CFArrayGetCount(list)
        guard count > 0 else {
            retiredDevices.append(list)
            status = .noTrackpad
            return
        }

        var started = 0
        for index in 0..<count {
            guard let raw = CFArrayGetValueAtIndex(list, index) else { continue }
            let device = UnsafeMutableRawPointer(mutating: raw)
            if let size = Self.measure(device, api: api) {
                heightToWidthByDevice[Int(bitPattern: device)] = size.heightToWidth
                widthMillimetresByDevice[Int(bitPattern: device)] = size.widthMillimetres
            }
            api.registerCallback(device, contactFrameCallback)
            let result = api.start(device, 0)
            if result == 0 {
                started += 1
            } else {
                print("TrackDeck: MTDeviceStart failed (\(result))")
            }
        }
        devices = list
        status = started > 0 ? .running(deviceCount: started) : .noTrackpad
    }

    /// Reads the sensor's physical size (reported in hundredths of a millimetre). Returns nil
    /// if unavailable or implausible.
    private static func measure(_ device: MTDeviceRef, api: MultitouchAPI)
        -> (heightToWidth: Double, widthMillimetres: Double)? {
        guard let getDimensions = api.sensorDimensions else { return nil }
        var width: Int32 = 0
        var height: Int32 = 0
        guard getDimensions(device, &width, &height) == 0, width > 0, height > 0 else { return nil }
        let ratio = Double(height) / Double(width)
        // Every Apple trackpad is wider than tall; anything else means the call misbehaved.
        guard (0.3...1.0).contains(ratio) else { return nil }
        return (ratio, Double(width) / 100)
    }

    private func stopDevices() {
        onReset?()
        guard let api, let list = devices else { return }
        let count = CFArrayGetCount(list)
        for index in 0..<count {
            guard let raw = CFArrayGetValueAtIndex(list, index) else { continue }
            let device = UnsafeMutableRawPointer(mutating: raw)
            api.unregisterCallback?(device, contactFrameCallback)
            _ = api.stop(device)
        }
        retiredDevices.append(list)
        devices = nil
    }

    /// Coalesces bursts of plug/unplug/wake events into a single restart.
    fileprivate func scheduleRestart(after delay: TimeInterval = 1.0) {
        onReset?()
        restartWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.startDevices()
            }
        }
        restartWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    // MARK: Hand-off from the callback thread

    private func installRouter() {
        let direct = onFrameDirect
        TouchFrameRouter.shared.setHandler { frame in
            direct?(frame)
            // Hop to the main thread; the main queue keeps frames in order.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    TrackpadReader.current?.receive(frame)
                }
            }
        }
        TrackpadReader.current = self
    }

    /// The single live reader; only touched on the main actor.
    private static weak var current: TrackpadReader?

    private func receive(_ frame: TouchFrame) {
        // Layout sanity check: real coordinates are within 0...1 (a small margin allows for
        // fingers right at the edge). A wrong struct layout gives values far outside this,
        // or NaN, which also fails the check.
        if !layoutLooksWrong {
            let valid = -0.1...1.1
            for touch in frame.touches where !valid.contains(touch.x) || !valid.contains(touch.y) {
                layoutLooksWrong = true
                print("TrackDeck: touch out of range (\(touch.x), \(touch.y)); struct layout may be wrong")
                break
            }
        }
        guard !layoutLooksWrong else { return }
        onFrame?(frame)
    }

    // MARK: Sleep / wake

    private func installWakeObservers() {
        let center = NSWorkspace.shared.notificationCenter
        let sleep = center.addObserver(forName: NSWorkspace.willSleepNotification,
                                       object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                TrackpadReader.current?.onReset?()
            }
        }
        let wake = center.addObserver(forName: NSWorkspace.didWakeNotification,
                                      object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                TrackpadReader.current?.scheduleRestart(after: 2.0)
            }
        }
        wakeObservers = [sleep, wake]
    }

    // MARK: Trackpad connect / disconnect

    private func installDeviceNotifications() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else {
            print("TrackDeck: couldn't watch for trackpad connections")
            return
        }
        IONotificationPortSetDispatchQueue(port, DispatchQueue.main)
        notificationPort = port

        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            // Each call consumes its matching dictionary, so create a fresh one each time.
            guard let matching = IOServiceMatching("AppleMultitouchDevice") else { continue }
            var iterator: io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(
                port, type, matching, deviceChangedCallback, nil, &iterator)
            if result == KERN_SUCCESS {
                // Draining arms the notification; existing devices are ignored here
                // because startDevices() already handles them.
                drain(iterator)
            } else {
                print("TrackDeck: IOServiceAddMatchingNotification failed (\(result))")
            }
        }
    }
}

/// Releases every object in an IOKit iterator. Returns true if there was at least one.
@discardableResult
nonisolated private func drain(_ iterator: io_iterator_t) -> Bool {
    var any = false
    while case let object = IOIteratorNext(iterator), object != 0 {
        any = true
        IOObjectRelease(object)
    }
    return any
}

/// IOKit calls this on the main queue when a trackpad appears or disappears.
nonisolated private func deviceChangedCallback(_ refcon: UnsafeMutableRawPointer?, _ iterator: io_iterator_t) {
    // Must always drain the iterator to keep receiving notifications.
    guard drain(iterator) else { return }
    MainActor.assumeIsolated {
        TrackpadReader.restartCurrent()
    }
}

extension TrackpadReader {
    fileprivate static func restartCurrent() {
        current?.scheduleRestart()
    }
}
