import Foundation

/// A bulb's CoreBluetooth peripheral identifier. Stable per Mac, so it can be remembered.
public struct BulbID: Hashable, Sendable, Codable, CustomStringConvertible {
    public let uuid: UUID
    public init(_ uuid: UUID) { self.uuid = uuid }
    public var description: String { uuid.uuidString }
}

public enum BluetoothAvailability: Sendable, Equatable {
    case on, off, unauthorized
    /// Not powered on yet: starting, resetting, or waiting for the user to answer macOS's Bluetooth permission dialog.
    case pending(awaitingPermission: Bool)
}

public enum LinkError: Error, Sendable, Equatable {
    /// The bulb refused an unbonded connection ("insufficient authentication" or "insufficient encryption").
    case notPaired
    case unreachable
    case other(String)
}

public enum LinkEvent: Sendable, Equatable {
    case bluetooth(BluetoothAvailability)
    case discovered(BulbID, name: String, rssi: Int)
    case session(BulbID, token: Int, SessionEvent)
}

public enum SessionEvent: Sendable, Equatable {
    /// Emitted once the 0007 characteristic is found and notifying, so reads and writes can start.
    case connected
    /// A 0007 notification from that bulb.
    case state(Data)
    /// `nil` error means the disconnect was requested.
    case disconnected(LinkError?)
}

/// Carries one session per bulb, so several bulbs can be connected at once.
@MainActor
public protocol BulbLink: AnyObject {
    var events: AsyncStream<LinkEvent> { get }
    /// Power on Bluetooth. Reports `.bluetooth(.pending)` until Bluetooth is on.
    func start()
    /// Connects to a discovered bulb, or to a remembered one retrieved by identifier.
    /// Only valid once `.bluetooth(.on)` arrived; earlier it reports the bulb unreachable.
    /// Returns the session's token. Each new attempt gets a unique token, even if refused immediately.
    func connect(_ bulb: BulbID) -> Int
    func disconnect(_ bulb: BulbID)
    /// Whether the bulb's session is up now. A `.connected` event can be read after the session it announced ended,
    /// or before a newer one is up, so the event alone does not say a link is there.
    func isReady(_ bulb: BulbID) -> Bool
    /// Scans for bulbs advertising service FE0F exactly while wanted and Bluetooth is on. The store decides when.
    func setScanning(_ wanted: Bool)
    /// Writes to the bulb's 0007 with response. Throws `.unreachable` when no link carried the write to an answer:
    /// none was up, or it ended first. When the session ended, `.disconnected` says why. Other errors are the bulb's
    /// answer.
    func write(_ data: Data, to bulb: BulbID) async throws
    /// Reads the bulb's 0007. Throws as `write` does.
    func readState(of bulb: BulbID) async throws -> Data
}
