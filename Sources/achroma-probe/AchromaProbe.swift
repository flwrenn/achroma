// Drives the real LightStore and CoreBluetoothLink against one bulb, and fires the idle release or a reopen at the
// moments the release races depend on: when a write or read starts, or right after a disconnect. The fake link tests
// prove the same rules; this shows CoreBluetooth and the bulb deliver events in an order those tests allow.
//
//   achroma-probe <bulb-uuid> [rounds] [transcript-file]   run every scenario `rounds` times (default 3)
//   achroma-probe <bulb-uuid> info                          print model and software from Device Information
//
// Quit Achroma first, or it can hold the bulb. Only brightness is written, and the value read at the start is put back
// at the end, over any change made from elsewhere during the run. The LCA012 stores brightness while off, so a lamp
// that is off stays off. Exits 1 unless every scenario passed and the brightness was put back.
import BulbKit
import CoreBluetooth
import Foundation

let start = ContinuousClock.now

@MainActor var transcript: [String] = []

@MainActor func note(_ text: String) {
    let elapsed = ContinuousClock.now - start
    let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    transcript.append(String(format: "%9.3f  ", seconds) + text)
}

func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

@MainActor
final class RecordingLink: BulbLink {
    let inner = CoreBluetoothLink()
    let events: AsyncStream<LinkEvent>
    private let continuation: AsyncStream<LinkEvent>.Continuation
    /// How an operation ended. `cut` is what the release does to it: a failure as unreachable after a disconnect went
    /// out while it was outstanding. Any other failure is not the race.
    enum Outcome: CustomStringConvertible {
        case answered, cut, failed
        var description: String { "\(self == .answered ? "ok" : self == .cut ? "cut" : "failed")" }
    }

    private(set) var connects = 0
    private(set) var disconnects = 0
    private(set) var writeOutcomes: [Outcome] = []
    private(set) var readOutcomes: [Outcome] = []
    var onWriteStart: (() -> Void)?
    var onReadStart: (() -> Void)?
    var onDisconnect: (() -> Void)?

    init() {
        let (events, continuation) = AsyncStream<LinkEvent>.makeStream()
        self.events = events
        self.continuation = continuation
        let source = inner.events
        Task { [weak self] in
            for await event in source {
                self?.record(event)
                continuation.yield(event)
            }
        }
    }

    private func record(_ event: LinkEvent) {
        switch event {
        case .discovered: return
        case let .bluetooth(value): note("event bluetooth \(value)")
        case let .session(_, token, .connected): note("event ready, token \(token)")
        case let .session(_, token, .state(data)): note("event notify, token \(token): \(hex(data))")
        case let .session(_, token, .disconnected(error)):
            note("event drop, token \(token): \(error.map { "\($0)" } ?? "requested")")
        }
    }

    func start() { inner.start() }

    func connect(_ bulb: BulbID) -> Int {
        connects += 1
        let token = inner.connect(bulb)
        note("connect -> token \(token)")
        return token
    }

    func disconnect(_ bulb: BulbID) {
        note("disconnect")
        disconnects += 1
        inner.disconnect(bulb)
        if let hook = onDisconnect {
            onDisconnect = nil
            hook()
        }
    }

    func isReady(_ bulb: BulbID) -> Bool { inner.isReady(bulb) }
    func setScanning(_ wanted: Bool) { inner.setScanning(wanted) }

    func write(_ data: Data, to bulb: BulbID) async throws {
        note("write start \(hex(data))")
        let disconnectsAtStart = disconnects
        if let hook = onWriteStart {
            onWriteStart = nil
            hook()
        }
        do {
            try await inner.write(data, to: bulb)
            note("write ok")
            writeOutcomes.append(.answered)
        } catch {
            note("write failed: \(error)")
            writeOutcomes.append(outcome(of: error, since: disconnectsAtStart))
            throw error
        }
    }

    func readState(of bulb: BulbID) async throws -> Data {
        note("read start")
        let disconnectsAtStart = disconnects
        if let hook = onReadStart {
            onReadStart = nil
            hook()
        }
        do {
            let data = try await inner.readState(of: bulb)
            note("read ok \(hex(data))")
            readOutcomes.append(.answered)
            return data
        } catch {
            note("read failed: \(error)")
            readOutcomes.append(outcome(of: error, since: disconnectsAtStart))
            throw error
        }
    }

    private func outcome(of error: any Error, since disconnectsAtStart: Int) -> Outcome {
        error as? LinkError == .unreachable && disconnects > disconnectsAtStart ? .cut : .failed
    }
}

@MainActor
func waitFor(_ timeout: Duration, _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

/// False if `condition` was false at any sample over `duration`.
@MainActor
func holds(for duration: Duration, _ condition: () -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + duration
    while ContinuousClock.now < deadline {
        if !condition() { return false }
        try? await Task.sleep(for: .milliseconds(5))
    }
    return condition()
}

@MainActor
final class Probe {
    let link = RecordingLink()
    let store: LightStore
    let light: Light
    private var nextRaw: UInt8 = 110
    private(set) var results: [(scenario: String, passed: Bool, detail: String)] = []

    init(bulb: BulbID) async throws {
        // A zero delay releases one task hop after `setInUse(false)`, so the probe picks the moment.
        store = LightStore(link: link, defaults: nil, idleDisconnectDelay: .zero)
        let store = store
        guard await waitFor(.seconds(10), { store.bluetooth == .on }) else {
            throw ProbeError("Bluetooth not on: \(store.bluetooth)")
        }
        light = store.add(bulb)
    }

    /// `isUnconfirmed` is false before any report, so the report is checked on its own.
    var confirmed: Bool {
        light.connection == .connected && light.reported != nil && !light.isUnconfirmed && light.isSettled
    }

    func value() -> UInt8 {
        nextRaw = nextRaw >= 140 ? 110 : nextRaw + 3
        return nextRaw
    }

    func set(_ raw: UInt8) { light.setBrightness(Brightness(raw: raw)!) }

    /// Sets a brightness and checks the bulb took it. The write must be answered: a rejected one settles too, and the
    /// brightness can match by chance.
    func confirm(_ raw: UInt8) async -> Bool {
        let writesBefore = link.writeOutcomes.count
        set(raw)
        let settled = await waitFor(.seconds(5)) { light.isSettled && light.reported?.brightness.raw == raw }
        return settled && Array(link.writeOutcomes.dropFirst(writesBefore)) == [.answered]
    }

    func ready() async -> Bool {
        link.onWriteStart = nil
        link.onReadStart = nil
        link.onDisconnect = nil
        store.setInUse(true)
        return await waitFor(.seconds(20)) { confirmed }
    }

    /// Reads the bulb afresh: a release and a reopen make the first read on a new connection decide `reported`.
    func bulbRaw() async -> UInt8? {
        store.setInUse(false)
        guard await waitFor(.seconds(5), { light.connection == .idle }) else { return nil }
        store.setInUse(true)
        guard await waitFor(.seconds(20), { confirmed }) else { return nil }
        return light.reported?.brightness.raw
    }

    func record(_ scenario: String, _ passed: Bool, _ detail: String) {
        results.append((scenario, passed, detail))
        note("RESULT \(passed ? "PASS" : "FAIL") \(scenario): \(detail)")
        print("\(passed ? "PASS" : "FAIL")  \(scenario)  \(detail)")
    }

    /// A write the release cuts off leaves what was queued behind it for the app, without reconnecting.
    func cutOffWriteKeepsQueue(releaseAfterMs delay: Int) async {
        let name = "cut-off write keeps its queue, release \(delay) ms after the write starts"
        note("== \(name)")
        guard await ready() else { return record(name, false, "not ready: \(light.connection)") }
        let first = value()
        let queued = value()
        let writesBefore = link.writeOutcomes.count
        link.onWriteStart = { [self] in
            set(queued)
            Task { [self] in
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                store.setInUse(false)
            }
        }
        set(first)
        guard await waitFor(.seconds(3), { light.connection == .idle }) else {
            return record(name, false, "never released: \(light.connection)")
        }
        let connectsAtRelease = link.connects
        let stayedIdle = await holds(for: .seconds(6)) {
            light.connection == .idle && link.connects == connectsAtRelease
        }
        let outcomes = Array(link.writeOutcomes.dropFirst(writesBefore))
        store.setInUse(true)
        guard await waitFor(.seconds(20), { confirmed }) else {
            return record(name, false, "reopen did not settle: \(light.connection)")
        }
        let afterReopen = Array(link.writeOutcomes.dropFirst(writesBefore + outcomes.count))
        let onBulb = await bulbRaw()
        // Only what is queued behind the cut write survives it, and the reopen sends it once. When the first write
        // answered in time, the queued one is the write the release cut, nothing is left behind it, the reopen sends
        // nothing, and the bulb has it only if it got out before the cancel. The LCA012 has shown both. Any other mix,
        // a release after every answer included, tested nothing. The bulb's value alone could match by chance.
        let cutTheFirstWrite = outcomes == [.cut] && afterReopen == [.answered]
        let cutTheQueuedWrite = outcomes == [.answered, .cut] && afterReopen.isEmpty
        let want: Set<UInt8> = cutTheQueuedWrite ? [first, queued] : [queued]
        var detail =
            "writes before reopen: \(outcomes), after: \(afterReopen), stayed idle 6 s: \(stayedIdle), "
            + "bulb raw \(onBulb.map(String.init) ?? "?") (want \(want.sorted()))"
        if cutTheQueuedWrite {
            let fate = onBulb == queued ? "reached the bulb" : onBulb == first ? "lost" : "unknown"
            detail += ", cut write \(fate)"
        }
        record(
            name, (cutTheFirstWrite || cutTheQueuedWrite) && stayedIdle && onBulb.map(want.contains) == true, detail)
    }

    /// An intent reconnects at once and reaches the bulb, whether it comes while the release's cut write is still in
    /// flight on the light or after that write failed.
    func intentAfterCutOffWrite(whileInFlight: Bool) async {
        let name =
            whileInFlight
            ? "intent while the cut write is still in flight reconnects"
            : "intent 50 ms after the cut write failed reconnects"
        note("== \(name)")
        guard await ready() else { return record(name, false, "not ready: \(light.connection)") }
        let first = value()
        let intent = value()
        let connectsBefore = link.connects
        let writesBefore = link.writeOutcomes.count
        var inFlightAtIntent: Bool?
        func sendIntent() {
            // The write's failure is recorded when its task runs, so an unrecorded write is still in flight on the light.
            inFlightAtIntent = link.writeOutcomes.count == writesBefore
            note("intent sent")
            set(intent)
        }
        link.onWriteStart = { [self] in
            link.onDisconnect = {
                // The release has failed the write, but its task has not run yet. Only an intent sent before it runs
                // finds the write in flight; a task started here would run after it.
                if whileInFlight { return sendIntent() }
                Task {
                    try? await Task.sleep(for: .milliseconds(50))
                    sendIntent()
                }
            }
            Task { [self] in store.setInUse(false) }
        }
        set(first)
        let reconnected = await waitFor(.seconds(20)) { link.connects > connectsBefore && confirmed }
        let outcomes = Array(link.writeOutcomes.dropFirst(writesBefore))
        guard reconnected else {
            return record(
                name, false,
                "reconnect did not settle: connects +\(link.connects - connectsBefore), "
                    + "\(light.connection), writes \(outcomes)")
        }
        let onBulb = await bulbRaw()
        // The release cut the first write and the intent's own write was answered; a rejected one settles too.
        let raced = outcomes == [.cut, .answered] && inFlightAtIntent == whileInFlight
        record(
            name, raced && onBulb == intent,
            "writes \(outcomes), in flight at intent: "
                + "\(inFlightAtIntent.map { "\($0)" } ?? "?"), reconnected, "
                + "bulb raw \(onBulb.map(String.init) ?? "?") (want \(intent))")
    }

    /// Reopening right after the release takes up the new connection while the old one's events are still buffered.
    func quickReopen(afterMs delay: Int) async {
        let name = "reopen \(delay) ms after the release"
        note("== \(name)")
        guard await ready() else { return record(name, false, "not ready: \(light.connection)") }
        let connectsBefore = link.connects
        link.onDisconnect = { [self] in
            Task { [self] in
                if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                note("reopen")
                store.setInUse(true)
            }
        }
        store.setInUse(false)
        guard await waitFor(.seconds(20), { link.connects > connectsBefore && confirmed }) else {
            return record(name, false, "reopen did not settle: \(light.connection)")
        }
        let stable = await holds(for: .seconds(2)) { light.connection == .connected }
        let settled = await confirm(value())
        record(
            name, stable && settled,
            "connects +\(link.connects - connectsBefore), stayed connected 2 s: \(stable), intent settled: \(settled)")
    }

    /// The first read of a connection the release closed fails after the reopen began, and must decide nothing.
    func earlierFirstRead(reopenAfterMs delay: Int) async {
        let name = "first read cut by a release, reopen \(delay) ms later"
        note("== \(name)")
        guard await ready() else { return record(name, false, "not ready: \(light.connection)") }
        store.setInUse(false)
        guard await waitFor(.seconds(5), { light.connection == .idle }) else {
            return record(name, false, "never released: \(light.connection)")
        }
        let connectsBefore = link.connects
        let readsBefore = link.readOutcomes.count
        link.onReadStart = { [self] in
            link.onDisconnect = { [self] in
                Task { [self] in
                    if delay > 0 { try? await Task.sleep(for: .milliseconds(delay)) }
                    note("reopen")
                    store.setInUse(true)
                }
            }
            Task { [self] in store.setInUse(false) }
        }
        store.setInUse(true)
        guard await waitFor(.seconds(20), { link.connects >= connectsBefore + 2 && confirmed }) else {
            return record(
                name, false, "reopen did not settle: \(light.connection), connects +\(link.connects - connectsBefore)")
        }
        let settled = await confirm(value())
        // A read that answered before the release tested nothing.
        let firstRead = link.readOutcomes.dropFirst(readsBefore).first
        record(
            name, firstRead == .cut && settled,
            "first read \(firstRead.map { "\($0)" } ?? "?"), connects +\(link.connects - connectsBefore), "
                + "intent settled: \(settled)")
    }

    func restore(raw: UInt8) async -> Bool {
        guard await ready() else { return false }
        set(raw)
        _ = await waitFor(.seconds(5)) { light.isSettled }
        let onBulb = await bulbRaw()
        note("restored raw \(onBulb.map(String.init) ?? "?")")
        store.setInUse(false)
        _ = await waitFor(.seconds(5)) { light.connection == .idle }
        return onBulb == raw
    }
}

struct ProbeError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Model and firmware from the Device Information service, which the Hue link does not read.
@MainActor
final class DeviceInfoReader: NSObject {
    private let bulb: BulbID
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private(set) var values: [String: String] = [:]
    private let wanted = ["2A24": "model", "2A26": "firmware", "2A28": "software", "2A29": "manufacturer"]
    private(set) var finished = false

    init(bulb: BulbID) {
        self.bulb = bulb
        super.init()
    }

    func start() { central = CBCentralManager(delegate: self, queue: nil) }

    func stop() {
        if let peripheral { central?.cancelPeripheralConnection(peripheral) }
        finished = true
    }
}

extension DeviceInfoReader: @preconcurrency CBCentralManagerDelegate, @preconcurrency CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard central.state == .poweredOn,
            let found = central.retrievePeripherals(withIdentifiers: [bulb.uuid]).first
        else { return }
        peripheral = found
        found.delegate = self
        central.connect(found)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([CBUUID(string: "180A")])
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: (any Error)?) {
        guard let service = peripheral.services?.first else { return stop() }
        peripheral.discoverCharacteristics(wanted.keys.map { CBUUID(string: $0) }, for: service)
    }

    func peripheral(
        _ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: (any Error)?
    ) {
        for characteristic in service.characteristics ?? [] { peripheral.readValue(for: characteristic) }
    }

    func peripheral(
        _ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: (any Error)?
    ) {
        let key = wanted[characteristic.uuid.uuidString] ?? characteristic.uuid.uuidString
        values[key] = characteristic.value.flatMap { String(data: $0, encoding: .utf8) } ?? "?"
        if values.count == (peripheral.services?.first?.characteristics?.count ?? 0) { stop() }
    }
}

@main
struct HardwareProbe {
    @MainActor static func main() async {
        var arguments = CommandLine.arguments.dropFirst()
        func usage() -> Never {
            print("usage: achroma-probe <bulb-uuid> [rounds] [transcript-file] | achroma-probe <bulb-uuid> info")
            print("`achroma-cli scan` lists the UUIDs.")
            exit(2)
        }
        guard let id = arguments.popFirst().flatMap(UUID.init(uuidString:)) else { usage() }
        let bulb = BulbID(id)
        if arguments.first == "info" {
            let reader = DeviceInfoReader(bulb: bulb)
            reader.start()
            _ = await waitFor(.seconds(20)) { reader.finished }
            reader.stop()
            print(reader.values.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n"))
            return
        }
        var repeats = 3
        if let given = arguments.popFirst() {
            guard let count = Int(given), count > 0 else { usage() }
            repeats = count
        }
        let transcriptPath = arguments.popFirst()
        do {
            let probe = try await Probe(bulb: bulb)
            guard await probe.ready() else { throw ProbeError("could not connect: \(probe.light.connection)") }
            guard let original = probe.light.reported?.brightness.raw else { throw ProbeError("no report") }
            print("original brightness raw \(original), lamp \(probe.light.reported!.isOn ? "on" : "off")")
            for round in 1...repeats {
                print("-- round \(round)")
                for delay in [0, 20, 80] { await probe.cutOffWriteKeepsQueue(releaseAfterMs: delay) }
                for inFlight in [true, false] { await probe.intentAfterCutOffWrite(whileInFlight: inFlight) }
                for delay in [0, 10, 100, 500] { await probe.quickReopen(afterMs: delay) }
                for delay in [0, 50] { await probe.earlierFirstRead(reopenAfterMs: delay) }
            }
            let restored = await probe.restore(raw: original)
            let passed = probe.results.count { $0.passed }
            print("\(passed)/\(probe.results.count) passed; brightness restored to raw \(original): \(restored)")
            if let transcriptPath {
                try transcript.joined(separator: "\n").write(toFile: transcriptPath, atomically: true, encoding: .utf8)
            }
            if passed < probe.results.count || !restored { exit(1) }
        } catch {
            print("probe failed: \(error)")
            if let transcriptPath {
                try? transcript.joined(separator: "\n").write(toFile: transcriptPath, atomically: true, encoding: .utf8)
            }
            exit(1)
        }
    }
}
