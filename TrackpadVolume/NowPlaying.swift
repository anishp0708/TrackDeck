import Foundation

/// What's playing, as last reported by the media stream. Pure data with no system calls,
/// so it can be tested.
nonisolated struct NowPlaying: Equatable, Sendable {
    var bundleIdentifier: String?
    var title: String?
    var artist: String?
    var album: String?
    /// Length in seconds; nil (or 0) for live media.
    var duration: Double?
    /// Position in seconds at `timestamp`.
    var elapsed: Double?
    /// When `elapsed` was measured, in seconds since 1970.
    var timestamp: Double?
    var playbackRate: Double?
    var playing: Bool = false
    var prohibitsSkip: Bool = false
    /// Whether the app accepts "seek to position": true or false if the app lists its
    /// commands, nil if it doesn't list them.
    var seekCommandEnabled: Bool?

    /// MediaRemote's command number for "seek to playback position".
    static let seekCommandID = 24

    /// Identifies the track, to notice when it changes. Built from what the app reports
    /// rather than an ID, because some apps don't keep their IDs stable.
    var trackID: String {
        let length = duration.map { String(Int($0.rounded())) } ?? "-"
        return [bundleIdentifier ?? "", title ?? "", artist ?? "", album ?? "", length]
            .joined(separator: "\u{1F}")
    }

    /// True if the media has a length that can be scrubbed through.
    var hasLength: Bool {
        guard let duration else { return false }
        return duration.isFinite && duration > 0
    }

    /// True if jumping is allowed: it has a length, isn't marked as unskippable, and the
    /// app doesn't say it refuses to seek.
    var canSeek: Bool {
        hasLength && elapsed != nil && !prohibitsSkip && seekCommandEnabled != false
    }

    /// The position right now: the reported position plus the time since it was measured
    /// times the playback rate (0 while paused). Never below 0 or past the end.
    func position(atEpoch now: Double) -> Double? {
        guard let elapsed else { return nil }
        var position = elapsed
        if playing, let timestamp {
            let rate = playbackRate ?? 1
            position += max(0, now - timestamp) * rate
        }
        position = max(0, position)
        if let duration, hasLength {
            position = min(position, duration)
        }
        return position
    }

    /// What a scrub starting now would work with.
    func gestureStart(atEpoch now: Double) -> MediaStart {
        guard canSeek, let duration, let position = position(atEpoch: now) else { return .cantSkip }
        let rate = playing ? (playbackRate ?? 1) : 0
        return .seekable(MediaTrack(trackID: trackID, position: position, duration: duration, rate: rate))
    }

    // MARK: - Reading the stream

    /// One line of output from the adapter's stream.
    enum StreamLine: Equatable {
        /// New now-playing information; nil means nothing is playing.
        case update(NowPlaying?)
        /// Anything else (unknown type, or not JSON).
        case ignored
    }

    /// Reads one line of `stream --no-diff --micros` output:
    /// `{"type":"data","diff":false,"payload":{...}}`.
    static func parse(line: Data) -> StreamLine {
        guard let object = try? JSONSerialization.jsonObject(with: line, options: [.fragmentsAllowed]),
              let message = object as? [String: Any],
              message["type"] as? String == "data" else { return .ignored }
        // Only full updates are understood (the stream is started with --no-diff).
        if (message["diff"] as? Bool) == true { return .ignored }
        guard let payload = message["payload"] as? [String: Any] else {
            // null payload: nothing is playing.
            return .update(nil)
        }
        return .update(NowPlaying(payload: payload))
    }

    /// Builds the state from a payload; nil if it doesn't describe any media.
    init?(payload: [String: Any]) {
        func seconds(_ key: String) -> Double? {
            (payload[key] as? NSNumber).map { $0.doubleValue / 1_000_000 }
        }
        bundleIdentifier = payload["bundleIdentifier"] as? String
        title = payload["title"] as? String
        artist = payload["artist"] as? String
        album = payload["album"] as? String
        duration = seconds("durationMicros")
        elapsed = seconds("elapsedTimeMicros")
        timestamp = seconds("timestampEpochMicros")
        playbackRate = (payload["playbackRate"] as? NSNumber)?.doubleValue
        playing = (payload["playing"] as? NSNumber)?.boolValue ?? false
        prohibitsSkip = (payload["prohibitsSkip"] as? NSNumber)?.boolValue ?? false
        if let commands = payload["supportedCommands"] as? [[String: Any]] {
            let seek = commands.first { ($0["id"] as? NSNumber)?.intValue == Self.seekCommandID }
            seekCommandEnabled = seek.map { ($0["enabled"] as? NSNumber)?.boolValue ?? true } ?? false
        }
        // An empty payload (no title, no length, no position) means nothing is playing.
        if title == nil && duration == nil && elapsed == nil && bundleIdentifier == nil {
            return nil
        }
    }

    init(bundleIdentifier: String? = nil, title: String? = nil, artist: String? = nil,
         album: String? = nil, duration: Double? = nil, elapsed: Double? = nil,
         timestamp: Double? = nil, playbackRate: Double? = nil, playing: Bool = false,
         prohibitsSkip: Bool = false, seekCommandEnabled: Bool? = nil) {
        self.bundleIdentifier = bundleIdentifier
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.elapsed = elapsed
        self.timestamp = timestamp
        self.playbackRate = playbackRate
        self.playing = playing
        self.prohibitsSkip = prohibitsSkip
        self.seekCommandEnabled = seekCommandEnabled
    }
}

/// The media a scrub works on, captured when the finger lands.
nonisolated struct MediaTrack: Equatable, Sendable {
    let trackID: String
    /// Position in seconds when the scrub started.
    let position: Double
    /// Length in seconds.
    let duration: Double
    /// How fast the position moves on its own (1 while playing, 0 while paused).
    let rate: Double
}

/// What a scrub can do, decided when the finger lands.
nonisolated enum MediaStart: Equatable, Sendable {
    /// The media adapter isn't running (failed, or the app is starting up).
    case unavailable
    case nothingPlaying
    /// Live media, no length, or the app doesn't allow skipping.
    case cantSkip
    case seekable(MediaTrack)
}

/// Text for the media pill.
nonisolated enum MediaTimeText {
    /// "1:24 / 3:50", or "1:02:10 / 2:05:00" when the media is an hour or longer.
    static func text(position: Double, duration: Double) -> String {
        let showHours = duration >= 3600
        return "\(format(position, showHours: showHours)) / \(format(duration, showHours: showHours))"
    }

    static func format(_ seconds: Double, showHours: Bool) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds.rounded(.down))) : 0
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        let twoDigits = { (value: Int) in value < 10 ? "0\(value)" : "\(value)" }
        if showHours {
            return "\(hours):\(twoDigits(minutes)):\(twoDigits(secs))"
        }
        return "\(total / 60):\(twoDigits(secs))"
    }
}
