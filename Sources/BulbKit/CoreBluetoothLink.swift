import CoreBluetooth
import Foundation
import os

let linkLog = Logger(subsystem: "app.achroma", category: "link")

/// `BulbLink` over CoreBluetooth. Callbacks arrive on the main queue.
@MainActor
public final class CoreBluetoothLink: NSObject, BulbLink {
    public let events: AsyncStream<LinkEvent>
    private let continuation: AsyncStream<LinkEvent>.Continuation

    static let advertisedService = CBUUID(string: "FE0F")
    static let hueService = CBUUID(string: "932C32BD-0000-47A2-835A-A8D455B859DD")
    static let stateCharacteristic = CBUUID(string: "932C32BD-0007-47A2-835A-A8D455B859DD")
    static let connectTimeout: Duration = .seconds(15)

    private enum Session {
        case connecting(CBPeripheral)
        case ready(CBPeripheral, CBCharacteristic)

        var isReady: Bool {
            if case .ready = self { return true }
            return false
        }

        var peripheral: CBPeripheral {
            switch self {
            case let .connecting(peripheral), let .ready(peripheral, _): peripheral
            }
        }
    }

    private var central: CBCentralManager?
    private var known: [UUID: CBPeripheral] = [:]
    private var session: Session?
    private var sessionToken = 0
    /// Peripherals whose cancel CoreBluetooth has not answered yet. Its late `didDisconnectPeripheral` would otherwise
    /// end a newer session on the same peripheral, as when `retry` disconnects and reconnects at once.
    private var cancelling: Set<UUID> = []
    private var scanWanted = true
    private var pendingWrite: CheckedContinuation<Void, any Error>?
    private var pendingRead: CheckedContinuation<Data, any Error>?

    public override init() {
        (events, continuation) = AsyncStream.makeStream()
        super.init()
    }

    public func start() {
        guard central == nil else { return }
        central = CBCentralManager(delegate: self, queue: nil)
        continuation.yield(.bluetooth(Self.pending))
    }

    /// While macOS shows its permission dialog, the central stays `.unknown` and authorization `.notDetermined`.
    private static var pending: BluetoothAvailability {
        .pending(awaitingPermission: CBManager.authorization == .notDetermined)
    }

    public func connect(_ bulb: BulbID) {
        guard let central, central.state == .poweredOn else {
            linkLog.notice("connect refused: Bluetooth not powered on")
            continuation.yield(.disconnected(bulb, .unreachable))
            return
        }
        if let session {
            if session.peripheral.identifier == bulb.uuid {
                linkLog.notice("connect ignored: session already \(session.isReady ? "ready" : "connecting", privacy: .public)")
                return
            }
            end(session, error: nil)
        }
        guard let peripheral = known[bulb.uuid] ?? central.retrievePeripherals(withIdentifiers: [bulb.uuid]).first else {
            continuation.yield(.disconnected(bulb, .unreachable))
            return
        }
        known[bulb.uuid] = peripheral
        linkLog.notice("connecting; peripheral state \(peripheral.state.rawValue)")
        session = .connecting(peripheral)
        sessionToken += 1
        let token = sessionToken
        if cancelling.contains(bulb.uuid) {
            linkLog.notice("connect waits for the previous link to close")
        } else {
            central.connect(peripheral)
        }
        Task { [weak self] in
            try? await Task.sleep(for: Self.connectTimeout)
            guard let self, self.sessionToken == token, case let .connecting(peripheral)? = self.session else { return }
            linkLog.notice("connect timed out")
            self.cancelling.remove(peripheral.identifier)
            self.end(.connecting(peripheral), error: .unreachable)
        }
    }

    public func disconnect() {
        linkLog.notice("disconnect requested")
        if let session { end(session, error: nil) }
    }

    public func setScanning(_ wanted: Bool) {
        scanWanted = wanted
        if wanted { scan() } else { stopScan() }
    }

    public func write(_ data: Data) async throws {
        guard case let .ready(peripheral, characteristic)? = session else { throw LinkError.unreachable }
        guard pendingWrite == nil else { throw LinkError.other("a write is already in flight") }
        try await withCheckedThrowingContinuation { continuation in
            pendingWrite = continuation
            peripheral.writeValue(data, for: characteristic, type: .withResponse)
        }
    }

    public func readState() async throws -> Data {
        guard case let .ready(peripheral, characteristic)? = session else { throw LinkError.unreachable }
        guard pendingRead == nil else { throw LinkError.other("a read is already in flight") }
        return try await withCheckedThrowingContinuation { continuation in
            pendingRead = continuation
            peripheral.readValue(for: characteristic)
        }
    }

    /// Tears down a session once. `nil` error means the disconnect was requested.
    private func end(_ ending: Session, error: LinkError?) {
        guard let session, session.peripheral === ending.peripheral else { return }
        linkLog.notice("session ended: \(String(describing: error), privacy: .public)")
        self.session = nil
        sessionToken += 1
        // CoreBluetooth rejects commands unless powered on ("API MISUSE"); a powered-down central has no link to cancel.
        if central?.state == .poweredOn {
            // Only a live or pending link gets a `didDisconnectPeripheral` answer. After a drop the bulb chose,
            // the peripheral is already `.disconnected` and no answer comes, so waiting for one would strand it.
            if session.peripheral.state != .disconnected { cancelling.insert(session.peripheral.identifier) }
            central?.cancelPeripheralConnection(session.peripheral)
        }
        // Whatever ended the session, the operation it cut off never reached the bulb. The reason travels with
        // `.disconnected`.
        pendingWrite?.resume(throwing: LinkError.unreachable)
        pendingWrite = nil
        pendingRead?.resume(throwing: LinkError.unreachable)
        pendingRead = nil
        continuation.yield(.disconnected(BulbID(session.peripheral.identifier), error))
        scan()
    }

    private func fail(_ peripheral: CBPeripheral, _ error: (any Error)?, fallback: LinkError) {
        guard let session, session.peripheral === peripheral else { return }
        end(session, error: error.map(Self.linkError) ?? fallback)
    }

    private func scan() {
        guard scanWanted, session?.isReady != true, let central, central.state == .poweredOn, !central.isScanning else { return }
        central.scanForPeripherals(withServices: [Self.advertisedService])
        linkLog.notice("scan started")
    }

    private func stopScan() {
        guard let central, central.state == .poweredOn, central.isScanning else { return }
        central.stopScan()
        linkLog.notice("scan stopped")
    }

    /// The bulb answers an unbonded central with ATT "insufficient authentication" or "insufficient encryption".
    static func linkError(_ error: any Error) -> LinkError {
        let error = error as NSError
        if error.domain == CBATTErrorDomain, let code = CBATTError.Code(rawValue: error.code) {
            switch code {
            case .insufficientAuthentication, .insufficientEncryption: return .notPaired
            default: break
            }
        }
        if error.domain == CBErrorDomain, let code = CBError.Code(rawValue: error.code) {
            switch code {
            case .peerRemovedPairingInformation, .encryptionTimedOut: return .notPaired
            case .connectionTimeout, .peripheralDisconnected, .connectionFailed, .notConnected: return .unreachable
            default: break
            }
        }
        return .other("\(error.domain) \(error.code): \(error.localizedDescription)")
    }
}

extension CoreBluetoothLink: @preconcurrency CBCentralManagerDelegate {
    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        linkLog.notice("Bluetooth state \(central.state.rawValue), authorization \(CBManager.authorization.rawValue)")
        switch central.state {
        case .poweredOn:
            continuation.yield(.bluetooth(.on))
            for peripheral in central.retrieveConnectedPeripherals(withServices: [Self.hueService]) {
                known[peripheral.identifier] = peripheral
                continuation.yield(.discovered(BulbID(peripheral.identifier), name: peripheral.name ?? "Hue bulb", rssi: 0))
            }
            scan()
        case .poweredOff, .unsupported:
            cancelling.removeAll()
            if let session { end(session, error: .unreachable) }
            continuation.yield(.bluetooth(.off))
        case .unauthorized:
            if let session { end(session, error: .unreachable) }
            continuation.yield(.bluetooth(.unauthorized))
        case .unknown, .resetting:
            cancelling.removeAll()
            if let session { end(session, error: .unreachable) }
            continuation.yield(.bluetooth(Self.pending))
        @unknown default:
            break
        }
    }

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi: NSNumber) {
        known[peripheral.identifier] = peripheral
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? "Hue bulb"
        continuation.yield(.discovered(BulbID(peripheral.identifier), name: name, rssi: rssi.intValue))
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard case .connecting? = session, session?.peripheral === peripheral else {
            linkLog.notice("didConnect ignored: no matching connecting session")
            return
        }
        linkLog.notice("didConnect; discovering services")
        peripheral.delegate = self
        // Discovery is limited to the Hue service: unfiltered discovery fails on a characteristic macOS blocks.
        peripheral.discoverServices([Self.hueService])
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?) {
        fail(peripheral, error, fallback: .unreachable)
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?) {
        if cancelling.remove(peripheral.identifier) != nil {
            linkLog.notice("previous link closed")
            if case .connecting? = session, session?.peripheral === peripheral { central.connect(peripheral) }
            return
        }
        fail(peripheral, error, fallback: .unreachable)
    }
}

extension CoreBluetoothLink: @preconcurrency CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        linkLog.notice("didDiscoverServices error=\(String(describing: error), privacy: .public)")
        if let error { return fail(peripheral, error, fallback: .unreachable) }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.hueService }) else {
            return fail(peripheral, nil, fallback: .other("bulb has no Hue service"))
        }
        peripheral.discoverCharacteristics([Self.stateCharacteristic], for: service)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?) {
        linkLog.notice("didDiscoverCharacteristics error=\(String(describing: error), privacy: .public)")
        if let error { return fail(peripheral, error, fallback: .unreachable) }
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == Self.stateCharacteristic }) else {
            return fail(peripheral, nil, fallback: .other("bulb has no 0007 characteristic"))
        }
        peripheral.setNotifyValue(true, for: characteristic)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?) {
        linkLog.notice("didUpdateNotificationState error=\(String(describing: error), privacy: .public)")
        guard case .connecting? = session, session?.peripheral === peripheral else { return }
        if let error { return fail(peripheral, error, fallback: .unreachable) }
        session = .ready(peripheral, characteristic)
        stopScan()
        continuation.yield(.connected(BulbID(peripheral.identifier)))
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard case .ready? = session, session?.peripheral === peripheral else { return }
        if let read = pendingRead {
            pendingRead = nil
            if let error { read.resume(throwing: Self.linkError(error)) } else { read.resume(returning: characteristic.value ?? Data()) }
            return
        }
        if error == nil, let value = characteristic.value { continuation.yield(.state(value)) }
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?) {
        guard let write = pendingWrite, session?.peripheral === peripheral else { return }
        pendingWrite = nil
        if let error { write.resume(throwing: Self.linkError(error)) } else { write.resume() }
    }
}
