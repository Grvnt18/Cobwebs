import Foundation

/// The byte pipe to the watch's Nordic UART channel.
///
/// Deliberately free of CoreBluetooth so the protocol layer builds and tests
/// on any platform. The iOS app supplies a CoreBluetooth-backed conformance;
/// the test suite supplies a simulated watch.
public protocol WatchTransport: AnyObject, Sendable {
    /// Write bytes to the NUS RX characteristic. Implementations may split the
    /// data across several GATT writes to respect the negotiated MTU.
    func write(_ data: Data) async throws
    /// Called with every notification received on the NUS TX characteristic.
    func setNotifyHandler(_ handler: @escaping @Sendable (Data) -> Void)
}

/// Request/reply over the system command channel.
///
/// One request is outstanding at a time, matching the reference
/// implementation: each `request` waits for the frame whose target is
/// `request + 0x20`, or times out.
public actor WatchSession {
    private let transport: WatchTransport
    private var reassembler = Reassembler()
    private var pending: (replyTarget: UInt8, seq: Int, continuation: CheckedContinuation<Frame, Error>)?
    private var waitSeq = 0
    /// Holds the notification consumer. A `let` of a Sendable box, so the
    /// non-isolated initialiser can set it up without touching actor state —
    /// which is a warning today and an error under Swift 6.
    private let consumer = TaskBox()

    public init(transport: WatchTransport) {
        self.transport = transport

        // Notifications must reach the reassembler in the order they arrived.
        // Spawning a Task per notification does not guarantee that: two pieces
        // of one frame can be processed backwards, which corrupts the frame and
        // looks exactly like a timeout. An AsyncStream keeps them in order.
        var sink: AsyncStream<Data>.Continuation!
        let stream = AsyncStream<Data>(bufferingPolicy: .unbounded) { sink = $0 }
        let continuation = sink!
        transport.setNotifyHandler { data in continuation.yield(data) }

        consumer.task = Task { [weak self] in
            for await data in stream {
                await self?.receive(data)
            }
        }
    }

    private func receive(_ data: Data) {
        for frame in reassembler.ingest(data) {
            guard let waiting = pending, waiting.replyTarget == frame.target else { continue }
            pending = nil
            waiting.continuation.resume(returning: frame)
        }
    }

    private func failPending(_ error: Error, seq: Int) {
        guard let waiting = pending, waiting.seq == seq else { return }
        pending = nil
        waiting.continuation.resume(throwing: error)
    }

    /// Send a request and wait for its matching reply.
    ///
    /// The waiter is installed *before* the write goes out. A peripheral that
    /// answers faster than the write call returns would otherwise have its
    /// reply dropped and the request would time out.
    public func request(
        target: UInt8,
        payload: Data = Data(),
        timeout: TimeInterval = 5
    ) async throws -> Frame {
        let frame = Frame(target: target, payload: payload)

        return try await withCheckedThrowingContinuation { continuation in
            waitSeq += 1
            let seq = waitSeq
            pending = (replyTarget: frame.replyTarget, seq: seq, continuation: continuation)

            Task { [weak self] in
                guard let self else { return }
                do {
                    try await self.send(frame.encoded())
                } catch {
                    await self.failPending(error, seq: seq)
                    return
                }
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                await self.failPending(OlleeError.noReply(target: target), seq: seq)
            }
        }
    }

    private func send(_ data: Data) async throws {
        try await transport.write(data)
    }

    /// Clear any buffered partial frame. Worth doing before starting a sequence.
    public func resetStream() {
        reassembler.reset()
    }
}


/// Owns a long-lived Task and cancels it when the owner goes away.
final class TaskBox: @unchecked Sendable {
    var task: Task<Void, Never>?

    deinit {
        task?.cancel()
    }
}
