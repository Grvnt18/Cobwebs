import XCTest
@testable import OlleeProtocol

/// A stand-in watch: parses requests, answers each on target + 0x20, and
/// records the conversation so the sequence can be asserted.
final class MockWatch: WatchTransport, @unchecked Sendable {
    private var notify: (@Sendable (Data) -> Void)?
    private var reassembler = Reassembler()
    private let lock = NSLock()

    var received: [Frame] = []
    var storedVersion = FaceVersion(major: 2, minor: 7)
    var storedName = "OldFace"
    var assembledScript = Data()
    /// The slot byte of every chunk received.
    var chunkSlots: [UInt8] = []
    /// Targets to leave unanswered, to exercise timeout handling.
    var silentTargets: Set<UInt8> = []
    /// Split replies into pieces this size, to exercise reassembly.
    var notifyChunkSize = 20

    func setNotifyHandler(_ handler: @escaping @Sendable (Data) -> Void) {
        notify = handler
    }

    func write(_ data: Data) async throws {
        lock.lock()
        let frames = reassembler.ingest(data)
        lock.unlock()
        for frame in frames {
            lock.lock()
            received.append(frame)
            lock.unlock()
            guard !silentTargets.contains(frame.target) else { continue }
            if let reply = reply(to: frame) {
                send(reply.encoded())
            }
        }
    }

    private func reply(to frame: Frame) -> Frame? {
        let bytes = [UInt8](frame.payload)
        switch frame.target {
        case Target.probe:
            return Frame(target: frame.replyTarget)
        case Target.readName:
            return Frame(target: frame.replyTarget, payload: encodeFaceName(storedName) ?? Data())
        case Target.readVersion:
            return Frame(target: frame.replyTarget,
                         payload: Data([storedVersion.major, storedVersion.minor]))
        case Target.setName:
            if bytes.count >= 21 {
                storedName = decodeSlotName(Data(bytes[1...]))
            }
            return Frame(target: frame.replyTarget)
        case Target.setVersion:
            if bytes.count >= 3 {
                storedVersion = FaceVersion(major: bytes[1], minor: bytes[2])
            }
            return Frame(target: frame.replyTarget)
        case Target.chunk:
            guard bytes.count > 5 else { return Frame(target: frame.replyTarget) }
            let index = Int(bytes[1]) << 8 | Int(bytes[2])
            let total = Int(bytes[3]) << 8 | Int(bytes[4])
            lock.lock()
            chunkSlots.append(bytes[0])
            assembledScript.append(Data(bytes[5...]))
            let done = assembledScript.count >= total
            lock.unlock()
            // As the watch does: [done, next index hi, next index lo].
            let next = index + 1
            return Frame(target: frame.replyTarget,
                         payload: done ? Data([1, 0, 0])
                                       : Data([0, UInt8(next >> 8), UInt8(next & 0xFF)]))
        default:
            return nil
        }
    }

    private func send(_ data: Data) {
        guard let notify else { return }
        for start in stride(from: 0, to: data.count, by: notifyChunkSize) {
            let end = min(start + notifyChunkSize, data.count)
            notify(data.subdata(in: start..<end))
        }
    }
}

final class InstallSequenceTests: XCTestCase {

    func testInstallSendsCorrectSequence() async throws {
        let watch = MockWatch()
        let installer = FaceInstaller(session: WatchSession(transport: watch))
        let script = Data((0..<450).map { UInt8($0 % 251) })

        var steps: [FaceInstaller.Progress] = []
        let version = try await installer.install(
            script: script, name: "Dice", to: .b
        ) { steps.append($0) }

        // Version read as 2.7, so the install lands on 2.8.
        XCTAssertEqual(version, FaceVersion(major: 2, minor: 8))

        let targets = watch.received.map(\.target)
        XCTAssertEqual(targets.prefix(4), [
            Target.probe, Target.readVersion, Target.setName, Target.setVersion
        ])
        // 450 bytes at 200 per chunk is 3 chunks.
        XCTAssertEqual(targets.filter { $0 == Target.chunk }.count, 3)

        // The watch reassembled exactly what was sent.
        XCTAssertEqual(watch.assembledScript, script)
        XCTAssertEqual(watch.storedName, "Dice")
        XCTAssertEqual(watch.storedVersion, FaceVersion(major: 2, minor: 8))
        XCTAssertEqual(steps.last, .done(FaceVersion(major: 2, minor: 8)))
    }

    func testInstallAddressesTheRequestedSlot() async throws {
        let watch = MockWatch()
        let installer = FaceInstaller(session: WatchSession(transport: watch))

        _ = try await installer.install(script: Data([0x41, 0x42]), name: "X", to: .d)

        let setName = watch.received.first { $0.target == Target.setName }
        XCTAssertEqual([UInt8](setName!.payload)[0], Slot.d.rawValue)
    }

    /// Regression: chunks carried slot 0 whatever the target, so a Forge C
    /// install wrote its code into Forge A on real hardware.
    func testEveryChunkCarriesTheTargetSlot() async throws {
        let watch = MockWatch()
        let installer = FaceInstaller(session: WatchSession(transport: watch))
        let script = Data(repeating: 0x41, count: 450)

        _ = try await installer.install(script: script, name: "Coin", to: .c)

        XCTAssertEqual(watch.chunkSlots.count, 3)
        XCTAssertEqual(Set(watch.chunkSlots), [Slot.c.rawValue],
                       "every chunk must name slot C, not A")
    }

    func testRejectsOversizedScript() async {
        let watch = MockWatch()
        let installer = FaceInstaller(session: WatchSession(transport: watch))
        let tooBig = Data(repeating: 0x20, count: FaceLimits.maxScriptBytes + 1)

        do {
            _ = try await installer.install(script: tooBig, name: "Big", to: .a)
            XCTFail("expected a rejection")
        } catch {
            XCTAssertEqual(error as? OlleeError, .scriptTooLarge(bytes: 8159))
        }
        XCTAssertTrue(watch.received.isEmpty, "nothing should reach the watch")
    }

    func testRejectsEmptyScript() async {
        let watch = MockWatch()
        let installer = FaceInstaller(session: WatchSession(transport: watch))
        do {
            _ = try await installer.install(script: Data(), name: "Empty", to: .a)
            XCTFail("expected a rejection")
        } catch {
            XCTAssertEqual(error as? OlleeError, .scriptEmpty)
        }
    }

    func testSilentWatchTimesOut() async {
        let watch = MockWatch()
        watch.silentTargets = [Target.probe]
        let installer = FaceInstaller(session: WatchSession(transport: watch))

        do {
            _ = try await installer.install(script: Data([0x01]), name: "X", to: .a)
            XCTFail("expected a timeout")
        } catch {
            XCTAssertEqual(error as? OlleeError, .noReply(target: Target.probe))
        }
    }

    func testReadAllSlots() async throws {
        let watch = MockWatch()
        let installer = FaceInstaller(session: WatchSession(transport: watch))

        let slots = try await installer.readAllSlots()
        XCTAssertEqual(slots.count, 4)
        XCTAssertEqual(slots.map(\.slot), [.a, .b, .c, .d])
        XCTAssertEqual(slots[0].name, "OldFace")
        XCTAssertEqual(slots[0].version, FaceVersion(major: 2, minor: 7))
    }
}

/// Regression tests for two bugs found by running the suite rather than
/// reasoning about it.
final class SessionTimingTests: XCTestCase {

    /// The reply used to be dropped when it arrived before `write` returned,
    /// because the waiter was installed after the write.
    func testInstantReplyIsNotMissed() async throws {
        let watch = MockWatch()
        watch.notifyChunkSize = 512  // whole frame, synchronously, in one piece
        let session = WatchSession(transport: watch)

        let reply = try await session.request(target: Target.probe, timeout: 2)
        XCTAssertEqual(reply.target, 0x59)
    }

    /// Notifications used to be processed on unordered Tasks, so the pieces of
    /// one frame could reach the reassembler backwards. One byte at a time is
    /// the harshest version of that.
    func testSingleByteNotificationsStayOrdered() async throws {
        let watch = MockWatch()
        watch.notifyChunkSize = 1
        let installer = FaceInstaller(session: WatchSession(transport: watch))

        let slots = try await installer.readAllSlots()
        XCTAssertEqual(slots.count, 4)
        for slot in slots {
            XCTAssertEqual(slot.name, "OldFace")
            XCTAssertEqual(slot.version, FaceVersion(major: 2, minor: 7))
        }
    }

    /// Consecutive requests must not have a previous request's timeout fire
    /// against them.
    func testStaleTimeoutDoesNotCancelTheNextRequest() async throws {
        let watch = MockWatch()
        let session = WatchSession(transport: watch)

        for _ in 0..<12 {
            let reply = try await session.request(
                target: Target.readName, payload: Data([0]), timeout: 1
            )
            XCTAssertEqual(reply.target, 0x5D)
        }
    }

    func testFullInstallUnderSingleByteNotifications() async throws {
        let watch = MockWatch()
        watch.notifyChunkSize = 1
        let installer = FaceInstaller(session: WatchSession(transport: watch))
        let script = Data((0..<620).map { UInt8($0 % 251) })

        _ = try await installer.install(script: script, name: "Stress", to: .a)
        XCTAssertEqual(watch.assembledScript, script)
    }
}
