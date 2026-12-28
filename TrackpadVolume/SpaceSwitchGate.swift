import Foundation

/// Lets one space switch run at a time, and drops any swipe made while one is running.
///
/// Pure logic with no system calls, so it can be tested with a fake clock. The caller:
/// - calls `request(_:now:)` for every completed swipe and switches only if it returns true,
/// - calls `switchCouldNotStart()` if that switch wasn't sent (first or last space, shortcut
///   off, error), so the next swipe works at once,
/// - calls `activeSpaceDidChange()` when macOS reports a new space,
/// - calls `reset()` on sleep, quit or when the app is turned off.
///
/// Why: macOS ignores a space shortcut sent while the previous slide is still animating.
/// Nothing is ever saved for later: a swipe during a switch simply does nothing.
nonisolated struct SpaceSwitchGate {
    typealias Direction = GestureEngine.SpaceDirection

    /// The switch that has been sent and not yet reported, and when it was sent.
    private(set) var inProgress: (direction: Direction, startedAt: Double)?

    var timeout = GestureConstants.spaceSwitchTimeout

    /// True while a switch is running (sent, not yet reported, and not timed out).
    func isBusy(now: Double) -> Bool {
        guard let current = inProgress else { return false }
        return now - current.startedAt <= timeout
    }

    /// A swipe was completed. Returns true if it should switch now (and marks the switch as
    /// running); false if another switch is still running, in which case it's ignored.
    mutating func request(_ direction: Direction, now: Double) -> Bool {
        // A switch that was never reported within the timeout no longer blocks anything.
        guard !isBusy(now: now) else { return false }
        inProgress = (direction, now)
        return true
    }

    /// macOS reported that the active space changed: the next swipe works right away.
    mutating func activeSpaceDidChange() {
        inProgress = nil
    }

    /// The switch just allowed wasn't sent: the next swipe works right away.
    mutating func switchCouldNotStart() {
        inProgress = nil
    }

    /// Forgets any running switch (sleep, quit, app turned off).
    mutating func reset() {
        inProgress = nil
    }
}
