import Foundation
import Observation

public struct DiscoveredBulb: Hashable, Sendable, Identifiable {
    public let id: BulbID
    public var name: String
    public var rssi: Int
}

/// Owns what the lights share: Bluetooth, the remembered lights, the bulbs in range, and which target the controls
/// act on. Each `Light` owns its own bulb's state.
@MainActor @Observable
public final class LightStore {
    public private(set) var bluetooth: BluetoothAvailability = .pending(awaitingPermission: false)
    /// The remembered lights, in the order they were added.
    public private(set) var lights: [Light] = []
    public private(set) var discovered: [DiscoveredBulb] = []
    /// `nil` only while there are no lights.
    public private(set) var selection: LightTarget.ID?

    /// The bulbs in range that are not remembered yet.
    public var nearby: [DiscoveredBulb] { discovered.filter { light($0.id) == nil } }

    /// The selection resolved. `nil` while there are no lights.
    public var target: LightTarget? { selection.flatMap(target(for:)) }

    public static let defaultIdleDisconnectDelay: Duration = .seconds(30)
    private static let lightsKey = "lights"
    private static let selectionKey = "selection"

    private struct RememberedLight: Codable {
        var id: UUID
        var name: String?
    }

    private let link: any BulbLink
    private let defaults: UserDefaults?
    private let idleDisconnectDelay: Duration
    private let sleep: @Sendable (Duration) async throws -> Void

    private var inUse = true
    private var idleToken = 0
    /// True from the idle release until the app is in use again.
    private var released = false
    private var discovering = false
    private var rescanPending = false
    /// Unreachable bulbs that may have used up their one report in this scan.
    private var needsRescan: Set<BulbID> = []
    /// Bulbs tried on sight within the last `rescanDelay`, which wait out the rest of it before the next try.
    private var retryHeld: Set<BulbID> = []

    /// - Parameter defaults: where the lights and the selection are remembered. `nil` remembers nothing.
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
        if let defaults { restore(from: defaults) }
        updateScanning()
    }

    /// The target an id stands for, or `nil` when it names no light or asks for all of fewer than two.
    public func target(for id: LightTarget.ID) -> LightTarget? {
        switch id {
        case .all: lights.count >= 2 ? LightTarget(id: id, lights: lights) : nil
        case let .light(bulb): light(bulb).map { LightTarget(id: id, lights: [$0]) }
        }
    }

    // MARK: Lights

    /// Remembers the bulb, selects it, and connects it. Changes nothing for a bulb that is already a light.
    @discardableResult
    public func add(_ bulb: BulbID) -> Light {
        if let light = light(bulb) { return light }
        let light = makeLight(bulb, name: discovered.first { $0.id == bulb }?.name)
        lights.append(light)
        selection = .light(bulb)
        remember()
        if bluetooth == .on { light.connect() }
        updateScanning()
        return light
    }

    public func forget(_ bulb: BulbID) {
        guard let index = lights.firstIndex(where: { $0.id == bulb }) else { return }
        lights.remove(at: index).forget()
        needsRescan.remove(bulb)
        if selection.flatMap(target(for:)) == nil { selection = lights.first.map { .light($0.id) } }
        remember()
        updateScanning()
    }

    public func select(_ id: LightTarget.ID) {
        guard target(for: id) != nil else { return }
        selection = id
        remember()
    }

    /// The idle disconnect hook. Call with `true` while a window or panel is visible, `false` when all are closed.
    public func setInUse(_ inUse: Bool) {
        self.inUse = inUse
        idleToken += 1
        if inUse {
            released = false
            updateScanning()
            for light in lights { light.reconnectIfDropped() }
            return
        }
        let token = idleToken
        Task { [weak self, sleep, idleDisconnectDelay] in
            try? await sleep(idleDisconnectDelay)
            guard let self, self.idleToken == token, !self.inUse else { return }
            self.released = true
            self.updateScanning()
            for light in self.lights { light.release() }
        }
    }

    private func connectionChanged(_ light: Light) {
        updateScanning()
        if light.connection == .unreachable {
            needsRescan.insert(light.id)
            if !retryHeld.contains(light.id) { scheduleRescan() }
        } else {
            needsRescan.remove(light.id)
        }
    }

    public static let rescanDelay: Duration = .seconds(20)

    /// With one report per bulb per scan, a bulb seen while connecting may never be reported after failure.
    private func scheduleRescan() {
        guard !rescanPending else { return }
        rescanPending = true
        Task { [weak self, sleep] in
            try? await sleep(Self.rescanDelay)
            guard let self else { return }
            self.rescanPending = false
            self.rescanIfNeeded()
        }
    }

    /// The first sighting reconnects at once, then the bulb waits out the delay. macOS 27 reported the LCA012 about
    /// 4 times a second while scanning (measured), and a bulb that connects and drops again is seen at once by the
    /// fresh scan the drop starts, so without the wait a failing bulb would be tried at every report.
    private func retryOnSight(_ light: Light) {
        guard retryHeld.insert(light.id).inserted else {
            // Another bulb's rescan may have reported this one before its own wait ended.
            needsRescan.insert(light.id)
            return
        }
        light.retry()
        Task { [weak self, sleep, id = light.id] in
            try? await sleep(Self.rescanDelay)
            guard let self else { return }
            self.retryHeld.remove(id)
            if self.needsRescan.contains(id) { self.rescanIfNeeded() }
        }
    }

    private func rescanIfNeeded() {
        guard inUse, needsRescan.contains(where: { !retryHeld.contains($0) }) else { return }
        needsRescan.removeAll()
        link.setScanning(false)
        updateScanning()
    }

    /// Call with `true` while the UI lists nearby bulbs to add, so they are found even with every light connected.
    public func setDiscovering(_ discovering: Bool) {
        self.discovering = discovering
        updateScanning()
    }

    private func light(_ bulb: BulbID) -> Light? { lights.first { $0.id == bulb } }

    private func makeLight(_ bulb: BulbID, name: String?) -> Light {
        Light(id: bulb, name: name, link: link, sleep: sleep) { [weak self] in self?.connectionChanged($0) }
    }

    /// The link scans exactly when told. Scanning finds bulbs to add and lights that are not connected, and stops
    /// with the idle release.
    private func updateScanning() {
        link.setScanning(
            !released && (discovering || lights.isEmpty || lights.contains { !$0.connection.acceptsReports }))
    }

    // MARK: Link events

    private func handle(_ event: LinkEvent) {
        switch event {
        case let .bluetooth(availability):
            bluetooth = availability
            for light in lights {
                switch (availability, inUse) {
                case (.on, true): light.connect()
                // Released while the app is closed; reopening reconnects through setInUse(true).
                case (.on, false): light.standBy()
                case (.pending, _): light.bluetoothWentAway(startingUp: true)
                case (.off, _), (.unauthorized, _): light.bluetoothWentAway(startingUp: false)
                }
            }
        case let .discovered(id, name, rssi):
            if let index = discovered.firstIndex(where: { $0.id == id }) {
                discovered[index].name = name
                discovered[index].rssi = rssi
            } else {
                discovered.append(DiscoveredBulb(id: id, name: name, rssi: rssi))
            }
            guard let light = light(id) else { return }
            if light.name != name {
                light.rename(name)
                remember()
            }
            // The scan runs while a light is not connected, so a bulb switched off at the wall and on again is seen
            // when it comes back. Only an unreachable light reconnects: one that needs pairing waits for the user,
            // and an idle one for the app to open. Nothing on screen, nothing reconnects.
            if inUse, light.connection == .unreachable { retryOnSight(light) }
        case let .session(id, token, event):
            // After a quick reopen the new session can already be ready while the old events are still buffered.
            guard let light = light(id), light.connectToken == token else { return }
            switch event {
            case .connected:
                guard link.isReady(id) else { return }
                light.linkConnected()
            case let .state(data):
                guard link.isReady(id) else { return }
                light.linkNotified(data)
            case let .disconnected(error):
                // The link refuses a connect that raced the power-off by reporting the bulb unreachable.
                guard bluetooth == .on else { return }
                light.linkDisconnected(error)
            }
        }
    }

    // MARK: Memory

    private func restore(from defaults: UserDefaults) {
        let remembered: [RememberedLight]
        if let data = defaults.data(forKey: Self.lightsKey) {
            remembered = (try? JSONDecoder().decode([RememberedLight].self, from: data)) ?? []
        } else if let bulb = defaults.string(forKey: "rememberedBulb").flatMap(UUID.init(uuidString:)) {
            // The one bulb the single-light app remembered. Builds of that app still read these two keys, so they
            // are copied and never removed.
            remembered = [RememberedLight(id: bulb, name: defaults.string(forKey: "rememberedBulbName"))]
        } else {
            return
        }
        lights = remembered.map { makeLight(BulbID($0.id), name: $0.name) }
        let stored = defaults.data(forKey: Self.selectionKey).flatMap {
            try? JSONDecoder().decode(LightTarget.ID.self, from: $0)
        }
        selection = stored.flatMap { target(for: $0)?.id } ?? lights.first.map { .light($0.id) }
        remember()
    }

    private func remember() {
        guard let defaults else { return }
        let remembered = lights.map { RememberedLight(id: $0.id.uuid, name: $0.name) }
        defaults.set(try? JSONEncoder().encode(remembered), forKey: Self.lightsKey)
        defaults.set(selection.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.selectionKey)
    }
}
