import XCTest
@testable import OlleeProtocol

final class KeepAliveTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1000)

    private func keepAlive(
        _ policy: KeepAlivePolicy = KeepAlivePolicy(),
        failing: Bool = false,
        counter: Counter = Counter()
    ) -> (KeepAlive, Counter) {
        let ka = KeepAlive(policy: policy, startingAt: start) {
            counter.bump()
            if failing { throw OlleeError.notConnected }
        }
        return (ka, counter)
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func bump() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    /// The watch disconnects after 3 minutes of silence, so the default sends
    /// with a minute to spare.
    func testDefaultIntervalSitsUnderTheWatchdog() {
        let policy = KeepAlivePolicy()
        XCTAssertEqual(policy.watchdog, 180)
        XCTAssertEqual(policy.interval, 120)
        XCTAssertLessThan(policy.interval, policy.watchdog)
    }

    func testFloorStopsAnAbsurdlyTightInterval() {
        let policy = KeepAlivePolicy(watchdog: 180, margin: 175, floor: 20)
        XCTAssertEqual(policy.interval, 20)
    }

    func testNothingIsSentBeforeItIsDue() async {
        let (ka, counter) = keepAlive()
        let sent = await ka.tickIfDue(at: start.addingTimeInterval(119))
        XCTAssertFalse(sent)
        XCTAssertEqual(counter.count, 0)
    }

    func testOneIsSentWhenDue() async {
        let (ka, counter) = keepAlive()
        let sent = await ka.tickIfDue(at: start.addingTimeInterval(120))
        XCTAssertTrue(sent)
        XCTAssertEqual(counter.count, 1)
    }

    /// An app already talking to the watch should send no keep-alives at all.
    func testOrdinaryTrafficDefersTheKeepAlive() async {
        let (ka, counter) = keepAlive()
        for second in stride(from: 30, through: 300, by: 30) {
            await ka.noteActivity(at: start.addingTimeInterval(Double(second)))
            _ = await ka.tickIfDue(at: start.addingTimeInterval(Double(second)))
        }
        XCTAssertEqual(counter.count, 0, "traffic every 30 s needs no keep-alive")
    }

    func testSendingResetsTheClock() async {
        let (ka, counter) = keepAlive()
        _ = await ka.tickIfDue(at: start.addingTimeInterval(120))
        let again = await ka.tickIfDue(at: start.addingTimeInterval(180))
        XCTAssertFalse(again, "the send already reset the timer")
        XCTAssertEqual(counter.count, 1)

        let later = await ka.tickIfDue(at: start.addingTimeInterval(240))
        XCTAssertTrue(later)
        XCTAssertEqual(counter.count, 2)
    }

    /// A failed keep-alive must not be mistaken for a healthy link.
    func testAFailedSendIsRetriedNextTick() async {
        let (ka, counter) = keepAlive(failing: true)
        let first = await ka.tickIfDue(at: start.addingTimeInterval(120))
        XCTAssertFalse(first)
        let second = await ka.tickIfDue(at: start.addingTimeInterval(125))
        XCTAssertFalse(second)
        XCTAssertEqual(counter.count, 2, "it tried both times")
        let due = await ka.dueAt
        XCTAssertEqual(due, start.addingTimeInterval(120), "still overdue")
    }

    func testTimeUntilWatchdogCountsDown() async {
        let (ka, _) = keepAlive()
        let left = await ka.timeUntilWatchdog(at: start.addingTimeInterval(150))
        XCTAssertEqual(left, 30, accuracy: 0.001)
    }

    func testActivityInThePastDoesNotPullTheDeadlineBack() async {
        let (ka, _) = keepAlive()
        await ka.noteActivity(at: start.addingTimeInterval(100))
        await ka.noteActivity(at: start.addingTimeInterval(50))
        let due = await ka.dueAt
        XCTAssertEqual(due, start.addingTimeInterval(220))
    }

    /// A sixty-second margin still leaves room if a tick runs late.
    func testALateTickStillBeatsTheWatchdog() async {
        let (ka, counter) = keepAlive()
        let sent = await ka.tickIfDue(at: start.addingTimeInterval(170))
        XCTAssertTrue(sent)
        XCTAssertEqual(counter.count, 1)
        XCTAssertLessThan(170.0, KeepAlivePolicy().watchdog)
    }
}
