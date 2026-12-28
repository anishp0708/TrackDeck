import Foundation

/// What the play/pause pill shows after a double tap.
nonisolated enum PlayPauseResult: Equatable, Sendable {
    /// The media was reported playing after the toggle.
    case playing
    /// The media was reported paused after the toggle.
    case paused
    /// Toggled, but the new state couldn't be read ("Play/Pause").
    case unknown
    /// The media helper says nothing is playing or paused: nothing was sent.
    case nothingPlaying
}

/// How a command sent through the media helper went.
nonisolated enum HelperCommandOutcome: Equatable, Sendable {
    /// It exited normally: the command was sent.
    case sent
    /// It couldn't start, or refused before sending (the helper only exits with an error
    /// when nothing was sent).
    case notSent
    /// It took too long and was stopped: it may or may not have been sent.
    case unknown
}

/// Decides how to toggle play/pause for one double tap, and what the pill should say.
/// Pure logic with no system calls, so it can be tested.
///
/// - With the media helper running: nothing playing or paused shows "Nothing playing" and
///   sends nothing (so the Music app never opens by surprise). Otherwise it sends the
///   helper's toggle command, and if the helper says it sent nothing, presses the system
///   Play/Pause key instead. Never both.
/// - Without the helper: presses the system Play/Pause key.
/// - The pill says "Playing" or "Paused" only once the helper reports the new state;
///   if that can't be read, it says "Play/Pause".
nonisolated struct PlayPauseToggle {
    /// What the caller should do.
    enum Effect: Equatable {
        /// Send the toggle command through the media helper, then call `helperFinished`.
        case sendToHelper
        /// Press the system Play/Pause media key.
        case pressMediaKey
        /// Show the pill.
        case show(PlayPauseResult)
    }

    /// MediaRemote's command number for "toggle play/pause" (kMRTogglePlayPause).
    static let toggleCommand = 2

    /// A toggle waiting to be confirmed by the helper's report.
    private struct Pending {
        /// Whether the media was playing before the toggle.
        let wasPlaying: Bool
        /// Set once the helper command has finished: give up waiting at this time.
        var deadline: Double?
    }

    private var pending: Pending?

    /// How long to wait for the new state after the command finished (seconds).
    var confirmWindow = GestureConstants.playPauseConfirmWindow

    /// True while a toggle is waiting for its result.
    var isWaiting: Bool { pending != nil }

    /// A double tap completed.
    mutating func doubleTap(helperRunning: Bool, nowPlaying: NowPlaying?) -> [Effect] {
        // The previous toggle is still finishing: one at a time.
        guard pending == nil else { return [] }
        guard helperRunning else {
            // No helper: the media key is the only way, and its result can't be read.
            return [.pressMediaKey, .show(.unknown)]
        }
        guard let nowPlaying else {
            return [.show(.nothingPlaying)]
        }
        pending = Pending(wasPlaying: nowPlaying.playing)
        return [.sendToHelper]
    }

    /// The helper's command finished.
    mutating func helperFinished(_ outcome: HelperCommandOutcome, now: Double) -> [Effect] {
        // Already confirmed (or cleared): nothing more to do, and never a second toggle.
        guard var waiting = pending, waiting.deadline == nil else { return [] }
        waiting.deadline = now + confirmWindow
        pending = waiting
        // Only when the helper is sure it sent nothing is the media key pressed instead.
        return outcome == .notSent ? [.pressMediaKey] : []
    }

    /// The helper reported what's playing.
    mutating func reported(_ nowPlaying: NowPlaying?) -> [Effect] {
        guard let waiting = pending, let nowPlaying, nowPlaying.playing != waiting.wasPlaying else { return [] }
        pending = nil
        return [.show(nowPlaying.playing ? .playing : .paused)]
    }

    /// Gives up waiting for the new state once the deadline has passed.
    mutating func tick(now: Double) -> [Effect] {
        guard let deadline = pending?.deadline, now >= deadline else { return [] }
        pending = nil
        return [.show(.unknown)]
    }

    /// Forgets a waiting toggle (sleep, quit, helper stopped).
    mutating func clear() {
        pending = nil
    }
}
