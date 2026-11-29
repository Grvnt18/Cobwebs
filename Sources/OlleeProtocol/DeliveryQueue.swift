import Foundation

/// A notification that has not reached the watch yet.
public struct QueuedMessage: Codable, Equatable {
    public let payload: Data
    public let createdAt: Date
    public var attempts: Int

    public init(payload: Data, createdAt: Date, attempts: Int = 0) {
        self.payload = payload
        self.createdAt = createdAt
        self.attempts = attempts
    }
}

/// How hard to try, and when to give up.
public struct RetryPolicy: Equatable {
    /// Drop a message older than this rather than buzzing about something stale.
    public var timeToLive: TimeInterval
    /// Give up on a message after this many failed sends.
    public var maxAttempts: Int
    /// Hold at most this many; the oldest are dropped first.
    public var maxQueued: Int
    /// Send at most this many per flush, keeping the newest. Twenty buzzes
    /// after a long disconnection is worse than missing eighteen of them.
    public var maxDeliveredPerFlush: Int
    /// First backoff step; doubles up to `maxBackoff`.
    public var baseBackoff: TimeInterval
    public var maxBackoff: TimeInterval

    public init(
        timeToLive: TimeInterval = 300,
        maxAttempts: Int = 5,
        maxQueued: Int = 20,
        maxDeliveredPerFlush: Int = 3,
        baseBackoff: TimeInterval = 1,
        maxBackoff: TimeInterval = 30
    ) {
        self.timeToLive = timeToLive
        self.maxAttempts = maxAttempts
        self.maxQueued = maxQueued
        self.maxDeliveredPerFlush = maxDeliveredPerFlush
        self.baseBackoff = baseBackoff
        self.maxBackoff = maxBackoff
    }

    public func backoff(forAttempt attempt: Int) -> TimeInterval {
        min(maxBackoff, baseBackoff * pow(2, Double(max(0, attempt - 1))))
    }
}

/// Holds notifications the watch has not taken yet, across disconnections and
/// across the app being terminated.
///
/// iOS will kill a backgrounded app, and the watch drops the link when it
/// sleeps, when the Ollee app takes it, and when its radio turns off — so a
/// notification that cannot be delivered now has to survive until it can be.
/// Persistence goes through injected closures so this stays testable and free
/// of any file-system dependency.
public actor DeliveryQueue {
    private var messages: [QueuedMessage] = []
    private let policy: RetryPolicy
    private let now: @Sendable () -> Date
    private let persist: (@Sendable (Data) -> Void)?

    public init(
        policy: RetryPolicy = RetryPolicy(),
        now: @escaping @Sendable () -> Date = { Date() },
        restoring data: Data? = nil,
        persist: (@Sendable (Data) -> Void)? = nil
    ) {
        self.policy = policy
        self.now = now
        self.persist = persist
        if let data, let restored = try? JSONDecoder().decode([QueuedMessage].self, from: data) {
            messages = restored
        }
    }

    public var count: Int { messages.count }
    public var all: [QueuedMessage] { messages }

    public func enqueue(_ payload: Data) {
        messages.append(QueuedMessage(payload: payload, createdAt: now()))
        // Oldest go first: the newest notification is the one worth showing.
        if messages.count > policy.maxQueued {
            messages.removeFirst(messages.count - policy.maxQueued)
        }
        save()
    }

    /// Drop anything too old or too often failed. Returns how many went.
    @discardableResult
    public func prune() -> Int {
        let before = messages.count
        let cutoff = now().addingTimeInterval(-policy.timeToLive)
        messages.removeAll { $0.createdAt < cutoff || $0.attempts >= policy.maxAttempts }
        if messages.count != before { save() }
        return before - messages.count
    }

    /// What to send next, oldest first so the newest lands last and ends up on
    /// screen, capped at the policy's per-flush limit by keeping the newest.
    public func nextBatch() -> [QueuedMessage] {
        prune()
        return Array(messages.suffix(policy.maxDeliveredPerFlush))
    }

    public func markSent(_ message: QueuedMessage) {
        messages.removeAll { $0 == message }
        save()
    }

    public func markFailed(_ message: QueuedMessage) {
        guard let index = messages.firstIndex(of: message) else { return }
        messages[index].attempts += 1
        save()
    }

    public func removeAll() {
        messages.removeAll()
        save()
    }

    private func save() {
        guard let persist, let data = try? JSONEncoder().encode(messages) else { return }
        persist(data)
    }
}
