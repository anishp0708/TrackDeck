import CoreGraphics
import Foundation
import Synchronization

/// What the user is hearing right now.
nonisolated struct HeardVolume: Sendable, Equatable {
    var volume: Double
    var muted: Bool
}

/// What a smoother drives. Plain value, safe to pass between threads.
nonisolated enum SmoothedOutput: Sendable, Equatable {
    case volume(VolumeDevice)
    case brightness(CGDirectDisplayID)
}

/// The value actually applied, reported back to the main thread.
nonisolated enum HeardValue: Sendable, Equatable {
    case volume(HeardVolume, VolumeDevice)
    case brightness(Double)
    /// The result of a mute-corner tap. The HeardVolume is nil when the device has neither a
    /// mute control nor a volume control.
    case muteToggled(HeardVolume?, VolumeDevice)
}

/// Glides the real system volume (or display brightness) toward a target on a background
/// queue. Volume and brightness each use their own instance, so they never interfere.
///
/// - The gesture sets a target (a whole percent) as often as it likes; only the newest
///   value is kept, so updates never pile up.
/// - About 60 times a second, a background timer moves the real volume a fraction of the
///   way toward the target (light exponential smoothing that catches up in ~0.1 s).
/// - `finish(at:)` lands exactly on the final target and then stops the timer.
/// - All Core Audio and DisplayServices calls happen on the private queue, never on the main thread or the
///   touch callback thread.
///
/// Thread safety: `request` and `pendingHeard` are protected by mutexes; every other stored
/// property is only touched on `queue`.
nonisolated final class VolumeSmoother: @unchecked Sendable {
    private struct Request {
        var output: SmoothedOutput?
        var startValue: Double = 0
        var target: Double = 0
        var finishing = false
        /// Increases with every new gesture, so the queue knows when to reinitialise.
        var generation = 0
    }

    private let queue = DispatchQueue(label: "TrackpadVolume.smoother", qos: .userInteractive)
    private let request = Mutex(Request())
    private let pendingHeard = Mutex<HeardValue?>(nil)
    /// Delivered on the main queue with the newest value actually applied (coalesced).
    private let onHeard: @Sendable (HeardValue) -> Void

    // Queue-confined state.
    private var timer: DispatchSourceTimer?
    private var activeGeneration = -1
    private var current: Double = 0
    private var muted = false
    private var unmuteChecked = false
    /// A mute tap waiting for a volume glide to finish, so the glide can't undo it.
    private var pendingMuteToggle: VolumeDevice?
    /// For devices without a mute control: the volume to restore on the next tap.
    private var savedVolume: (device: VolumeDevice, volume: Double)?

    init(onHeard: @escaping @Sendable (HeardValue) -> Void) {
        self.onHeard = onHeard
    }

    // MARK: - Called from the main actor

    /// Starts gliding for a new gesture, beginning from the value read at gesture start.
    func begin(_ output: SmoothedOutput, start: Double) {
        request.withLock { request in
            request = Request(output: output, startValue: start, target: start,
                              finishing: false, generation: request.generation + 1)
        }
        queue.async { self.startTimerIfNeeded() }
    }

    /// Sets the newest target. Cheap: no queue hop, older targets are simply replaced.
    func setTarget(_ value: Double) {
        request.withLock { $0.target = min(max(value, 0), 1) }
    }

    /// Lands exactly on `value` on the next update, then stops.
    func finish(at value: Double) {
        let hasDevice = request.withLock { request -> Bool in
            request.target = min(max(value, 0), 1)
            request.finishing = true
            return request.output != nil
        }
        if hasDevice {
            queue.async { self.startTimerIfNeeded() }
        }
    }

    /// Toggles mute on the background queue, after any volume glide still settling.
    /// Uses the device's mute control (keeping the volume level). Without one, sets the
    /// volume to 0 and restores it on the next tap. The result arrives via `onHeard`.
    func toggleMute(_ device: VolumeDevice) {
        queue.async {
            if self.timer == nil {
                self.performMuteToggle(device)
            } else {
                // Run once the glide lands (see tick()).
                self.pendingMuteToggle = device
            }
        }
    }

    /// Forgets a volume saved by a fallback mute (the device or volume changed meanwhile).
    func forgetSavedVolume() {
        queue.async { self.savedVolume = nil }
    }

    // MARK: - Background queue

    private func performMuteToggle(_ device: VolumeDevice) {
        if CoreAudioVolume.canMute(device) {
            let muted = CoreAudioVolume.isMuted(device)
            CoreAudioVolume.setMuted(!muted, device)
            // If the device is unmuted later by a volume slide, it must re-check.
            self.muted = CoreAudioVolume.isMuted(device)
            let volume = CoreAudioVolume.readVolume(device) ?? 0
            publish(.muteToggled(HeardVolume(volume: volume, muted: self.muted), device))
            return
        }

        guard device.method != .none, let volume = CoreAudioVolume.readVolume(device) else {
            publish(.muteToggled(nil, device))
            return
        }

        // No mute control: fall back to volume 0 and back. The saved value only counts if
        // it's for this device and the volume is still the 0 we set.
        if let saved = savedVolume, saved.device == device, volume == 0 {
            CoreAudioVolume.writeVolume(saved.volume, to: device)
            savedVolume = nil
        } else if volume > 0 {
            savedVolume = (device, volume)
            CoreAudioVolume.writeVolume(0, to: device)
        } else {
            // Already silent and nothing to restore: nothing to do.
            savedVolume = nil
        }
        let now = CoreAudioVolume.readVolume(device) ?? 0
        publish(.muteToggled(HeardVolume(volume: now, muted: false), device))
    }

    /// Stops the timer, then runs a mute tap that was waiting for the glide to land.
    private func stopTimerAndRunPendingMute() {
        stopTimer()
        if let device = pendingMuteToggle {
            pendingMuteToggle = nil
            performMuteToggle(device)
        }
    }

    private func startTimerIfNeeded() {
        guard timer == nil else { return }
        let source = DispatchSource.makeTimerSource(queue: queue)
        let interval = 1.0 / GestureConstants.volumeUpdateRate
        // Missed ticks are coalesced by Dispatch, so slow Core Audio calls can't queue up work.
        source.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(2))
        source.setEventHandler { [weak self] in self?.tick() }
        source.resume()
        timer = source
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
    }

    private func tick() {
        let snapshot = request.withLock { $0 }
        guard let output = snapshot.output else {
            stopTimerAndRunPendingMute()
            return
        }

        if snapshot.generation != activeGeneration {
            // A new gesture: start from the value read when it began.
            activeGeneration = snapshot.generation
            current = snapshot.startValue
            if case .volume(let device) = output {
                muted = CoreAudioVolume.isMuted(device)
            } else {
                muted = false
            }
            unmuteChecked = false
        }

        let next: Double
        if snapshot.finishing {
            next = snapshot.target
        } else {
            let dt = 1.0 / GestureConstants.volumeUpdateRate
            let fraction = 1 - exp(-dt / GestureConstants.volumeSmoothingTime)
            let glided = current + (snapshot.target - current) * fraction
            // Snap when imperceptibly close, so the glide always ends on the exact target.
            next = abs(snapshot.target - glided) < 0.0005 ? snapshot.target : glided
        }

        if next != current {
            switch output {
            case .volume(let device):
                // Raising the volume while muted unmutes (checked once per gesture).
                if next > current, muted, !unmuteChecked {
                    CoreAudioVolume.unmute(device)
                    muted = CoreAudioVolume.isMuted(device)
                    unmuteChecked = true
                }
                CoreAudioVolume.writeVolume(next, to: device)
                current = next
                // Report what the device actually holds, so the UI matches what is heard.
                let actual = CoreAudioVolume.readVolume(device) ?? next
                publish(.volume(HeardVolume(volume: actual, muted: muted), device))
            case .brightness(let display):
                // DisplayBrightness.write never goes below 1%.
                DisplayBrightness.write(next, to: display)
                current = next
                let actual = DisplayBrightness.read(display) ?? next
                publish(.brightness(actual))
            }
        }

        if snapshot.finishing && current == snapshot.target {
            let finished = request.withLock { request -> Bool in
                // Only stop if no new gesture started meanwhile.
                guard request.generation == snapshot.generation, request.finishing else { return false }
                request.output = nil
                request.finishing = false
                return true
            }
            if finished { stopTimerAndRunPendingMute() }
        }
    }

    /// Hands the newest heard value to the main queue, at most one pending hop at a time.
    private func publish(_ heard: HeardValue) {
        let needsHop = pendingHeard.withLock { pending -> Bool in
            let wasEmpty = pending == nil
            pending = heard
            return wasEmpty
        }
        guard needsHop else { return }
        DispatchQueue.main.async {
            let latest = self.pendingHeard.withLock { pending -> HeardValue? in
                defer { pending = nil }
                return pending
            }
            if let latest { self.onHeard(latest) }
        }
    }
}
