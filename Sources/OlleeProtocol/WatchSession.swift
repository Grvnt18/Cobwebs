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
/// One request is outstanding at a time, matching the reference implementation:
/// each `request` waits for the frame whose target is `request + 0x20`, or
/// times out.
public actor WatchSession {
    private let transport: WatchTransport
    private var reassembler = Reassembler()
    private var pending: (replyTarget: UInt8, continuation: CheckedContinuation<Frame, Error>)?

    public init(transport: WatchTransport) {
        self.transport = transport
        transport.setNotifyHandler { [weak self] data in
            guard let self else { return }
            Task { await self.receive(data) }
        }
    }

    private func receive(_ data: Data) {
        for frame in reassembler.ingest(data) {
            guard let waiting = pending, waiting.replyTarget == frame.target else { continue }
            pending = nil
            waiting.continuation.resume(returning: frame)
        }
    }

    private func failPending(_ error: Error) {
        guard let waiting = pending else { return }
        pending = nil
        waiting.continuation.resume(throwing: error)
    }

    /// Send a request and wait for its matching reply.
    public func request(
        target: UInt8,
        payload: Data = Data(),
        timeout: TimeInterval = 5
    ) async throws -> Frame {
        let frame = Frame(target: target, payload: payload)

        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.failPending(OlleeError.noReply(target: target))
        }
        defer { timeoutTask.cancel() }

        try await transport.write(frame.encoded())

        return try await withCheckedThrowingContinuation { continuation in
            pending = (replyTarget: frame.replyTarget, continuation: continuation)
        }
    }

    /// Clear any buffered partial frame. Worth doing before starting a sequence.
    public func resetStream() {
        reassembler.reset()
    }
}
