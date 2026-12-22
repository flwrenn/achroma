import Foundation
import Observation

public enum Connection: Equatable, Sendable {
    /// Bluetooth is not on, and `LightStore.bluetooth` says why. No connection is attempted until it is.
    case waitingForBluetooth
    case connecting, connected
    /// The link is up, but the bulb did not report its state in time.
    case noReport
    case needsPairing, unreachable
    /// Released after the idle delay so the phone's Hue app can reach the bulb. The next intent reconnects.
    case idle

    var acceptsReports: Bool { self == .connected || self == .noReport }

    /// Whether the bulb's state is on its way: connected, or still getting there.
    var awaitsReport: Bool {
        switch self {
        case .waitingForBluetooth, .connecting, .connected: true
        case .noReport, .needsPairing, .unreachable, .idle: false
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
            if connection != .connected {
                reportDeadline = nil
                reportedIsCurrent = false
            }
            // Once the wait ends, a late report must not fire a forgotten press.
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
        case .waitingForBluetooth, .connecting, .connected, .noReport, .idle: return true
        case .needsPairing, .unreachable: return false
        }
    }

    /// True once every intent has been written and the bulb has confirmed it or its target timed out.
    public var isSettled: Bool { inFlight == nil && pending == nil && target.isEmpty && !heldPowerToggle }

    public static let targetTimeout: Duration = .seconds(2)
    static let firstReportTimeout: Duration = .seconds(5)

    /// On, or asked to be. A light told to turn on before its first state counts, so what follows the power reaches it.
    var isHeadedOn: Bool { (target.isOn ?? reported?.isOn ?? false) != heldPowerToggle }

    /// `nil` once the store forgot this light, so a reference something still holds cannot reach the bulb again.
    private var link: (any BulbLink)?
    private let sleep: @Sendable (Duration) async throws -> Void
    private let connectionChanged: (Light) -> Void

    /// Intents collected while a write is in flight, sent as one write when it finishes.
    private var pending: LightPatch?
    /// The write the bulb has not acknowledged yet. Its values may not be on the bulb, so nothing confirms them.
    private var inFlight: Write?
    /// The write now queued or in flight is one that a drop cut off, with nothing asked since. A second cut gives it up,
    /// or a bulb that drops at every write would be connected and dropped without end. The next intent clears it.
    private var isResending = false
    /// Requested values not yet confirmed by the bulb, laid over `reported` in `displayed`.
    private var target = LightPatch()
    /// Each field's running expiry. A new intent or a newer expiry replaces the token, voiding the old timer.
    private var expiryTokens: [LightPatch.Field: Int] = [:]
    private var nextToken = 0
    /// Whether `reported` came from the present connection. It turns false whenever the connection is not up.
    private var reportedIsCurrent = false
    @ObservationIgnored private var reportDeadline: Task<Void, Never>? {
        didSet { oldValue?.cancel() }
    }
    /// A power toggle made while `reported` is not current, waiting for the bulb's report to decide it.
    private var heldPowerToggle = false
    /// Identifies the connection whose events, first read and write failures still apply.
    private(set) var connectToken = 0

    private struct Write {
        let patch: LightPatch
        /// `connectToken` when it went out.
        let token: Int
        /// The idle release cut it off, so it is not sent again: by the time the app opens, the phone may have changed
        /// the light.
        var wasReleased = false
    }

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
        if !reportedIsCurrent { reconnectIfDropped() }
        guard !reportedIsCurrent, connection.awaitsReport else { return setPower(!(requested?.isOn ?? false)) }
        heldPowerToggle.toggle()
    }

    /// Connects again after the bulb was unreachable, silent, or refused an unpaired connection.
    public func retry() {
        switch connection {
        case .unreachable, .idle:
            connect()
        case .needsPairing, .noReport:
            // The link can stay up with a read outstanding. A connect alone would do nothing.
            link?.disconnect(id)
            connect()
        case .waitingForBluetooth, .connecting, .connected:
            break
        }
    }

    // MARK: Write path

    private func enqueue(_ patch: LightPatch) {
        // A later scene or power change says outright what the light should be, so it replaces a held toggle.
        if patch.isOn != nil { heldPowerToggle = false }
        for field in patch.movedFields { expiryTokens[field] = nil }
        // A power change makes the bulb report its fade as brightness, so the brightness it rests on is held as a
        // target. Only a current report says where it rests.
        if patch.isOn != nil, reportedIsCurrent, target.brightness == nil { target.brightness = reported?.brightness }
        target = target.merged(
            with: LightPatch(isOn: patch.isOn, brightness: patch.brightness, color: patch.color, effect: patch.effect))
        pending = pending.map { $0.merged(with: patch) } ?? patch
        isResending = false
        flush()
        // The idle release may still be finishing a write it cut off, and that write leaves the queue for the app.
        // This intent is the user acting, so it reconnects now instead of waiting behind the write.
        if inFlight != nil, connection == .idle { connect() }
    }

    private func flush() {
        guard inFlight == nil, let patch = pending, let link else { return }
        guard connection == .connected else {
            reconnectIfDropped()
            return
        }
        pending = nil
        inFlight = Write(patch: patch, token: connectToken)
        Task {
            do {
                try await link.write(HueCodec.encode(patch), to: id)
                writeFinished(error: nil)
            } catch {
                writeFinished(error: error as? LinkError ?? .other(String(describing: error)))
            }
        }
    }

    private func writeFinished(error: LinkError?) {
        guard let write = inFlight else { return }
        let patch = write.patch
        inFlight = nil
        lastWriteError = error
        // The link died under this write, so it goes back in the queue for the next connection. Every value in it says
        // outright what the light should be, so it does no harm if the bulb had already taken it.
        if error == .unreachable, !write.wasReleased, link != nil, !isResending {
            // What was asked meanwhile goes out with it, and gets a second try of its own.
            isResending = pending == nil
            pending = pending.map(patch.merged(with:)) ?? patch
        }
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
        // to that link, so they wait for the event. A write from an earlier connection says nothing about this one.
        if error == .unreachable, connection == .connected, write.token == connectToken { return }
        // The idle release cut this write off. What is queued waits for the app to open, because a reconnect for it
        // would take the bulb back from the phone with no window open.
        if connection == .idle { return }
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
        // A value queued has not reached the bulb and an unacknowledged one may not have, so a fade passing through it
        // confirms nothing.
        let unsent = (pending?.movedFields ?? []).union(inFlight?.patch.movedFields ?? [])
        for field in target.fields.subtracting(unsent) where target.isConfirmed(field, by: state) {
            target.clear(field)
            expiryTokens[field] = nil
        }
        if connection == .noReport { connection = .connected }
        guard connection == .connected, !reportedIsCurrent else { return }
        reportDeadline = nil
        reportedIsCurrent = true
        guard heldPowerToggle else { return }
        heldPowerToggle = false
        if let requested { setPower(!requested.isOn) }
    }

    /// - Parameter token: `connectToken` when the connection came up. A reply can land after a newer connection
    ///   began, and the state it carries is from before that connection, so it decides nothing for it.
    private func readState(_ token: Int) async {
        guard connectToken == token, connection == .connected, !reportedIsCurrent, let link else { return }
        // A notification can answer even if the read fails. Bound the wait from the start in case the read hangs.
        reportDeadline = Task { [weak self, sleep] in
            try? await sleep(Self.firstReportTimeout)
            guard !Task.isCancelled else { return }
            self?.connection = .noReport
        }
        do {
            let data = try await link.readState(of: id)
            let state = try HueCodec.decodeState(data)
            guard connectToken == token, connection.acceptsReports, !reportedIsCurrent else { return }
            linkLog.notice("\(self.id, privacy: .public) reports \(state.isOn ? "on" : "off", privacy: .public)")
            receive(state)
        } catch {
            linkLog.notice(
                "\(self.id, privacy: .public) first read failed: \(String(describing: error), privacy: .public)")
            if connectToken == token, error as? LinkError == .notPaired, connection != .waitingForBluetooth {
                connection = .needsPairing
            }
        }
    }

    // MARK: Called by LightStore

    /// The store calls this only while Bluetooth is on. Before that, the link has nothing to connect with.
    func connect() {
        guard let link else { return }
        connection = .connecting
        connectToken = link.connect(id)
    }

    func reconnectIfDropped() {
        switch connection {
        case .idle, .unreachable, .noReport: retry()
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

    /// The idle release. A light settles on idle at once, so a late drop or the late failure of a write finds it released
    /// and reconnects nothing. One that needs pairing settles on idle when its drop arrives, if its refused link was
    /// still up; otherwise no drop comes and it keeps waiting for the user.
    func release() {
        switch connection {
        case .connecting, .connected, .noReport, .unreachable: connection = .idle
        case .waitingForBluetooth, .needsPairing, .idle: break
        }
        // With its session already gone, something else cut the write, and its failure is still on its way.
        if inFlight?.token == connectToken, link?.isReady(id) == true { inFlight?.wasReleased = true }
        link?.disconnect(id)
    }

    func forget() {
        reportDeadline = nil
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
        switch error {
        case nil:
            // Only the drop `release` asks for gets here. The store has removed a light before `forget` disconnects
            // it, and the drop `retry` asks for carries the session it closed, which the reconnect has replaced.
            connection = .idle
        case .notPaired: connection = .needsPairing
        case .unreachable, .other:
            // A released light stays idle: marked unreachable, the write the release cut off would reconnect it to
            // send what is queued with no window open. A refused link keeps the pairing steps for the user.
            if connection != .idle, connection != .needsPairing { connection = .unreachable }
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
