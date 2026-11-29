import Foundation

/// Keeps the link from hitting the watch's inactivity watchdog.
///
/// The watch disconnects from any host after **3 minutes without a data
/// exchange**, whatever the settings say. Any message in that window resets
/// the timer — a keep-alive counts.
///
/// "Bluetooth always on" does not change this. It governs BLE *advertising*,
/// so it decides whether the watch can be reconnected to, not how long a live
/// connection survives.
public struct KeepAlivePolicy: Equatable {
    /// The watch's own rule. Not ours to change.
    public var watchdog: TimeInterval
    /// How much earlier than the watchdog to send, to survive a late timer or
    /// a slow write.
    public var margin: TimeInterval
    /// Never send more often than this, however jumpy the caller is.
    public var floor: TimeInterval

    public init(watchdog: TimeInterval = 180, margin: TimeInterval = 60, floor: TimeInterval = 20) {
        self.watchdog = watchdog
        self.margin = margin
        self.floor = floor
    }

    /// How long after the last exchange a keep-alive is due.
    public var interval: TimeInterval {
        max(floor, watchdog - margin)
    }
}

/// Tracks when the link last saw traffic and says when a keep-alive is due.
///
/// Every successful read or write counts, so an app that is already talking to
/// the watch sends no keep-alives at all.
public actor KeepAlive {
    public private(set) var lastExchange: Date
    public private(set) var sentCount = 0

    private let policy: KeepAlivePolicy
    private let send: @Sendable () async throws -> Void

    public init(
        policy: KeepAlivePolicy = KeepAlivePolicy(),
        startingAt: Date,
        send: @escaping @Sendable () async throws -> Void
    ) {
        self.policy = policy
        self.lastExchange = startingAt
        self.send = send
    }

    /// Call after any successful exchange, which defers the next keep-alive.
    public func noteActivity(at date: Date) {
        if date > lastExchange { lastExchange = date }
    }

    /// When a keep-alive must be sent by.
    public var dueAt: Date {
        lastExchange.addingTimeInterval(policy.interval)
    }

    public func isDue(at date: Date) -> Bool {
        date >= dueAt
    }

    /// How long is left before the watch would drop the link.
    public func timeUntilWatchdog(at date: Date) -> TimeInterval {
        lastExchange.addingTimeInterval(policy.watchdog).timeIntervalSince(date)
    }

    /// Send one if it is due. Returns true if it sent.
    ///
    /// A failure leaves `lastExchange` alone, so the next tick tries again
    /// rather than assuming the link is healthy.
    @discardableResult
    public func tickIfDue(at date: Date) async -> Bool {
        guard isDue(at: date) else { return false }
        do {
            try await send()
            lastExchange = date
            sentCount += 1
            return true
        } catch {
            return false
        }
    }
}
