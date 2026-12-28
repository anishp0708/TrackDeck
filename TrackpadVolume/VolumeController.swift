import AudioToolbox
import CoreAudio
import Foundation

/// How a device exposes its volume.
nonisolated enum VolumeMethod: Equatable, Sendable {
    /// No software volume control (e.g. many HDMI displays).
    case none
    /// kAudioHardwareServiceDeviceProperty_VirtualMainVolume (preferred; keeps balance).
    case virtualMain
    /// kAudioDevicePropertyVolumeScalar on the main element.
    case mainElement
    /// kAudioDevicePropertyVolumeScalar on each listed channel.
    case channels([AudioObjectPropertyElement])
}

/// An output device plus how to control its volume. Plain value, safe to pass between threads.
nonisolated struct VolumeDevice: Equatable, Sendable {
    let id: AudioObjectID
    let method: VolumeMethod
}

/// Tracks the current default output device for the menu and widget.
///
/// Follows the device when the user switches (speakers, headphones, Bluetooth, ...).
/// Volume and mute changes are read on a background queue; only rare device-switch
/// detection touches Core Audio on the main thread.
@MainActor
@Observable
final class VolumeController {
    /// Name of the current output device, for the menu.
    private(set) var deviceName = "No output device"
    /// Last known volume 0...1, or nil when the device has no volume control.
    private(set) var volume: Double?
    /// Last known mute state.
    private(set) var isMuted = false
    /// The current device, only if its volume can be controlled.
    private(set) var controllableDevice: VolumeDevice?
    /// The current output device, even if it has no volume control (it may still have mute).
    @ObservationIgnored private(set) var currentDevice: VolumeDevice?

    var isSupported: Bool { controllableDevice != nil }

    /// Called on the main actor after the output device changes.
    @ObservationIgnored var onDeviceChanged: (() -> Void)?

    @ObservationIgnored private var deviceID = AudioObjectID(kAudioObjectUnknown)
    @ObservationIgnored private var defaultDeviceListener: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private var volumeListener: AudioObjectPropertyListenerBlock?
    @ObservationIgnored private var volumeListenerAddresses: [AudioObjectPropertyAddress] = []
    /// Background queue for volume/mute change notifications.
    @ObservationIgnored private let listenerQueue = DispatchQueue(label: "TrackpadVolume.volumeListener")

    init() {
        installDefaultDeviceListener()
        refreshDevice()
    }

    /// Records what the smoother just applied, so the menu shows the value being heard.
    func updateHeard(_ heard: HeardVolume, for device: VolumeDevice) {
        guard device == controllableDevice else { return }
        volume = heard.volume
        isMuted = heard.muted
    }

    // MARK: - Device tracking

    /// Looks up the default output device and works out how to control its volume.
    private func refreshDevice() {
        removeVolumeListener()

        guard let id = CoreAudioVolume.defaultOutputDevice() else {
            deviceID = AudioObjectID(kAudioObjectUnknown)
            deviceName = "No output device"
            currentDevice = nil
            controllableDevice = nil
            volume = nil
            isMuted = false
            return
        }

        deviceID = id
        deviceName = CoreAudioVolume.name(of: id) ?? "Unknown device"
        let method = CoreAudioVolume.detectMethod(for: id)
        currentDevice = VolumeDevice(id: id, method: method)
        if method == .none {
            controllableDevice = nil
            volume = nil
            isMuted = false
        } else {
            let device = VolumeDevice(id: id, method: method)
            controllableDevice = device
            volume = CoreAudioVolume.readVolume(device)
            isMuted = CoreAudioVolume.isMuted(device)
            installVolumeListener(for: device)
        }
    }

    private func installDefaultDeviceListener() {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)

        // Delivered on the main queue, so it is safe to touch main-actor state.
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refreshDevice()
                self.onDeviceChanged?()
            }
        }
        let status = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &addr, DispatchQueue.main, block)
        if status == noErr {
            defaultDeviceListener = block
        } else {
            print("TrackpadVolume: could not listen for output device changes (\(status))")
        }
    }

    /// Keeps the menu's volume readout current when the volume changes elsewhere (e.g. volume keys).
    private func installVolumeListener(for device: VolumeDevice) {
        let block = Self.makeVolumeListener(for: device) { [weak self] value, muted in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.controllableDevice == device else { return }
                    self.volume = value
                    self.isMuted = muted
                }
            }
        }

        var installed: [AudioObjectPropertyAddress] = []
        let addresses = CoreAudioVolume.volumeAddresses(for: device) + CoreAudioVolume.muteAddresses(for: device)
        for var addr in addresses where CoreAudioVolume.hasProperty(device.id, addr) {
            if AudioObjectAddPropertyListenerBlock(device.id, &addr, listenerQueue, block) == noErr {
                installed.append(addr)
            }
        }
        if !installed.isEmpty {
            volumeListener = block
            volumeListenerAddresses = installed
        }
    }

    /// Builds the listener outside the main actor: it runs on the background listener queue.
    nonisolated private static func makeVolumeListener(
        for device: VolumeDevice,
        onChange: @escaping @Sendable (Double?, Bool) -> Void
    ) -> AudioObjectPropertyListenerBlock {
        return { _, _ in
            onChange(CoreAudioVolume.readVolume(device), CoreAudioVolume.isMuted(device))
        }
    }

    private func removeVolumeListener() {
        guard let block = volumeListener, deviceID != kAudioObjectUnknown else {
            volumeListener = nil
            volumeListenerAddresses = []
            return
        }
        for var addr in volumeListenerAddresses {
            // Failure here just means the device already went away.
            _ = AudioObjectRemovePropertyListenerBlock(deviceID, &addr, listenerQueue, block)
        }
        volumeListener = nil
        volumeListenerAddresses = []
    }
}

// MARK: - Core Audio calls

/// Stateless Core Audio helpers. Safe to call from any thread.
nonisolated enum CoreAudioVolume {
    /// Reads the device's volume 0...1.
    static func readVolume(_ device: VolumeDevice) -> Double? {
        switch device.method {
        case .none:
            return nil
        case .virtualMain:
            return getFloat(device.id, address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume))
                .map(Double.init)
        case .mainElement:
            return getFloat(device.id, address(kAudioDevicePropertyVolumeScalar)).map(Double.init)
        case .channels(let channels):
            let values = channels.compactMap {
                getFloat(device.id, address(kAudioDevicePropertyVolumeScalar, element: $0))
            }
            guard !values.isEmpty else { return nil }
            return Double(values.reduce(0, +)) / Double(values.count)
        }
    }

    /// Sets the device's volume (clamped to 0...1). Returns false if Core Audio refused.
    @discardableResult
    static func writeVolume(_ value: Double, to device: VolumeDevice) -> Bool {
        let scalar = Float32(min(max(value, 0), 1))
        switch device.method {
        case .none:
            return false
        case .virtualMain:
            return setFloat(scalar, on: device.id,
                            address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume))
        case .mainElement:
            return setFloat(scalar, on: device.id, address(kAudioDevicePropertyVolumeScalar))
        case .channels(let channels):
            var allOK = true
            for channel in channels {
                allOK = setFloat(scalar, on: device.id,
                                 address(kAudioDevicePropertyVolumeScalar, element: channel)) && allOK
            }
            return allOK
        }
    }

    static func volumeAddresses(for device: VolumeDevice) -> [AudioObjectPropertyAddress] {
        switch device.method {
        case .none:
            return []
        case .virtualMain:
            return [address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)]
        case .mainElement:
            return [address(kAudioDevicePropertyVolumeScalar)]
        case .channels(let channels):
            return channels.map { address(kAudioDevicePropertyVolumeScalar, element: $0) }
        }
    }

    /// Mute controls: the main element first, then individual channels.
    static func muteAddresses(for device: VolumeDevice) -> [AudioObjectPropertyAddress] {
        var addresses = [address(kAudioDevicePropertyMute)]
        if case .channels(let channels) = device.method {
            addresses += channels.map { address(kAudioDevicePropertyMute, element: $0) }
        }
        return addresses
    }

    static func isMuted(_ device: VolumeDevice) -> Bool {
        for addr in muteAddresses(for: device) where hasProperty(device.id, addr) {
            if let muted = getUInt32(device.id, addr), muted != 0 { return true }
        }
        return false
    }

    static func unmute(_ device: VolumeDevice) {
        for addr in muteAddresses(for: device)
        where hasProperty(device.id, addr) && isSettable(device.id, addr) {
            if let muted = getUInt32(device.id, addr), muted != 0 {
                _ = setUInt32(0, on: device.id, addr)
            }
        }
    }

    /// True if the device has a mute control that can be changed.
    static func canMute(_ device: VolumeDevice) -> Bool {
        muteAddresses(for: device).contains { hasProperty(device.id, $0) && isSettable(device.id, $0) }
    }

    /// Mutes or unmutes with the device's mute control, leaving the volume level alone.
    /// Returns false if Core Audio refused.
    @discardableResult
    static func setMuted(_ muted: Bool, _ device: VolumeDevice) -> Bool {
        var allOK = true
        var any = false
        for addr in muteAddresses(for: device)
        where hasProperty(device.id, addr) && isSettable(device.id, addr) {
            any = true
            allOK = setUInt32(muted ? 1 : 0, on: device.id, addr) && allOK
        }
        return any && allOK
    }

    static func defaultOutputDevice() -> AudioObjectID? {
        var addr = address(kAudioHardwarePropertyDefaultOutputDevice, scope: kAudioObjectPropertyScopeGlobal)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id)
        guard status == noErr, id != kAudioObjectUnknown else { return nil }
        return id
    }

    static func name(of id: AudioObjectID) -> String? {
        var addr = address(kAudioObjectPropertyName, scope: kAudioObjectPropertyScopeGlobal)
        guard hasProperty(id, addr) else { return nil }
        let pointer = UnsafeMutablePointer<Unmanaged<CFString>?>.allocate(capacity: 1)
        pointer.initialize(to: nil)
        defer {
            pointer.deinitialize(count: 1)
            pointer.deallocate()
        }
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = AudioObjectGetPropertyData(id, &addr, 0, nil, &size, pointer)
        guard status == noErr, let unmanaged = pointer.pointee else { return nil }
        return unmanaged.takeRetainedValue() as String
    }

    /// Works out how to control a device's volume, checking each property exists and is settable.
    static func detectMethod(for id: AudioObjectID) -> VolumeMethod {
        let virtualMain = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        if hasProperty(id, virtualMain), isSettable(id, virtualMain) {
            return .virtualMain
        }

        let mainScalar = address(kAudioDevicePropertyVolumeScalar)
        if hasProperty(id, mainScalar), isSettable(id, mainScalar) {
            return .mainElement
        }

        let candidates = preferredStereoChannels(of: id) ?? [1, 2]
        let usable = candidates.filter { channel in
            let addr = address(kAudioDevicePropertyVolumeScalar, element: channel)
            return hasProperty(id, addr) && isSettable(id, addr)
        }
        return usable.isEmpty ? .none : .channels(usable)
    }

    // MARK: Low-level helpers

    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeOutput,
        element: AudioObjectPropertyElement = kAudioObjectPropertyElementMain
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
    }

    static func hasProperty(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var addr = address
        return AudioObjectHasProperty(id, &addr)
    }

    private static func isSettable(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Bool {
        var addr = address
        var settable: DarwinBoolean = false
        let status = AudioObjectIsPropertySettable(id, &addr, &settable)
        return status == noErr && settable.boolValue
    }

    private static func preferredStereoChannels(of id: AudioObjectID) -> [AudioObjectPropertyElement]? {
        var addr = address(kAudioDevicePropertyPreferredChannelsForStereo)
        guard hasProperty(id, addr) else { return nil }
        var channels: [UInt32] = [0, 0]
        var size = UInt32(MemoryLayout<UInt32>.size * 2)
        let status = channels.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let base = buffer.baseAddress else { return kAudioHardwareUnspecifiedError }
            return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, base)
        }
        guard status == noErr else { return nil }
        let valid = channels.filter { $0 != 0 }
        return valid.isEmpty ? nil : valid
    }

    private static func getFloat(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> Float32? {
        var addr = address
        guard AudioObjectHasProperty(id, &addr) else { return nil }
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private static func setFloat(_ value: Float32, on id: AudioObjectID,
                                 _ address: AudioObjectPropertyAddress) -> Bool {
        var addr = address
        var newValue = value
        let status = AudioObjectSetPropertyData(
            id, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &newValue)
        if status != noErr {
            print("TrackpadVolume: failed to set volume (\(status))")
        }
        return status == noErr
    }

    private static func getUInt32(_ id: AudioObjectID, _ address: AudioObjectPropertyAddress) -> UInt32? {
        var addr = address
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &value)
        return status == noErr ? value : nil
    }

    private static func setUInt32(_ value: UInt32, on id: AudioObjectID,
                                  _ address: AudioObjectPropertyAddress) -> Bool {
        var addr = address
        var newValue = value
        let status = AudioObjectSetPropertyData(
            id, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &newValue)
        if status != noErr {
            print("TrackpadVolume: failed to change mute (\(status))")
        }
        return status == noErr
    }
}
