import Foundation
import Observation

public enum Connection: Equatable, Sendable {
    /// Bluetooth is not on, and `LightStore.bluetooth` says why. No connection is attempted until it is.
    case waitingForBluetooth
    case connecting, connected
    case needsPairing, unreachable
    /// Released after the idle delay so the phone's Hue app can reach the bulb. The next intent reconnects.
    case idle

    /// Whether the bulb's state is on its way: connected, or still getting there.
    var awaitsReport: Bool {
        switch self {
        case .waitingForBluetooth, .connecting, .connected: true
        case .needsPairing, .unreachable, .idle: false
        }
    }
}

/// One remembered bulb: its connection, its state, and its write queue. The only owner of that bulb's state.
@MainActor @Observable
public final class Light: Identifiable {
    public nonisolated let id: BulbID
    /// The bulb's advertised name, remembered by the store so it shows before the bulb is seen again.
    public private(set) var name: String?
    public private(set) var connection: Connection = .waitingForBluetooth {
        didSet {
            guard connection != oldValue else { return }
            linkLog.notice(
                "\(self.id, privacy: .public) connection \(String(describing: oldValue), privacy: .public) -> \(String(describing: self.connection), privacy: .public)"
            )
            if connection != .connected { reportedIsCurrent = false }
            // No report is coming, so a held toggle must not fire on some later connection.
            if !connection.awaitsReport { heldPowerToggle = false }
            connectionChanged(self)
        }
    }
    /// The last state the bulb sent.
    public private(set) var reported: LightState?
    /// Why the most recent write failed, `nil` once a write succeeds.
    public private(set) var lastWriteError: LinkError?

    /// `reported` with the latest requested value per field laid over it, and a held power toggle applied.
    public var displayed: LightState? {
        guard var state = requested else { return nil }
        if heldPowerToggle { state.isOn.toggle() }
        return state
    }

    private var requested: LightState? { reported.map(target.applied(to:)) }

    /// `displayed` rests on a state from before this connection, and the phone or an automation may have changed
    /// the bulb since. False once the bulb is known to be out of reach, which the interface says on its own.
    public var isUnconfirmed: Bool {
        guard reported != nil, !reportedIsCurrent else { return false }
        switch connection {
        case .waitingForBluetooth, .connecting, .connected, .idle: return true
        case .needsPairing, .unreachable: return false
        }
    }

    /// True once every intent has been written and the bulb has confirmed it or its target timed out.
    public var isSettled: Bool { inFlight == nil && pending == nil && target.isEmpty && !heldPowerToggle }

    public static let targetTimeout: Duration = .seconds(2)
    /// The longest a check made while the app is closed holds the bulb from the phone.
    static let checkDeadline: Duration = .seconds(10)

    /// On, or asked to be. A light told to turn on before its first state counts, so what follows the power reaches it.
    var isHeadedOn: Bool { (target.isOn ?? reported?.isOn ?? false) != heldPowerToggle }

    /// `nil` once the store forgot this light, so a reference something still holds cannot reach the bulb again.
    private var link: (any BulbLink)?
    private let sleep: @Sendable (Duration) async throws -> Void
    private let connectionChanged: (Light) -> Void

    /// Intents collected while a write is in flight, sent as one write when it finishes.
    private var pending: LightPatch?
    /// The write the bulb has not acknowledged yet. Its values are not on the bulb, so nothing confirms them.
    private var inFlight: LightPatch?
    /// Requested values not yet confirmed by the bulb, laid over `reported` in `displayed`.
    private var target = LightPatch()
    /// Each field's running expiry. A new intent or a newer expiry replaces the token, voiding the old timer.
    private var expiryTokens: [LightPatch.Field: Int] = [:]
    private var nextToken = 0
    /// Whether `reported` came from the present connection. It turns false whenever the connection is not up.
    private var reportedIsCurrent = false
    /// A power toggle made while `reported` is not current, waiting for the bulb's report to decide it.
    private var heldPowerToggle = false
    /// A check made while the app is closed owns the connection: it only reads, then lets go, at the latest by its
    /// deadline. Only the check letting go, the app opening, or the user acting ends that. A change of `connection`
    /// does not, because a drop from an older session can arrive after the check began and before its own session
    /// connects.
    private var checkOwnsConnection = false
    /// Counts connects, so a read or a check deadline acts only on the connection that started it.
    private var connectToken = 0

    init(
        id: BulbID,
        name: String?,
        link: any BulbLink,
        sleep: @escaping @Sendable (Duration) async throws -> Void,
        connectionChanged: @escaping (Light) -> Void
    ) {
        self.id = id
        self.name = name
        self.link = link
        self.sleep = sleep
        self.connectionChanged = connectionChanged
    }

    // MARK: Intents

    public func setPower(_ on: Bool) { enqueue(LightPatch(isOn: on)) }
    public func setBrightness(_ value: Brightness) { enqueue(LightPatch(brightness: value)) }
    /// The bulb ends a running effect on any color write (measured), so the stop is sent and displayed at once.
    public func setColor(_ color: LightColor) { enqueue(LightPatch(color: color, effect: .stop)) }
    public func startEffect(_ effect: Effect, speed: UInt8) {
        enqueue(LightPatch(effect: .start(effect, speed: speed)))
    }
    public func stopEffect() { enqueue(LightPatch(effect: .stop)) }
    public func apply(_ scene: LightScene) { enqueue(scene.patch.lightPatch) }

    /// Switches the light to the opposite of its present state.
    ///
    /// After an idle release or a drop, `reported` is the last state seen, and the phone or a Hue automation may
    /// have changed the bulb since. Deciding the toggle on it would send the bulb the state it is already in. So
    /// until the bulb reports on the new connection the toggle is held: it shows at once, a second press undoes
    /// it, and the report decides which way it goes.
    public func togglePower() {
        if !reportedIsCurrent { takeOver() }
        guard !reportedIsCurrent, connection.awaitsReport else { return setPower(!(requested?.isOn ?? false)) }
        heldPowerToggle.toggle()
    }

    /// Connects again after the bulb was unreachable or refused an unpaired connection.
    public func retry() {
        switch connection {
        case .unreachable, .idle:
            connect()
        case .needsPairing:
            // The refused link can stay up, so drop it to make the bulb ask for pairing again.
            link?.disconnect(id)
            connect()
        case .waitingForBluetooth, .connecting, .connected:
            break
        }
    }

    // MARK: Write path

    private func enqueue(_ patch: LightPatch) {
        checkOwnsConnection = false
        // A later scene or power change says outright what the light should be, so it replaces a held toggle.
        if patch.isOn != nil { heldPowerToggle = false }
        for field in patch.movedFields { expiryTokens[field] = nil }
        // A power change makes the bulb report its fade as brightness, so the brightness it rests on is held as a
        // target. Only a current report says where it rests.
        if patch.isOn != nil, reportedIsCurrent, target.brightness == nil { target.brightness = reported?.brightness }
        target = target.merged(
            with: LightPatch(isOn: patch.isOn, brightness: patch.brightness, color: patch.color, effect: patch.effect))
        pending = pending.map { $0.merged(with: patch) } ?? patch
        flush()
    }

    private func flush() {
        // A check only reads: intents left queued wait for the app or a new intent, rather than overwriting what the
        // Hue app set since. Whatever calls this, a check's connection neither carries the queue nor gets replaced
        // by a reconnect for it, which would also void the check's deadline.
        guard !checkOwnsConnection, inFlight == nil, let patch = pending, let link else { return }
        guard connection == .connected else {
            reconnectIfDropped()
            return
        }
        pending = nil
        inFlight = patch
        Task {
            do {
                try await link.write(HueCodec.encode(patch), to: id)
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
            if error == .notPaired, connection != .waitingForBluetooth { connection = .needsPairing }
        } else {
            for field in settled { scheduleExpiry(field) }
        }
        // A dead link fails the write before its `.disconnected` arrives. Flushing now would hand the queued intents
        // to that link, so they wait for the event.
        if error == .unreachable, connection == .connected { return }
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
        if connection == .connected { decideHeldToggle() }
    }

    /// Called once the bulb has reported on this connection, or once it is clear that it will not.
    private func decideHeldToggle() {
        reportedIsCurrent = true
        guard heldPowerToggle else { return }
        heldPowerToggle = false
        if let requested { setPower(!requested.isOn) }
    }

    /// - Parameter token: `connectToken` when the connection came up. A release and a new check can land before
    ///   this runs or while it waits, and that later connection is not this read's to decide or end.
    private func readState(_ token: Int) async {
        defer {
            if checkOwnsConnection, connectToken == token { letGoAfterCheck() }
        }
        guard connectToken == token else { return }
        do {
            guard let data = try await link?.readState(of: id) else { return }
            let state = try HueCodec.decodeState(data)
            guard connectToken == token else { return }
            linkLog.notice("\(self.id, privacy: .public) reports \(state.isOn ? "on" : "off", privacy: .public)")
            receive(state)
        } catch {
            linkLog.notice(
                "\(self.id, privacy: .public) first read failed: \(String(describing: error), privacy: .public)")
            guard connectToken == token else { return }
            if error as? LinkError == .notPaired {
                if connection != .waitingForBluetooth { connection = .needsPairing }
                return
            }
            // A failed first read leaves `reported` as it was until the next notification. A held toggle falls
            // back to the last state seen and is not left waiting for a notification that may be long in coming.
            if connection == .connected { decideHeldToggle() }
        }
    }

    // MARK: Called by LightStore

    /// The store calls this only while Bluetooth is on. Before that, the link has nothing to connect with.
    func connect() {
        guard let link else { return }
        connectToken += 1
        connection = .connecting
        link.connect(id)
    }

    /// Connects only to read the bulb's state, then lets go again. A failed connect stays quiet: nothing is on
    /// screen, and opening the app reconnects.
    func check() {
        switch connection {
        case .idle, .unreachable:
            checkOwnsConnection = true
            connect()
            let token = connectToken
            // A read the bulb never answers, or a stale drop from an older session that cleared the flag above and
            // left the check's own session pending or up, would otherwise hold the bulb from the phone. The light's
            // state cannot tell that session apart, so the deadline cancels it whatever the state says.
            Task { [weak self, sleep] in
                try? await sleep(Self.checkDeadline)
                guard let self, self.connectToken == token, self.checkOwnsConnection else { return }
                self.letGoAfterCheck()
            }
        case .waitingForBluetooth, .connecting, .connected, .needsPairing: break
        }
    }

    private func letGoAfterCheck() {
        checkOwnsConnection = false
        release()
    }

    /// The app opened or the user acted, so a check's connection, up or on its way, becomes the app's. Only these
    /// take a check over: a reconnect that a failed write starts must not, or the check would send the old queue.
    func takeOver() {
        let checking = checkOwnsConnection
        checkOwnsConnection = false
        // The check skipped what was queued when it connected.
        if checking, connection == .connected { flush() }
        reconnectIfDropped()
    }

    func reconnectIfDropped() {
        switch connection {
        case .idle, .unreachable: connect()
        case .waitingForBluetooth, .connecting, .connected, .needsPairing: break
        }
    }

    /// Bluetooth came on while the app is closed. Reopening reconnects.
    func standBy() { connection = .idle }

    /// - Parameter startingUp: false when Bluetooth is off or not allowed, so no report is on its way.
    func bluetoothWentAway(startingUp: Bool) {
        connection = .waitingForBluetooth
        if !startingUp { heldPowerToggle = false }
    }

    /// The idle release. Settles on idle before the drop arrives: a drop seen while connecting reads as retry's own.
    func release() {
        switch connection {
        case .connecting, .connected: connection = .idle
        case .waitingForBluetooth, .needsPairing, .unreachable, .idle: break
        }
        link?.disconnect(id)
    }

    func forget() {
        link?.disconnect(id)
        link = nil
        heldPowerToggle = false
        pending = nil
        target = LightPatch()
        expiryTokens = [:]
    }

    func rename(_ name: String) { self.name = name }

    func linkConnected() {
        connection = .connected
        flush()
        let token = connectToken
        Task { await readState(token) }
    }

    func linkNotified(_ data: Data) {
        if let state = try? HueCodec.decodeState(data) { receive(state) }
    }

    func linkDisconnected(_ error: LinkError?) {
        let wasConnected = connection == .connected
        let checking = checkOwnsConnection
        switch error {
        case nil:
            // The drop `retry` asked for arrives after its reconnect began; the link holds that reconnect until
            // the old link has closed, so stay connecting.
            if connection != .connecting { connection = .idle }
        case .notPaired: connection = .needsPairing
        // A refused link the bulb drops later still needs pairing: reading it as unreachable would hide the steps,
        // and a reconnect on sight would raise the pairing prompt unasked.
        case .unreachable where connection == .needsPairing, .other where connection == .needsPairing: break
        // A failed check stays quiet: idle keeps the last state seen marked unconfirmed, and reopening reconnects.
        case .unreachable, .other: connection = checking ? .idle : .unreachable
        }
        // Intents queued behind a write that the drop failed reconnect here. A failed connect must not, or it
        // would retry forever.
        if wasConnected { flush() }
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
