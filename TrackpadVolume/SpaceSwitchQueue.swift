import Foundation

/// Lines up space switches so quick swipes all count, one switch at a time.
///
/// Pure logic with no system calls, so it can be tested with a fake switcher and clock.
/// The caller:
/// - calls `add(_:now:)` for every completed swipe,
/// - calls `activeSpaceDidChange(now:)` when macOS reports a new space,
/// - calls `tick(now:)` regularly while `isIdle` is false (timeouts, delayed starts),
/// - performs every `.switchNow` it gets back, and calls `switchCouldNotStart()` if the
///   switch wasn't sent (first or last space, shortcut off, error),
/// - calls `clear()` on sleep, quit or when the app is turned off.
///
/// Why one at a time: macOS ignores a space shortcut sent while the previous slide is still
/// animating, so the next one is sent only after the change has been reported.
nonisolated struct SpaceSwitchQueue {
    typealias Direction = GestureEngine.SpaceDirection

    enum Command: Equatable {
        case none
        /// Send the shortcut for this direction now.
        case switchNow(Direction)
    }

    /// The switch that has been sent and not yet reported.
    private(set) var inProgress: (direction: Direction, startedAt: Double)?
    /// Switches waiting their turn, oldest first. Always all the same direction, because an
    /// opposite swipe cancels a waiting one instead of being added.
    private(set) var waiting: [Direction] = []
    /// The next switch may not start before this time (settle delay after a change).
    private var readyAt: Double = -.infinity

    var maxWaiting = GestureConstants.spaceQueueMaxWaiting
    var timeout = GestureConstants.spaceSwitchTimeout
    var settleDelay = GestureConstants.spaceSwitchSettleDelay

    /// True when nothing is in progress or waiting.
    var isIdle: Bool { inProgress == nil && waiting.isEmpty }

    /// A swipe was completed.
    mutating func add(_ direction: Direction, now: Double) -> Command {
        // Opposite swipes cancel out: the newest waiting switch the other way is removed.
        // (The switch already in progress finishes normally.)
        if let last = waiting.last, last != direction {
            waiting.removeLast()
            return .none
        }
        if waiting.count < maxWaiting {
            waiting.append(direction)
        }
        return startNextIfReady(now: now)
    }

    /// macOS reported that the active space changed.
    mutating func activeSpaceDidChange(now: Double) -> Command {
        guard inProgress != nil else {
            // The space was changed another way (keyboard, Mission Control, ...): forget the
            // waiting switches rather than move on from an unexpected place.
            waiting.removeAll()
            return .none
        }
        inProgress = nil
        readyAt = now + settleDelay
        return startNextIfReady(now: now)
    }

    /// Times out a switch that was never reported, and starts a waiting one once allowed.
    mutating func tick(now: Double) -> Command {
        if let current = inProgress, now - current.startedAt > timeout {
            // Failed, or already at the first/last space: clear everything and carry on.
            clear()
            return .none
        }
        return startNextIfReady(now: now)
    }

    /// The switch just handed out wasn't sent (first or last space, shortcut off, error).
    /// Nothing more can usefully happen in that direction, so clear the queue.
    mutating func switchCouldNotStart() {
        clear()
    }

    /// Drops everything (sleep, quit, app turned off, timeout).
    mutating func clear() {
        inProgress = nil
        waiting.removeAll()
        readyAt = -.infinity
    }

    private mutating func startNextIfReady(now: Double) -> Command {
        guard inProgress == nil, !waiting.isEmpty, now >= readyAt else { return .none }
        let next = waiting.removeFirst()
        inProgress = (next, now)
        return .switchNow(next)
    }
}
