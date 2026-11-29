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
    /// Emitted once the 0007 characteristic is found and notifying, so reads and writes can start.
    case connected(BulbID)
    /// A 0007 notification.
    case state(Data)
    /// `nil` error means the disconnect was requested.
    case disconnected(BulbID, LinkError?)
}

@MainActor
public protocol BulbLink: AnyObject {
    var events: AsyncStream<LinkEvent> { get }
    /// Power on Bluetooth and scan for bulbs advertising service FE0F. Reports `.bluetooth(.pending)` until Bluetooth is on.
    func start()
    /// Connects to a discovered bulb, or to a remembered one retrieved by identifier.
    /// Only valid once `.bluetooth(.on)` arrived; earlier it reports the bulb unreachable.
    func connect(_ bulb: BulbID)
    func disconnect()
    /// Scanning runs while it is wanted and no bulb is connected. It starts out wanted.
    func setScanning(_ wanted: Bool)
    /// Writes to 0007 with response. Throws `.unreachable` when no link carried the write to an answer: none was up,
    /// or it ended first. When the session ended, `.disconnected` says why. Other errors are the bulb's answer.
    func write(_ data: Data) async throws
    /// Reads 0007. Throws as `write` does.
    func readState() async throws -> Data
}
