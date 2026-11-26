#if canImport(CoreBluetooth)
import CoreBluetooth
import Foundation
import OlleeProtocol

/// CoreBluetooth transport for both of the watch's channels.
///
/// Conforms to `WatchTransport` (Nordic UART, for installing faces) and
/// `ForgeTransport` (the Forge data channel, for notifications), so one
/// connection serves the whole app.
///
/// The watch accepts a single link at a time: while the Ollee app is connected,
/// connecting here will fail or immediately drop.
public final class OlleeLink: NSObject, @unchecked Sendable {

    public enum State: Equatable {
        case poweredOff
        case unauthorized
        case scanning
        case connecting
        case ready
        case disconnected(reason: String?)
    }

    /// Called on the main queue whenever `state` changes.
    public var onStateChange: (@Sendable (State) -> Void)?

    public private(set) var state: State = .disconnected(reason: nil) {
        didSet {
            guard state != oldValue else { return }
            let new = state
            DispatchQueue.main.async { [weak self] in self?.onStateChange?(new) }
        }
    }

    /// True once both the command channel and its characteristics are usable.
    public var canInstallFaces: Bool { nusRX != nil && nusTX != nil }
    /// True once the Forge channel is usable.
    public var canSendNotifications: Bool { forgeRX != nil }

    private let queue = DispatchQueue(label: "com.cobwebs.ollee-link")
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?

    private var nusRX: CBCharacteristic?
    private var nusTX: CBCharacteristic?
    private var forgeRX: CBCharacteristic?
    private var forgeTX: CBCharacteristic?

    private var nusHandler: (@Sendable (Data) -> Void)?
    private var forgeHandler: (@Sendable (Data) -> Void)?
    private var writeWaiters: [CBUUID: [CheckedContinuation<Void, Error>]] = [:]

    private let nusService = CBUUID(string: OlleeUUID.nusService)
    private let nusRXUUID = CBUUID(string: OlleeUUID.nusRX)
    private let nusTXUUID = CBUUID(string: OlleeUUID.nusTX)
    private let forgeService = CBUUID(string: OlleeUUID.forgeService)
    private let forgeRXUUID = CBUUID(string: OlleeUUID.forgeRX)
    private let forgeTXUUID = CBUUID(string: OlleeUUID.forgeTX)

    /// - Parameter restoreIdentifier: pass a stable string to opt into state
    ///   preservation and restoration, so iOS can hand the connection back
    ///   after the app is terminated in the background. Requires the
    ///   `bluetooth-central` background mode.
    public init(restoreIdentifier: String? = nil) {
        super.init()
        var options: [String: Any] = [:]
        if let restoreIdentifier {
            options[CBCentralManagerOptionRestoreIdentifierKey] = restoreIdentifier
        }
        central = CBCentralManager(delegate: self, queue: queue, options: options)
    }

    // MARK: - Connecting

    /// Look for the watch. Scanning is filtered by service UUID, which is also
    /// what lets scanning work in the background.
    public func connect() {
        queue.async {
            guard self.central.state == .poweredOn else { return }
            // Reuse an existing system connection where there is one: faster,
            // and avoids a scan the OS may throttle.
            let known = self.central.retrieveConnectedPeripherals(
                withServices: [self.nusService, self.forgeService]
            )
            if let first = known.first {
                self.peripheral = first
                first.delegate = self
                self.state = .connecting
                self.central.connect(first)
                return
            }
            self.state = .scanning
            self.central.scanForPeripherals(withServices: [self.nusService, self.forgeService])
        }
    }

    public func disconnect() {
        queue.async {
            if let peripheral = self.peripheral {
                self.central.cancelPeripheralConnection(peripheral)
            }
            self.central.stopScan()
        }
    }

    // MARK: - Writing

    private func write(_ data: Data, to characteristic: CBCharacteristic?) async throws {
        guard let peripheral, let characteristic else { throw OlleeError.notConnected }
        guard peripheral.state == .connected else { throw OlleeError.notConnected }

        // Respect the negotiated MTU. Both channels tolerate a message split
        // across writes: the command channel is length-prefixed and the watch
        // reassembles it, and Forge messages already fit in one write.
        let limit = max(20, peripheral.maximumWriteValueLength(for: .withResponse))

        for start in stride(from: 0, to: data.count, by: limit) {
            let end = min(start + limit, data.count)
            let slice = data.subdata(in: start..<end)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                queue.async {
                    self.writeWaiters[characteristic.uuid, default: []].append(continuation)
                    peripheral.writeValue(slice, for: characteristic, type: .withResponse)
                }
            }
        }
    }

    private func finishWrite(_ uuid: CBUUID, error: Error?) {
        guard var waiting = writeWaiters[uuid], !waiting.isEmpty else { return }
        let continuation = waiting.removeFirst()
        writeWaiters[uuid] = waiting
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
    }

    private func failAllWrites(_ error: Error) {
        let all = writeWaiters
        writeWaiters = [:]
        for (_, waiting) in all {
            for continuation in waiting { continuation.resume(throwing: error) }
        }
    }
}

// MARK: - Transports

extension OlleeLink: WatchTransport {
    public func write(_ data: Data) async throws {
        try await write(data, to: nusRX)
    }

    public func setNotifyHandler(_ handler: @escaping @Sendable (Data) -> Void) {
        queue.async { self.nusHandler = handler }
    }
}

extension OlleeLink: ForgeTransport {
    public func writeForge(_ data: Data) async throws {
        guard data.count <= ForgeChannel.maxWriteBytes else {
            throw OlleeError.forgeWriteTooLarge(bytes: data.count)
        }
        try await write(data, to: forgeRX)
    }

    /// Notifications a face sends back with `Ollee.send(...)`.
    public func setForgeNotifyHandler(_ handler: @escaping @Sendable (Data) -> Void) {
        queue.async { self.forgeHandler = handler }
    }
}

// MARK: - CBCentralManagerDelegate

extension OlleeLink: CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: connect()
        case .poweredOff: state = .poweredOff
        case .unauthorized: state = .unauthorized
        default: state = .disconnected(reason: "Bluetooth unavailable")
        }
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        state = .connecting
        central.connect(peripheral)
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([nusService, forgeService])
    }

    public func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        failAllWrites(OlleeError.notConnected)
        state = .disconnected(reason: error?.localizedDescription)
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        nusRX = nil; nusTX = nil; forgeRX = nil; forgeTX = nil
        failAllWrites(OlleeError.notConnected)
        state = .disconnected(reason: error?.localizedDescription)
        // The watch drops the link when the Ollee app takes it, and when it
        // sleeps. Ask for it back; CoreBluetooth reconnects when it reappears.
        central.connect(peripheral)
    }

    public func centralManager(
        _ central: CBCentralManager,
        willRestoreState dict: [String: Any]
    ) {
        guard let restored = dict[CBCentralManagerRestoredStatePeripheralsKey]
                as? [CBPeripheral], let first = restored.first else { return }
        peripheral = first
        first.delegate = self
        state = first.state == .connected ? .connecting : .disconnected(reason: nil)
        if first.state == .connected {
            first.discoverServices([nusService, forgeService])
        }
    }
}

// MARK: - CBPeripheralDelegate

extension OlleeLink: CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil else {
            state = .disconnected(reason: error?.localizedDescription)
            return
        }
        for service in peripheral.services ?? [] {
            if service.uuid == nusService {
                peripheral.discoverCharacteristics([nusRXUUID, nusTXUUID], for: service)
            } else if service.uuid == forgeService {
                peripheral.discoverCharacteristics([forgeRXUUID, forgeTXUUID], for: service)
            }
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        for characteristic in service.characteristics ?? [] {
            switch characteristic.uuid {
            case nusRXUUID: nusRX = characteristic
            case nusTXUUID:
                nusTX = characteristic
                peripheral.setNotifyValue(true, for: characteristic)
            case forgeRXUUID: forgeRX = characteristic
            case forgeTXUUID:
                forgeTX = characteristic
                peripheral.setNotifyValue(true, for: characteristic)
            default: break
            }
        }
        if canInstallFaces || canSendNotifications { state = .ready }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard error == nil, let value = characteristic.value else { return }
        if characteristic.uuid == nusTXUUID {
            nusHandler?(value)
        } else if characteristic.uuid == forgeTXUUID {
            forgeHandler?(value)
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        finishWrite(characteristic.uuid, error: error)
    }
}
#endif
