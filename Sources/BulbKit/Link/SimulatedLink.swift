import Foundation

/// A link to bulbs that exist only in memory and always behave: Bluetooth is on, every bulb advertises, connects
/// after a short delay, and takes each write. For running the interface without a bulb.
@MainActor
public final class SimulatedLink: BulbLink {
    public struct Bulb: Sendable {
        public let id: BulbID
        public var name: String
        public var state: LightState
        public var rssi: Int

        public init(id: BulbID = BulbID(UUID()), name: String, state: LightState, rssi: Int = -55) {
            self.id = id
            self.name = name
            self.state = state
            self.rssi = rssi
        }
    }

    public let events: AsyncStream<LinkEvent>
    /// Every bulb in range, with the state it is in now.
    public private(set) var bulbs: [Bulb]

    private let continuation: AsyncStream<LinkEvent>.Continuation
    private let connectDelay: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private var connected: Set<BulbID> = []
    /// The connect in progress per bulb. A disconnect or a newer connect replaces the token, voiding the old one.
    private var connecting: [BulbID: Int] = [:]
    private var nextToken = 0
    private var started = false
    private var scanning = false

    public init(
        bulbs: [Bulb],
        connectDelay: Duration = .milliseconds(400),
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.bulbs = bulbs
        self.connectDelay = connectDelay
        self.sleep = sleep
        (events, continuation) = AsyncStream.makeStream()
    }

    public func start() {
        started = true
        continuation.yield(.bluetooth(.on))
        advertise()
    }

    public func setScanning(_ wanted: Bool) {
        guard wanted != scanning else { return }
        scanning = wanted
        advertise()
    }

    public func connect(_ bulb: BulbID) {
        guard started, bulbs.contains(where: { $0.id == bulb }) else {
            continuation.yield(.disconnected(bulb, .unreachable))
            return
        }
        guard !connected.contains(bulb) else { return }
        nextToken += 1
        let token = nextToken
        connecting[bulb] = token
        Task { [sleep, connectDelay] in
            try? await sleep(connectDelay)
            guard connecting[bulb] == token else { return }
            connecting[bulb] = nil
            connected.insert(bulb)
            continuation.yield(.connected(bulb))
        }
    }

    public func disconnect(_ bulb: BulbID) {
        guard connecting.removeValue(forKey: bulb) != nil || connected.remove(bulb) != nil else { return }
        continuation.yield(.disconnected(bulb, nil))
    }

    public func isReady(_ bulb: BulbID) -> Bool { connected.contains(bulb) }

    public func write(_ data: Data, to bulb: BulbID) async throws {
        guard connected.contains(bulb), let index = bulbs.firstIndex(where: { $0.id == bulb }) else {
            throw LinkError.unreachable
        }
        let patch = try HueCodec.decodePatch(data)
        var state = patch.applied(to: bulbs[index].state)
        // A color write ends a running effect by itself, as on the real bulb.
        if patch.color != nil, patch.effect == nil { state.effect = nil }
        bulbs[index].state = state
        continuation.yield(.state(bulb, HueCodec.encode(state)))
    }

    public func readState(of bulb: BulbID) async throws -> Data {
        guard connected.contains(bulb), let simulated = bulbs.first(where: { $0.id == bulb }) else {
            throw LinkError.unreachable
        }
        return HueCodec.encode(simulated.state)
    }

    private func advertise() {
        guard started, scanning else { return }
        for bulb in bulbs { continuation.yield(.discovered(bulb.id, name: bulb.name, rssi: bulb.rssi)) }
    }
}
