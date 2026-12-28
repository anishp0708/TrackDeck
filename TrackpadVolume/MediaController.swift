import Foundation

/// Knows what's playing and can jump within it, using the bundled MediaRemoteAdapter
/// (https://github.com/ungive/mediaremote-adapter, BSD 3-Clause).
///
/// One background process, `/usr/bin/perl mediaremote-adapter.pl <framework> stream`,
/// reports every change as a line of JSON. It runs inside a small `/bin/sh` wrapper that
/// stops it if the app ends in any way. A jump runs `... seek <microseconds>` as a
/// separate short process. No adapter work happens on the main thread or the touch thread:
/// processes are started, read and stopped on background queues, and only the parsed
/// result is handed to the main thread.
///
/// If the stream fails, it's never restarted (until the app is relaunched); the menu shows
/// "Media control unavailable" and the other gestures carry on.
@MainActor
@Observable
final class MediaController {
    enum Status: Equatable {
        /// Not running (not started yet, asleep, or the app is turned off).
        case stopped
        case running
        /// The adapter failed. It won't be started again.
        case unavailable
    }

    private(set) var status: Status = .stopped

    var isUnavailable: Bool { status == .unavailable }

    /// The latest report from the stream; nil when nothing is playing.
    @ObservationIgnored private(set) var nowPlaying: NowPlaying?
    /// Called on the main thread when a different track (or nothing) starts playing.
    @ObservationIgnored var onTrackChange: ((String?) -> Void)?
    /// Called on the main thread with what the play/pause pill should show.
    @ObservationIgnored var onPlayPauseResult: ((PlayPauseResult) -> Void)?

    @ObservationIgnored private var playPause = PlayPauseToggle()
    /// Increases with every toggle sent, so a late reply from an old one is ignored.
    @ObservationIgnored private var playPauseToken = 0

    @ObservationIgnored private let runner = AdapterRunner()
    /// Increases on every start and stop, so reports from an old stream are ignored.
    @ObservationIgnored private var generation = 0

    /// Starts the stream (if it isn't running and hasn't failed).
    func start() {
        guard status == .stopped else { return }
        guard let paths = AdapterPaths.inApp() else {
            print("TrackpadVolume: the media adapter is missing from the app")
            status = .unavailable
            return
        }
        generation += 1
        let current = generation
        status = .running
        runner.startStream(paths: paths) { [weak self] line in
            // On the stream's reading thread: parse here, hand over only the result.
            let parsed = NowPlaying.parse(line: line)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.received(parsed, generation: current) }
            }
        } onExit: { [weak self] code in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.streamStopped(code: code, generation: current) }
            }
        }
    }

    /// Stops the stream in the background (sleep, app turned off). It can be started again.
    func stop() {
        guard status == .running else { return }
        generation += 1
        status = .stopped
        runner.stopStream()
        playPause.clear()
        forgetNowPlaying()
    }

    /// Stops everything before the app quits, so no perl process is left behind. Waits up to
    /// a fraction of a second for the stream to stop, then kills it.
    func stopForQuit() {
        generation += 1
        if status == .running { status = .stopped }
        playPause.clear()
        runner.stopAllForQuit()
    }

    /// What a scrub starting now would work with.
    func gestureStart() -> MediaStart {
        guard status == .running else { return .unavailable }
        guard let nowPlaying else { return .nothingPlaying }
        return nowPlaying.gestureStart(atEpoch: Date().timeIntervalSince1970)
    }

    /// The position right now and the length, for the pill.
    func currentPosition() -> (position: Double, duration: Double)? {
        guard let nowPlaying, nowPlaying.hasLength, let duration = nowPlaying.duration,
              let position = nowPlaying.position(atEpoch: Date().timeIntervalSince1970) else { return nil }
        return (position, duration)
    }

    /// Jumps, in the background. Returns false (and does nothing) if the stream isn't
    /// running or a different track is playing now.
    func seek(_ seek: GestureEngine.MediaSeek) -> Bool {
        guard status == .running, var playing = nowPlaying, playing.trackID == seek.trackID,
              let paths = AdapterPaths.inApp() else { return false }
        // Assume the jump works until the app reports otherwise, so the next scrub and the
        // pill start from the new position straight away.
        playing.elapsed = seek.position
        playing.timestamp = Date().timeIntervalSince1970
        nowPlaying = playing
        let micros = Int64((seek.position * 1_000_000).rounded())
        runner.seek(micros: micros, paths: paths)
        return true
    }

    // MARK: - Play/pause

    /// Toggles play/pause for one double tap. The helper command and the media key run in
    /// the background; the result arrives through `onPlayPauseResult`.
    func togglePlayPause() {
        perform(playPause.doubleTap(helperRunning: status == .running, nowPlaying: nowPlaying))
    }

    private static var uptime: Double { ProcessInfo.processInfo.systemUptime }

    private func perform(_ effects: [PlayPauseToggle.Effect]) {
        for effect in effects {
            switch effect {
            case .sendToHelper:
                playPauseToken += 1
                let token = playPauseToken
                guard let paths = AdapterPaths.inApp() else {
                    helperFinished(.notSent, token: token)
                    continue
                }
                runner.send(command: PlayPauseToggle.toggleCommand, paths: paths) { [weak self] outcome in
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated { self?.helperFinished(outcome, token: token) }
                    }
                }
            case .pressMediaKey:
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = MediaKey.pressPlayPause()
                }
            case .show(let result):
                onPlayPauseResult?(result)
            }
        }
    }

    private func helperFinished(_ outcome: HelperCommandOutcome, token: Int) {
        guard token == playPauseToken else { return }
        perform(playPause.helperFinished(outcome, now: Self.uptime))
        // Stop waiting for the new state once the confirm window has passed.
        DispatchQueue.main.asyncAfter(deadline: .now() + GestureConstants.playPauseConfirmWindow + 0.02) {
            [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.perform(self.playPause.tick(now: Self.uptime))
            }
        }
    }

    // MARK: - Reports from the stream

    private func received(_ line: NowPlaying.StreamLine, generation: Int) {
        guard generation == self.generation, case .update(let playing) = line else { return }
        let oldTrack = nowPlaying?.trackID
        nowPlaying = playing
        if playing?.trackID != oldTrack {
            onTrackChange?(playing?.trackID)
        }
        // A play/pause toggle waiting for its result.
        perform(playPause.reported(playing))
    }

    /// The stream stopped by itself. Never restarted (the adapter's instructions say not to
    /// run it again after a fatal exit).
    private func streamStopped(code: Int32, generation: Int) {
        guard generation == self.generation, status == .running else { return }
        print("TrackpadVolume: the media adapter stopped (exit code \(code)); media control is off")
        status = .unavailable
        playPause.clear()
        forgetNowPlaying()
    }

    private func forgetNowPlaying() {
        guard nowPlaying != nil else { return }
        nowPlaying = nil
        onTrackChange?(nil)
    }
}

/// Full paths to the adapter inside the app.
nonisolated struct AdapterPaths: Sendable {
    static let perl = URL(fileURLWithPath: "/usr/bin/perl")

    let framework: URL
    let script: URL

    static func inApp() -> AdapterPaths? {
        guard let frameworks = Bundle.main.privateFrameworksURL else { return nil }
        let framework = frameworks.appendingPathComponent("MediaRemoteAdapter.framework", isDirectory: true)
            .standardizedFileURL
        let script = framework.appendingPathComponent("Resources/mediaremote-adapter.pl", isDirectory: false)
        let files = FileManager.default
        guard files.fileExists(atPath: framework.path), files.fileExists(atPath: script.path),
              files.isExecutableFile(atPath: perl.path) else { return nil }
        return AdapterPaths(framework: framework, script: script)
    }

    func arguments(_ command: [String]) -> [String] {
        [script.path, framework.path] + command
    }
}

/// Runs the adapter processes on background queues. The stream is started and stopped on
/// one serial queue (so a stop can never overtake its start); short commands (jumps and
/// play/pause) run one at a time on another.
nonisolated final class AdapterRunner: @unchecked Sendable {
    private let streamQueue = DispatchQueue(label: "com.anishp.TrackpadVolume.media.stream")
    private let commandQueue = DispatchQueue(label: "com.anishp.TrackpadVolume.media.command")
    /// Guards the two process references and `quitting`.
    private let lock = NSLock()
    private var stream: Process?
    /// The app's end of a pipe into the stream's wrapper. Closing it (or the app ending in
    /// any way, even a crash) makes the wrapper stop perl.
    private var lifeline: FileHandle?
    private var commandProcess: Process?
    private var quitting = false

    /// Runs the adapter (its arguments) in the background and waits for it. Stops it when
    /// asked to (SIGTERM) or when its standard input closes, which happens when the app
    /// quits, crashes or is force quit, so perl is never left running on its own.
    /// Background commands get /dev/null as input, hence the copy of it in descriptor 3.
    private static let streamWrapper = """
        "$@" & child=$!
        trap 'kill -TERM "$child" 2>/dev/null' TERM
        exec 3<&0
        { read -r _ <&3; kill -TERM "$child" 2>/dev/null; } &
        watcher=$!
        wait "$child"; status=$?
        kill "$watcher" 2>/dev/null
        exit $status
        """
    private static let shell = URL(fileURLWithPath: "/bin/sh")

    func startStream(paths: AdapterPaths,
                     onLine: @escaping @Sendable (Data) -> Void,
                     onExit: @escaping @Sendable (Int32) -> Void) {
        streamQueue.async { [self] in
            guard lock.withLock({ stream == nil && !quitting }) else { return }
            let process = Process()
            process.executableURL = Self.shell
            process.arguments = ["-c", Self.streamWrapper, "sh", AdapterPaths.perl.path]
                + paths.arguments(["stream", "--no-diff", "--micros", "--no-artwork"])
            process.currentDirectoryURL = URL(fileURLWithPath: "/")
            let input = Pipe()
            process.standardInput = input
            let output = Pipe()
            let errors = Pipe()
            process.standardOutput = output
            process.standardError = errors

            let lines = LineSplitter()
            output.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else {
                    handle.readabilityHandler = nil
                    return
                }
                for line in lines.append(data) { onLine(line) }
            }
            errors.fileHandleForReading.readabilityHandler = { handle in
                let data = handle.availableData
                guard !data.isEmpty else {
                    handle.readabilityHandler = nil
                    return
                }
                // The adapter writes its errors here.
                print("TrackpadVolume: media adapter: \(String(decoding: data, as: UTF8.self))")
            }
            process.terminationHandler = { finished in
                onExit(finished.terminationStatus)
            }
            do {
                try process.run()
                // Only the app holds the writing end now.
                try? input.fileHandleForReading.close()
                lock.withLock {
                    stream = process
                    lifeline = input.fileHandleForWriting
                }
            } catch {
                print("TrackpadVolume: couldn't start the media adapter: \(error)")
                onExit(-1)
            }
        }
    }

    /// Stops the stream in the background.
    func stopStream() {
        streamQueue.async { [self] in
            stopStreamNow(timeout: 1)
        }
    }

    /// Stops the stream and any jump right away (waits at most a fraction of a second).
    func stopAllForQuit() {
        lock.withLock { quitting = true }
        if let command = lock.withLock({ commandProcess }), command.isRunning {
            kill(command.processIdentifier, SIGKILL)
        }
        // Waits for a start that may be under way, so its process is stopped too.
        streamQueue.sync {
            stopStreamNow(timeout: GestureConstants.mediaStopTimeout)
        }
    }

    /// Asks the stream to stop (SIGTERM, which it handles), and kills it if it hasn't
    /// stopped within `timeout` seconds. Runs on the stream queue.
    private func stopStreamNow(timeout: Double) {
        let (found, pipe) = lock.withLock { () -> (Process?, FileHandle?) in
            defer {
                stream = nil
                lifeline = nil
            }
            return (stream, lifeline)
        }
        guard let process = found else { return }
        // This is a deliberate stop, not a failure.
        process.terminationHandler = nil
        // Either of these stops perl; the wrapper then exits.
        try? pipe?.close()
        guard process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline {
            usleep(10_000)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
        }
    }

    /// Jumps to a position (microseconds).
    func seek(micros: Int64, paths: AdapterPaths) {
        runCommand(["seek", String(micros)], name: "jump", paths: paths, completion: nil)
    }

    /// Sends a MediaRemote command (for example 2, toggle play/pause) to the now playing app.
    func send(command: Int, paths: AdapterPaths,
              completion: @escaping @Sendable (HelperCommandOutcome) -> Void) {
        runCommand(["send", String(command)], name: "play/pause", paths: paths, completion: completion)
    }

    /// Runs one short adapter command. Commands run one after another; each is stopped if it
    /// takes too long. `completion` (on a background queue) says whether it was sent: the
    /// adapter only exits with an error when it sent nothing.
    private func runCommand(_ command: [String], name: String, paths: AdapterPaths,
                            completion: (@Sendable (HelperCommandOutcome) -> Void)?) {
        commandQueue.async { [self] in
            guard !lock.withLock({ quitting }) else { return }
            let process = Process()
            process.executableURL = AdapterPaths.perl
            process.arguments = paths.arguments(command)
            process.currentDirectoryURL = URL(fileURLWithPath: "/")
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            let finished = DispatchSemaphore(value: 0)
            process.terminationHandler = { _ in finished.signal() }
            do {
                try process.run()
            } catch {
                print("TrackpadVolume: couldn't start a media \(name): \(error)")
                completion?(.notSent)
                return
            }
            lock.withLock { commandProcess = process }
            let outcome: HelperCommandOutcome
            if finished.wait(timeout: .now() + GestureConstants.mediaCommandTimeout) == .timedOut {
                print("TrackpadVolume: a media \(name) took too long and was stopped")
                kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + 1)
                outcome = .unknown
            } else if process.terminationStatus != 0 {
                print("TrackpadVolume: a media \(name) failed (exit code \(process.terminationStatus))")
                outcome = .notSent
            } else {
                outcome = .sent
            }
            lock.withLock { commandProcess = nil }
            completion?(outcome)
        }
    }
}

/// Splits a byte stream into lines. Only used by one reading handler at a time.
nonisolated final class LineSplitter: @unchecked Sendable {
    private var buffer = Data()

    /// Adds data and returns every complete line (without the newline).
    func append(_ data: Data) -> [Data] {
        buffer.append(data)
        var lines: [Data] = []
        while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
            let line = buffer[buffer.startIndex..<newline]
            if !line.isEmpty { lines.append(Data(line)) }
            buffer.removeSubrange(buffer.startIndex...newline)
        }
        return lines
    }
}
