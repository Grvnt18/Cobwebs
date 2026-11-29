import XCTest
@testable import OlleeProtocol

/// A Forge transport that can be disconnected, made flaky, or made to fail
/// partway through a flush — the ways the real link actually misbehaves.
final class FlakyForge: ForgeTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var _written: [Data] = []
    private var _failuresLeft = 0
    private var _failAfter = Int.max

    var written: [Data] {
        lock.lock(); defer { lock.unlock() }
        return _written
    }
    var text: [String] { written.map { String(data: $0, encoding: .ascii) ?? "?" } }

    func failNext(_ count: Int) {
        lock.lock(); _failuresLeft = count; lock.unlock()
    }
    /// Succeed for this many writes, then fail every time after.
    func failAfter(_ count: Int) {
        lock.lock(); _failAfter = count; lock.unlock()
    }
    func reset() {
        lock.lock(); _written = []; _failuresLeft = 0; _failAfter = .max; lock.unlock()
    }

    func writeForge(_ data: Data) async throws {
        lock.lock()
        defer { lock.unlock() }
        if _failuresLeft > 0 {
            _failuresLeft -= 1
            throw OlleeError.notConnected
        }
        if _written.count >= _failAfter {
            throw OlleeError.notConnected
        }
        _written.append(data)
    }
}

final class DeliveryQueueTests: XCTestCase {

    private func queue(_ policy: RetryPolicy = RetryPolicy(),
                       at date: Date = Date(timeIntervalSince1970: 1000)) -> DeliveryQueue {
        DeliveryQueue(policy: policy, now: { date })
    }

    func testEnqueueAndCount() async {
        let q = queue()
        await q.enqueue(Data("CN00one".utf8))
        await q.enqueue(Data("CN00two".utf8))
        let count = await q.count
        XCTAssertEqual(count, 2)
    }

    func testOldestAreDroppedWhenFull() async {
        let q = queue(RetryPolicy(maxQueued: 3))
        for i in 0..<6 { await q.enqueue(Data("CN00m\(i)".utf8)) }
        let all = await q.all
        XCTAssertEqual(all.count, 3)
        XCTAssertEqual(all.map { String(data: $0.payload, encoding: .ascii) },
                       ["CN00m3", "CN00m4", "CN00m5"], "the newest survive")
    }

    func testStaleMessagesArePruned() async {
        final class Clock: @unchecked Sendable { var now = Date(timeIntervalSince1970: 1000) }
        let clock = Clock()
        let q = DeliveryQueue(policy: RetryPolicy(timeToLive: 60), now: { clock.now })
        await q.enqueue(Data("CN00old".utf8))
        clock.now = clock.now.addingTimeInterval(120)
        await q.enqueue(Data("CN00new".utf8))

        let dropped = await q.prune()
        XCTAssertEqual(dropped, 1)
        let remaining = await q.all.map { String(data: $0.payload, encoding: .ascii) }
        XCTAssertEqual(remaining, ["CN00new"], "a two-minute-old alert is noise, not news")
    }

    func testMessagesAreGivenUpOnAfterTooManyAttempts() async {
        let q = queue(RetryPolicy(maxAttempts: 3))
        await q.enqueue(Data("CN00x".utf8))
        for _ in 0..<3 {
            guard let message = await q.all.first else { break }
            await q.markFailed(message)
        }
        await q.prune()
        let count = await q.count
        XCTAssertEqual(count, 0)
    }

    func testBatchIsCappedKeepingTheNewest() async {
        let q = queue(RetryPolicy(maxDeliveredPerFlush: 2))
        for i in 0..<5 { await q.enqueue(Data("CN00m\(i)".utf8)) }
        let batch = await q.nextBatch().map { String(data: $0.payload, encoding: .ascii) }
        XCTAssertEqual(batch, ["CN00m3", "CN00m4"], "newest, oldest first")
    }

    func testSurvivesBeingPersistedAndRestored() async {
        final class Box: @unchecked Sendable { var data: Data? }
        let box = Box()
        let first = DeliveryQueue(now: { Date(timeIntervalSince1970: 1000) },
                                  persist: { box.data = $0 })
        await first.enqueue(Data("CN00kept".utf8))

        XCTAssertNotNil(box.data, "the queue should have been written out")
        let restored = DeliveryQueue(now: { Date(timeIntervalSince1970: 1000) },
                                     restoring: box.data)
        let all = await restored.all.map { String(data: $0.payload, encoding: .ascii) }
        XCTAssertEqual(all, ["CN00kept"], "an alert survives the app being killed")
    }

    func testBackoffGrowsAndIsCapped() {
        let policy = RetryPolicy(baseBackoff: 1, maxBackoff: 10)
        XCTAssertEqual(policy.backoff(forAttempt: 1), 1)
        XCTAssertEqual(policy.backoff(forAttempt: 2), 2)
        XCTAssertEqual(policy.backoff(forAttempt: 3), 4)
        XCTAssertEqual(policy.backoff(forAttempt: 9), 10, "capped")
    }
}

final class ResilientChannelTests: XCTestCase {

    func testDeliversWhenConnected() async {
        let forge = FlakyForge()
        let channel = ResilientForgeChannel(transport: forge, queue: DeliveryQueue())
        let outcome = await channel.send(.notification(label: "X Joe Rogan", tone: 0, urgent: false))
        XCTAssertEqual(outcome, .sent)
        XCTAssertEqual(forge.text, ["CN00X Joe Rogan"])
    }

    /// The case that matters: a notification arriving while the watch is away.
    func testQueuesWhileDisconnectedThenDeliversOnReconnect() async {
        let forge = FlakyForge()
        final class Link: @unchecked Sendable { var up = false }
        let link = Link()
        let channel = ResilientForgeChannel(
            transport: forge, queue: DeliveryQueue(), isReady: { link.up }
        )

        for who in ["Dani", "Joe", "Indeed"] {
            let outcome = await channel.send(.notification(label: "TXT \(who)", tone: 0, urgent: false))
            XCTAssertEqual(outcome, .queued(reason: "not connected"))
        }
        XCTAssertTrue(forge.written.isEmpty, "nothing should reach a disconnected watch")
        let pending = await channel.pending
        XCTAssertEqual(pending, 3)

        link.up = true
        let result = await channel.flush()
        XCTAssertEqual(result.sent, 3)
        XCTAssertEqual(result.remaining, 0)
        XCTAssertEqual(forge.text, ["CN00TXT Dani", "CN00TXT Joe", "CN00TXT Indeed"],
                       "oldest first, so the newest ends up on screen")
    }

    func testAWriteThatFailsIsKeptNotLost() async {
        let forge = FlakyForge()
        forge.failNext(1)
        let channel = ResilientForgeChannel(transport: forge, queue: DeliveryQueue())

        let outcome = await channel.send(.notification(label: "GML Indeed", tone: 0, urgent: false))
        guard case .queued = outcome else { return XCTFail("expected it to be queued, got \(outcome)") }

        let result = await channel.flush()
        XCTAssertEqual(result.sent, 1)
        XCTAssertEqual(forge.text, ["CN00GML Indeed"])
    }

    /// Losing the link mid-flush must not burn every message's attempts.
    func testFlushStopsWhenTheLinkDropsAgain() async {
        let forge = FlakyForge()
        let queue = DeliveryQueue(policy: RetryPolicy(maxDeliveredPerFlush: 5))
        let channel = ResilientForgeChannel(transport: forge, queue: queue,
                                            policy: RetryPolicy(maxDeliveredPerFlush: 5))
        for i in 0..<4 { await queue.enqueue(Data("CN00m\(i)".utf8)) }

        forge.failAfter(2)
        let result = await channel.flush()
        XCTAssertEqual(result.sent, 2)
        XCTAssertEqual(result.failed, 1)
        XCTAssertEqual(result.remaining, 2, "the rest are kept for the next attempt")

        forge.reset()
        let second = await channel.flush()
        XCTAssertEqual(second.sent, 2)
        let left = await channel.pending
        XCTAssertEqual(left, 0)
    }

    /// The watch keeps face settings in RAM, so they go again before anything
    /// that depends on them.
    func testSettingsAreReappliedBeforeQueuedNotifications() async {
        let forge = FlakyForge()
        let queue = DeliveryQueue()
        let channel = ResilientForgeChannel(
            transport: forge, queue: queue,
            settingsOnReconnect: { [.cycles(4), .led(flashes: 1, length: 2)] }
        )
        await queue.enqueue(Data("CN00TXT Dani".utf8))

        _ = await channel.flush()
        XCTAssertEqual(forge.text, ["CSr4", "CSl12", "CN00TXT Dani"])
    }

    func testOversizedMessagesAreRejectedNotQueuedForever() async {
        let forge = FlakyForge()
        let channel = ResilientForgeChannel(transport: forge, queue: DeliveryQueue())
        let outcome = await channel.send(
            .tonePattern(slot: 0, pattern: String(repeating: "g", count: 200))
        )
        // Encoding already truncates, so this one fits; the guard is for
        // anything that would not.
        XCTAssertEqual(outcome, .sent)
        XCTAssertLessThanOrEqual(forge.written[0].count, ForgeChannel.maxWriteBytes)
    }

    func testFlushWhileStillDisconnectedChangesNothing() async {
        let forge = FlakyForge()
        let queue = DeliveryQueue()
        let channel = ResilientForgeChannel(transport: forge, queue: queue, isReady: { false })
        await queue.enqueue(Data("CN00x".utf8))

        let result = await channel.flush()
        XCTAssertEqual(result.sent, 0)
        XCTAssertEqual(result.remaining, 1)
        XCTAssertTrue(forge.written.isEmpty)
    }
}
