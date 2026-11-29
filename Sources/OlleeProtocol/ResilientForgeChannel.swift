import Foundation

/// Sending a notification with the link's unreliability designed in.
///
/// The watch drops Bluetooth when it sleeps, when the Ollee app takes the
/// link, and whenever its radio is off — which, unless "Bluetooth always on"
/// is enabled on the watch, is most of the time. A notification that arrives
/// during any of that must not simply vanish.
///
/// `send` never throws. It delivers if it can and queues if it cannot.
public actor ResilientForgeChannel {

    public enum Outcome: Equatable {
        case sent
        /// Could not deliver now; held for the next flush.
        case queued(reason: String)
        /// Rejected outright — too large, so retrying would not help.
        case rejected(reason: String)
    }

    public struct FlushResult: Equatable {
        public var sent: Int
        public var failed: Int
        public var remaining: Int
        public var dropped: Int
    }

    private let transport: ForgeTransport
    private let queue: DeliveryQueue
    private let policy: RetryPolicy
    private let isReady: @Sendable () -> Bool
    /// Messages to re-send before anything else once the link is back. The
    /// watch keeps face settings in RAM only, so they do not survive a drop.
    private let settingsOnReconnect: @Sendable () -> [ForgeMessage]

    public init(
        transport: ForgeTransport,
        queue: DeliveryQueue,
        policy: RetryPolicy = RetryPolicy(),
        isReady: @escaping @Sendable () -> Bool = { true },
        settingsOnReconnect: @escaping @Sendable () -> [ForgeMessage] = { [] }
    ) {
        self.transport = transport
        self.queue = queue
        self.policy = policy
        self.isReady = isReady
        self.settingsOnReconnect = settingsOnReconnect
    }

    /// Deliver now, or hold it until the watch is reachable.
    @discardableResult
    public func send(_ message: ForgeMessage) async -> Outcome {
        let payload = message.encoded()
        guard payload.count <= ForgeChannel.maxWriteBytes else {
            return .rejected(reason: "over the \(ForgeChannel.maxWriteBytes)-byte write limit")
        }
        guard isReady() else {
            await queue.enqueue(payload)
            return .queued(reason: "not connected")
        }
        do {
            try await transport.writeForge(payload)
            return .sent
        } catch {
            await queue.enqueue(payload)
            return .queued(reason: "\(error)")
        }
    }

    /// Send what is waiting. Call on reconnect, and when the app returns to
    /// the foreground.
    @discardableResult
    public func flush() async -> FlushResult {
        let dropped = await queue.prune()
        guard isReady() else {
            return FlushResult(sent: 0, failed: 0, remaining: await queue.count, dropped: dropped)
        }

        // Settings first: a face that came back with default settings would
        // alert wrongly for everything that follows.
        for message in settingsOnReconnect() {
            try? await transport.writeForge(message.encoded())
        }

        var sent = 0
        var failed = 0
        for message in await queue.nextBatch() {
            guard isReady() else { break }
            do {
                try await transport.writeForge(message.payload)
                await queue.markSent(message)
                sent += 1
            } catch {
                await queue.markFailed(message)
                failed += 1
                // The link has most likely gone again; stop rather than
                // burning attempts on every queued message at once.
                break
            }
        }
        return FlushResult(sent: sent, failed: failed,
                           remaining: await queue.count, dropped: dropped)
    }

    public var pending: Int {
        get async { await queue.count }
    }

    public func discardPending() async {
        await queue.removeAll()
    }
}
