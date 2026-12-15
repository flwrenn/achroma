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

    private struct Session {
        enum Stage {
            case connecting
            case ready(CBCharacteristic)
        }

        let peripheral: CBPeripheral
        /// Tells this session from a later one on the same peripheral, so its connect timeout ends only itself.
        let token: Int
        var stage = Stage.connecting
        var pendingWrite: CheckedContinuation<Void, any Error>?
        var pendingRead: CheckedContinuation<Data, any Error>?
    }

    private var central: CBCentralManager?
    private var known: [UUID: CBPeripheral] = [:]
    private var sessions: [UUID: Session] = [:]
    private var nextToken = 0
    /// Peripherals whose cancel CoreBluetooth has not answered yet. Its late `didDisconnectPeripheral` would otherwise
    /// end a newer session on the same peripheral, as when `retry` disconnects and reconnects at once.
    private var cancelling: Set<UUID> = []
    private var scanWanted = false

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

    public func connect(_ bulb: BulbID) -> Int {
        if let session = sessions[bulb.uuid] {
            let stage = if case .ready = session.stage { "ready" } else { "connecting" }
            linkLog.notice("connect ignored: session with \(bulb, privacy: .public) already \(stage, privacy: .public)")
            return session.token
        }
        nextToken += 1
        let token = nextToken
        guard let central, central.state == .poweredOn else {
            linkLog.notice("connect refused: Bluetooth not powered on")
            continuation.yield(.session(bulb, token: token, .disconnected(.unreachable)))
            return token
        }
        guard let peripheral = known[bulb.uuid] ?? central.retrievePeripherals(withIdentifiers: [bulb.uuid]).first
        else {
            continuation.yield(.session(bulb, token: token, .disconnected(.unreachable)))
            return token
        }
        known[bulb.uuid] = peripheral
        linkLog.notice("connecting \(bulb, privacy: .public); peripheral state \(peripheral.state.rawValue)")
        sessions[bulb.uuid] = Session(peripheral: peripheral, token: token)
        if cancelling.contains(bulb.uuid) {
            linkLog.notice("connect to \(bulb, privacy: .public) waits for the previous link to close")
        } else {
            central.connect(peripheral)
        }
        Task { [weak self] in
            try? await Task.sleep(for: Self.connectTimeout)
            guard let self, let session = self.sessions[bulb.uuid], session.token == token,
                case .connecting = session.stage
            else { return }
            linkLog.notice("connect to \(bulb, privacy: .public) timed out")
            self.cancelling.remove(bulb.uuid)
            self.end(bulb.uuid, error: .unreachable)
        }
        return token
    }

    public func disconnect(_ bulb: BulbID) {
        linkLog.notice("disconnect of \(bulb, privacy: .public) requested")
        end(bulb.uuid, error: nil)
    }

    public func isReady(_ bulb: BulbID) -> Bool {
        if case .ready = sessions[bulb.uuid]?.stage { true } else { false }
    }

    public func setScanning(_ wanted: Bool) {
        scanWanted = wanted
        applyScanning()
    }

    public func write(_ data: Data, to bulb: BulbID) async throws {
        guard let session = sessions[bulb.uuid], case let .ready(characteristic) = session.stage else {
            throw LinkError.unreachable
        }
        guard session.pendingWrite == nil else { throw LinkError.other("a write is already in flight") }
        try await withCheckedThrowingContinuation { continuation in
            sessions[bulb.uuid]?.pendingWrite = continuation
            session.peripheral.writeValue(data, for: characteristic, type: .withResponse)
        }
    }

    public func readState(of bulb: BulbID) async throws -> Data {
        guard let session = sessions[bulb.uuid], case let .ready(characteristic) = session.stage else {
            throw LinkError.unreachable
        }
        guard session.pendingRead == nil else { throw LinkError.other("a read is already in flight") }
        return try await withCheckedThrowingContinuation { continuation in
            sessions[bulb.uuid]?.pendingRead = continuation
            session.peripheral.readValue(for: characteristic)
        }
    }

    /// Tears down a peripheral's session once. `nil` error means the disconnect was requested.
    private func end(_ id: UUID, error: LinkError?) {
        guard let session = sessions.removeValue(forKey: id) else { return }
        linkLog.notice("session with \(id, privacy: .public) ended: \(String(describing: error), privacy: .public)")
        // CoreBluetooth rejects commands unless powered on ("API MISUSE"); a powered-down central has no link to cancel.
        if central?.state == .poweredOn {
            // Only a live or pending link gets a `didDisconnectPeripheral` answer. After a drop the bulb chose,
            // the peripheral is already `.disconnected` and no answer comes, so waiting for one would strand it.
            if session.peripheral.state != .disconnected { cancelling.insert(id) }
            central?.cancelPeripheralConnection(session.peripheral)
        }
        // Whatever ended the session, the operation it cut off gets no answer. A write can still have reached the bulb:
        // the LCA012 applied writes cut 26 to 33 ms after they went out, and lost those cut 2 to 25 ms after
        // (docs/architecture.md). The reason travels with `.disconnected`.
        session.pendingWrite?.resume(throwing: LinkError.unreachable)
        session.pendingRead?.resume(throwing: LinkError.unreachable)
        continuation.yield(.session(BulbID(id), token: session.token, .disconnected(error)))
    }

    /// Losing Bluetooth power takes every link with it.
    private func endAll(error: LinkError) {
        for id in Array(sessions.keys) { end(id, error: error) }
    }

    private func fail(_ peripheral: CBPeripheral, _ error: (any Error)?, fallback: LinkError) {
        guard session(of: peripheral) != nil else { return }
        end(peripheral.identifier, error: error.map(Self.linkError) ?? fallback)
    }

    /// The session a delegate callback belongs to: the one holding this very peripheral object.
    private func session(of peripheral: CBPeripheral) -> Session? {
        guard let session = sessions[peripheral.identifier], session.peripheral === peripheral else { return nil }
        return session
    }

    private func applyScanning() {
        guard let central, central.state == .poweredOn, central.isScanning != scanWanted else { return }
        if scanWanted {
            central.scanForPeripherals(withServices: [Self.advertisedService])
            linkLog.notice("scan started")
        } else {
            central.stopScan()
            linkLog.notice("scan stopped")
        }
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
                continuation.yield(
                    .discovered(BulbID(peripheral.identifier), name: peripheral.name ?? "Hue bulb", rssi: 0))
            }
            applyScanning()
        case .poweredOff, .unsupported:
            cancelling.removeAll()
            endAll(error: .unreachable)
            continuation.yield(.bluetooth(.off))
        case .unauthorized:
            endAll(error: .unreachable)
            continuation.yield(.bluetooth(.unauthorized))
        case .unknown, .resetting:
            cancelling.removeAll()
            endAll(error: .unreachable)
            continuation.yield(.bluetooth(Self.pending))
        @unknown default:
            break
        }
    }

    public func centralManager(
        _ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any],
        rssi: NSNumber
    ) {
        known[peripheral.identifier] = peripheral
        let name = advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? "Hue bulb"
        continuation.yield(.discovered(BulbID(peripheral.identifier), name: name, rssi: rssi.intValue))
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard case .connecting? = session(of: peripheral)?.stage else {
            linkLog.notice(
                "didConnect \(peripheral.identifier, privacy: .public) ignored: no matching connecting session")
            return
        }
        linkLog.notice("didConnect \(peripheral.identifier, privacy: .public); discovering services")
        peripheral.delegate = self
        // Discovery is limited to the Hue service: unfiltered discovery fails on a characteristic macOS blocks.
        peripheral.discoverServices([Self.hueService])
    }

    public func centralManager(
        _ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: (any Error)?
    ) {
        fail(peripheral, error, fallback: .unreachable)
    }

    public func centralManager(
        _ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: (any Error)?
    ) {
        if cancelling.remove(peripheral.identifier) != nil {
            linkLog.notice("previous link to \(peripheral.identifier, privacy: .public) closed")
            if case .connecting? = session(of: peripheral)?.stage { central.connect(peripheral) }
            return
        }
        fail(peripheral, error, fallback: .unreachable)
    }
}

extension CoreBluetoothLink: @preconcurrency CBPeripheralDelegate {
    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        linkLog.notice(
            "didDiscoverServices \(peripheral.identifier, privacy: .public) error=\(String(describing: error), privacy: .public)"
        )
        if let error { return fail(peripheral, error, fallback: .unreachable) }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.hueService }) else {
            return fail(peripheral, nil, fallback: .other("bulb has no Hue service"))
        }
        peripheral.discoverCharacteristics([Self.stateCharacteristic], for: service)
    }

    public func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?
    ) {
        linkLog.notice(
            "didDiscoverCharacteristics \(peripheral.identifier, privacy: .public) error=\(String(describing: error), privacy: .public)"
        )
        if let error { return fail(peripheral, error, fallback: .unreachable) }
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == Self.stateCharacteristic }) else {
            return fail(peripheral, nil, fallback: .other("bulb has no 0007 characteristic"))
        }
        peripheral.setNotifyValue(true, for: characteristic)
    }

    public func peripheral(
        _ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: (any Error)?
    ) {
        linkLog.notice(
            "didUpdateNotificationState \(peripheral.identifier, privacy: .public) error=\(String(describing: error), privacy: .public)"
        )
        guard let session = session(of: peripheral), case .connecting = session.stage else { return }
        if let error { return fail(peripheral, error, fallback: .unreachable) }
        sessions[peripheral.identifier]?.stage = .ready(characteristic)
        continuation.yield(.session(BulbID(peripheral.identifier), token: session.token, .connected))
    }

    public func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?
    ) {
        guard let session = session(of: peripheral), case .ready = session.stage else { return }
        if let read = session.pendingRead {
            sessions[peripheral.identifier]?.pendingRead = nil
            if let error {
                read.resume(throwing: Self.linkError(error))
            } else {
                read.resume(returning: characteristic.value ?? Data())
            }
            return
        }
        if error == nil, let value = characteristic.value {
            continuation.yield(.session(BulbID(peripheral.identifier), token: session.token, .state(value)))
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: (any Error)?
    ) {
        guard let write = session(of: peripheral)?.pendingWrite else { return }
        sessions[peripheral.identifier]?.pendingWrite = nil
        if let error { write.resume(throwing: Self.linkError(error)) } else { write.resume() }
    }
}
