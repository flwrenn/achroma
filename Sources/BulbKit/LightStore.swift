import Foundation
import Observation

public struct DiscoveredBulb: Hashable, Sendable, Identifiable {
    public let id: BulbID
    public var name: String
    public var rssi: Int
}

public enum Connection: Equatable, Sendable {
    /// Bluetooth has not powered on yet. No connection is attempted until it does.
    case bluetoothStarting(awaitingPermission: Bool)
    case bluetoothOff, unauthorized
    case searching
    case connecting(BulbID)
    case connected(BulbID)
    case needsPairing(BulbID)
    case unreachable(BulbID)
    /// Released after the idle delay so the phone's Hue app can reach the bulb. The next intent reconnects.
    case idle(BulbID)

    public var bulb: BulbID? {
        switch self {
        case .bluetoothStarting, .bluetoothOff, .unauthorized, .searching: nil
        case let .connecting(id), let .connected(id), let .needsPairing(id), let .unreachable(id), let .idle(id): id
        }
    }

    /// Whether the bulb's state is on its way: connected, or still getting there.
    var awaitsReport: Bool {
        switch self {
        case .bluetoothStarting, .connecting, .connected: true
        case .bluetoothOff, .unauthorized, .searching, .needsPairing, .unreachable, .idle: false
        }
    }
}

/// The only owner of light state. Views read `displayed` and `connection` and call intents.
@MainActor @Observable
public final class LightStore {
    public private(set) var connection: Connection = .bluetoothStarting(awaitingPermission: false) {
        didSet {
            guard connection != oldValue else { return }
            linkLog.notice("connection \(String(describing: oldValue), privacy: .public) -> \(String(describing: self.connection), privacy: .public)")
            if case .connected = connection {} else { reportedIsCurrent = false }
            // No report is coming, so a held toggle must not fire on some later connection.
            if !connection.awaitsReport { heldPowerToggle = false }
            updateScanning()
        }
    }
    /// The last state the bulb sent.
    public private(set) var reported: LightState?
    public private(set) var discovered: [DiscoveredBulb] = []
    /// Why the most recent write failed, `nil` once a write succeeds.
    public private(set) var lastWriteError: LinkError?
    /// The chosen bulb's advertised name, remembered so it shows before the bulb is seen again.
    public private(set) var bulbName: String?

    /// `reported` with the latest requested value per field laid over it, and a held power toggle applied.
    public var displayed: LightState? {
        guard var state = requested else { return nil }
        if heldPowerToggle { state.isOn.toggle() }
        return state
    }

    private var requested: LightState? { reported.map(target.applied(to:)) }

    /// True once every intent has been written and the bulb has confirmed it or its target timed out.
    public var isSettled: Bool { inFlight == nil && pending == nil && target.isEmpty && !heldPowerToggle }

    public static let targetTimeout: Duration = .seconds(2)
    public static let defaultIdleDisconnectDelay: Duration = .seconds(30)
    private static let rememberedBulbKey = "rememberedBulb"
    private static let rememberedNameKey = "rememberedBulbName"

    private let link: any BulbLink
    private let defaults: UserDefaults?
    private let idleDisconnectDelay: Duration
    private let sleep: @Sendable (Duration) async throws -> Void

    private var chosen: BulbID?
    /// Connecting waits for this. Before it, the link has nothing to connect with.
    private var bluetoothOn = false
    /// Intents collected while a write is in flight, sent as one write when it finishes.
    private var pending: LightPatch?
    /// The write the bulb has not acknowledged yet. Its values are not on the bulb, so nothing confirms them.
    private var inFlight: LightPatch?
    /// Requested values not yet confirmed by the bulb, laid over `reported` in `displayed`.
    private var target = LightPatch()
    /// Each field's running expiry. A new intent or a newer expiry replaces the token, voiding the old timer.
    private var expiryTokens: [LightPatch.Field: Int] = [:]
    private var nextToken = 0
    private var inUse = true
    private var idleToken = 0
    /// Whether `reported` came from the present connection. It turns false whenever the connection is not up.
    private var reportedIsCurrent = false
    /// A power toggle made while `reported` is not current, waiting for the bulb's report to decide it.
    private var heldPowerToggle = false
    /// True from the idle release until the app is in use again. Nothing scans or connects by itself meanwhile.
    private var released = false

    /// - Parameter defaults: where the chosen bulb is remembered. `nil` remembers nothing.
    public init(
        link: any BulbLink,
        defaults: UserDefaults? = .standard,
        idleDisconnectDelay: Duration = LightStore.defaultIdleDisconnectDelay,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.link = link
        self.defaults = defaults
        self.idleDisconnectDelay = idleDisconnectDelay
        self.sleep = sleep
        let events = link.events
        Task { [weak self] in
            for await event in events {
                guard let self else { return }
                self.handle(event)
            }
        }
        link.start()
        if let remembered = defaults?.string(forKey: Self.rememberedBulbKey).flatMap(UUID.init(uuidString:)) {
            chosen = BulbID(remembered)
            bulbName = defaults?.string(forKey: Self.rememberedNameKey)
        }
        updateScanning()
    }

    // MARK: Intents

    public func setPower(_ on: Bool) { enqueue(LightPatch(isOn: on)) }
    public func setBrightness(_ value: Brightness) { enqueue(LightPatch(brightness: value)) }
    /// The bulb ends a running effect on any color write (measured), so the stop is sent and displayed at once.
    public func setColor(_ color: LightColor) { enqueue(LightPatch(color: color, effect: .stop)) }
    public func startEffect(_ effect: Effect, speed: UInt8) { enqueue(LightPatch(effect: .start(effect, speed: speed))) }
    public func stopEffect() { enqueue(LightPatch(effect: .stop)) }
    public func apply(_ scene: LightScene) { enqueue(scene.patch.lightPatch) }

    /// Switches the light to the opposite of its present state.
    ///
    /// After an idle release or a drop, `reported` is the last state seen, and the phone or a Hue automation may
    /// have changed the bulb since. Deciding the toggle on it would send the bulb the state it is already in. So
    /// until the bulb reports on the new connection the toggle is held: it shows at once, a second press undoes
    /// it, and the report decides which way it goes.
    public func togglePower() {
        if !reportedIsCurrent { reconnectIfDropped() }
        guard !reportedIsCurrent, connection.awaitsReport else { return setPower(!(requested?.isOn ?? false)) }
        heldPowerToggle.toggle()
    }

    public func choose(_ bulb: BulbID) {
        guard bulb != chosen else { return }
        if let chosen { link.disconnect(chosen) }
        chosen = bulb
        reported = nil
        // Intents and targets were meant for the previous bulb.
        heldPowerToggle = false
        pending = nil
        target = LightPatch()
        expiryTokens = [:]
        defaults?.set(bulb.uuid.uuidString, forKey: Self.rememberedBulbKey)
        remember(name: discovered.first { $0.id == bulb }?.name)
        connect(bulb)
    }

    /// Connects again after the bulb was unreachable or refused an unpaired connection.
    public func retry() {
        switch connection {
        case let .unreachable(bulb), let .idle(bulb):
            connect(bulb)
        case let .needsPairing(bulb):
            // The refused link can stay up, so drop it to make the bulb ask for pairing again.
            link.disconnect(bulb)
            connect(bulb)
        default:
            break
        }
    }

    /// The idle disconnect hook. Call with `true` while a window or panel is visible, `false` when all are closed.
    public func setInUse(_ inUse: Bool) {
        self.inUse = inUse
        idleToken += 1
        if inUse {
            released = false
            updateScanning()
            reconnectIfDropped()
            return
        }
        let token = idleToken
        Task { [weak self, sleep, idleDisconnectDelay] in
            try? await sleep(idleDisconnectDelay)
            guard let self, self.idleToken == token, !self.inUse else { return }
            // Settle on idle before the drop arrives: a drop seen while connecting reads as retry's own.
            switch self.connection {
            case let .connecting(bulb), let .connected(bulb): self.connection = .idle(bulb)
            default: break
            }
            self.released = true
            self.updateScanning()
            if let chosen = self.chosen { self.link.disconnect(chosen) }
        }
    }

    /// The link scans exactly when told. Scanning finds a bulb that is not connected, and stops with the idle release.
    private func updateScanning() {
        if case .connected = connection { return link.setScanning(false) }
        link.setScanning(!released)
    }

    // MARK: Write path

    private func enqueue(_ patch: LightPatch) {
        // A later scene or power change says outright what the light should be, so it replaces a held toggle.
        if patch.isOn != nil { heldPowerToggle = false }
        for field in patch.movedFields { expiryTokens[field] = nil }
        // A power change makes the bulb report its fade as brightness, so the brightness it rests on is held as a
        // target. Only a current report says where it rests.
        if patch.isOn != nil, reportedIsCurrent, target.brightness == nil { target.brightness = reported?.brightness }
        target = target.merged(with: LightPatch(isOn: patch.isOn, brightness: patch.brightness, color: patch.color, effect: patch.effect))
        pending = pending.map { $0.merged(with: patch) } ?? patch
        flush()
    }

    private func flush() {
        guard inFlight == nil, let patch = pending else { return }
        guard case let .connected(bulb) = connection else {
            reconnectIfDropped()
            return
        }
        pending = nil
        inFlight = patch
        Task {
            do {
                try await link.write(HueCodec.encode(patch), to: bulb)
                writeFinished(patch, error: nil)
            } catch {
                writeFinished(patch, error: error as? LinkError ?? .other(String(describing: error)))
            }
        }
    }

    private func writeFinished(_ patch: LightPatch, error: LinkError?) {
        inFlight = nil
        lastWriteError = error
        let superseded = pending?.movedFields ?? []
        let settled = patch.movedFields.subtracting(superseded)
        if let error {
            // Only the values this write carried are lost with it. A brightness it would only have moved, held or
            // on its way from an earlier write, times out instead.
            let lost = patch.fields.subtracting(pending?.fields ?? [])
            for field in lost { target.clear(field) }
            for field in settled.subtracting(lost) { scheduleExpiry(field) }
            if error == .notPaired, let bulb = connection.bulb { connection = .needsPairing(bulb) }
        } else {
            for field in settled { scheduleExpiry(field) }
        }
        // A dead link fails the write before its `.disconnected` arrives. Flushing now would hand the queued intents
        // to that link, so they wait for the event.
        if error == .unreachable, case .connected = connection { return }
        flush()
    }

    private func scheduleExpiry(_ field: LightPatch.Field) {
        nextToken += 1
        let token = nextToken
        expiryTokens[field] = token
        Task { [weak self, sleep] in
            try? await sleep(Self.targetTimeout)
            guard let self, self.expiryTokens[field] == token else { return }
            self.expiryTokens[field] = nil
            self.target.clear(field)
        }
    }

    private func receive(_ state: LightState) {
        reported = state
        // A value queued or unacknowledged has not reached the bulb, so a fade passing through it confirms nothing.
        let unsent = (pending?.movedFields ?? []).union(inFlight?.movedFields ?? [])
        for field in target.fields.subtracting(unsent) where target.isConfirmed(field, by: state) {
            target.clear(field)
            expiryTokens[field] = nil
        }
        if case .connected = connection { decideHeldToggle() }
    }

    /// Called once the bulb has reported on this connection, or once it is clear that it will not.
    private func decideHeldToggle() {
        reportedIsCurrent = true
        guard heldPowerToggle else { return }
        heldPowerToggle = false
        if let requested { setPower(!requested.isOn) }
    }

    // MARK: Link events

    private func connect(_ bulb: BulbID) {
        guard bluetoothOn else { return }
        connection = .connecting(bulb)
        link.connect(bulb)
    }

    private func reconnectIfDropped() {
        switch connection {
        case let .idle(bulb), let .unreachable(bulb): connect(bulb)
        default: break
        }
    }

    private func handle(_ event: LinkEvent) {
        switch event {
        case let .bluetooth(availability):
            bluetoothOn = availability == .on
            switch availability {
            case .on:
                switch (chosen, inUse) {
                case let (bulb?, true): connect(bulb)
                // Released while the app is closed; reopening reconnects through setInUse(true).
                case let (bulb?, false): connection = .idle(bulb)
                case (nil, _): connection = .searching
                }
            case .off:
                connection = .bluetoothOff
            case .unauthorized:
                connection = .unauthorized
            case let .pending(awaitingPermission):
                connection = .bluetoothStarting(awaitingPermission: awaitingPermission)
            }
        case let .discovered(id, name, rssi):
            if let index = discovered.firstIndex(where: { $0.id == id }) {
                discovered[index].name = name
                discovered[index].rssi = rssi
            } else {
                discovered.append(DiscoveredBulb(id: id, name: name, rssi: rssi))
            }
            if id == chosen, name != bulbName { remember(name: name) }
        case let .connected(id):
            guard id == chosen else { return }
            connection = .connected(id)
            flush()
            Task { await readState(of: id) }
        case let .state(id, data):
            guard id == chosen else { return }
            if let state = try? HueCodec.decodeState(data) { receive(state) }
        case let .disconnected(id, error):
            // The link refuses a connect that raced the power-off by reporting the bulb unreachable.
            guard bluetoothOn, id == chosen else { return }
            let wasConnected = connection == .connected(id)
            switch error {
            case nil:
                // The drop `retry` asked for arrives after its reconnect began; the link holds that reconnect until
                // the old link has closed, so stay connecting.
                if connection != .connecting(id) { connection = .idle(id) }
            case .notPaired: connection = .needsPairing(id)
            case .unreachable, .other: connection = .unreachable(id)
            }
            // Intents queued behind a write that the drop failed reconnect here. A failed connect must not, or it
            // would retry forever.
            if wasConnected { flush() }
        }
    }

    private func remember(name: String?) {
        bulbName = name
        defaults?.set(name, forKey: Self.rememberedNameKey)
    }

    private func readState(of bulb: BulbID) async {
        do {
            receive(try HueCodec.decodeState(try await link.readState(of: bulb)))
        } catch LinkError.notPaired {
            if connection.bulb == bulb { connection = .needsPairing(bulb) }
        } catch {
            // A failed first read leaves `reported` as it was until the next notification. A held toggle falls
            // back to the last state seen and is not left waiting for a notification that may be long in coming.
            if connection == .connected(bulb) { decideHeldToggle() }
        }
    }
}

extension LightPatch {
    enum Field: CaseIterable, Hashable {
        case isOn, brightness, color, effect
    }

    var fields: Set<Field> {
        var fields = Set<Field>()
        if isOn != nil { fields.insert(.isOn) }
        if brightness != nil { fields.insert(.brightness) }
        if color != nil { fields.insert(.color) }
        if effect != nil { fields.insert(.effect) }
        return fields
    }

    /// The fields the bulb moves when it takes this write. A power change fades the brightness as well (measured:
    /// switched on while resting at 102, the bulb reported 63 and then 102).
    var movedFields: Set<Field> { isOn == nil ? fields : fields.union([.brightness]) }

    mutating func clear(_ field: Field) {
        switch field {
        case .isOn: isOn = nil
        case .brightness: brightness = nil
        case .color: color = nil
        case .effect: effect = nil
        }
    }

    func applied(to state: LightState) -> LightState {
        var state = state
        if let isOn { state.isOn = isOn }
        if let brightness { state.brightness = brightness }
        if let color { state.color = color }
        if let effect { state.effect = effect.running }
        return state
    }

    func isConfirmed(_ field: Field, by state: LightState) -> Bool {
        switch field {
        case .isOn: isOn == state.isOn
        case .brightness: brightness == state.brightness
        case .color: color.map { $0.isClose(to: state.color) } ?? false
        case .effect: effect.map { $0.running == state.effect } ?? false
        }
    }
}

extension LightColor {
    /// The bulb reports xy quantized and nudged into its gamut (measured: 0.675, 0.322 read back as 0.6744, 0.3212).
    func isClose(to other: LightColor) -> Bool {
        switch (self, other) {
        case let (.white(a), .white(b)): a == b
        case let (.xy(ax, ay), .xy(bx, by)): abs(ax - bx) < 0.005 && abs(ay - by) < 0.005
        default: false
        }
    }
}
