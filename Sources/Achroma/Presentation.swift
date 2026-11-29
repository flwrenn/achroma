import BulbKit
import Foundation

/// What the window and the panel show for Bluetooth and the selected target, decided in one place.
struct Presentation {
    enum Tone { case live, pending, problem }

    enum Stage {
        case controls(LightState)
        case choose
        case message(Message)
    }

    enum Message {
        case bluetoothOff, unauthorized
        case bluetoothStarting, awaitingPermission
        case connecting
        case needsPairing
        case unreachable
    }

    let name: String
    let status: String
    let tone: Tone
    let stage: Stage
    /// Shown above the controls when a bulb dropped but its last state is still on screen.
    let alert: String?
    /// The panel shows a status line only when something is off.
    let isQuiet: Bool

    @MainActor
    init(store: LightStore) {
        let target = store.target
        let name = switch target?.id {
        case .all: "All lights"
        case .light, nil: target?.lights.first?.name ?? "Your light"
        }
        self.name = name
        let controlsOr: (Message) -> Stage = { message in (target?.displayed).map(Stage.controls) ?? .message(message) }
        var alert: String?
        var isQuiet = false
        switch (store.bluetooth, target) {
        case (.pending(awaitingPermission: true), _):
            (status, tone, stage) = ("Waiting for Bluetooth access", .pending, .message(.awaitingPermission))
        case (.pending(awaitingPermission: false), _):
            (status, tone, stage) = ("Starting Bluetooth…", .pending, controlsOr(.bluetoothStarting))
        case (.off, _):
            (status, tone, stage) = ("Bluetooth is off", .problem, .message(.bluetoothOff))
        case (.unauthorized, _):
            (status, tone, stage) = ("Bluetooth not allowed", .problem, .message(.unauthorized))
        case (.on, nil):
            (status, tone, stage) = ("Looking for lights", .pending, .choose)
        case let (.on, target?):
            let lights = target.lights
            if case .light = target.id, let light = lights.first {
                switch light.connection {
                case .waitingForBluetooth, .connecting:
                    (status, tone, stage) = ("Connecting…", .pending, controlsOr(.connecting))
                case .connected:
                    (status, tone, stage) = ("Connected over Bluetooth", .live, controlsOr(.connecting))
                case .idle:
                    // Released so the phone can reach the bulb. The next intent reconnects without fuss.
                    (status, tone, stage) = ("Ready over Bluetooth", .live, controlsOr(.connecting))
                case .needsPairing:
                    (status, tone, stage) = ("Not paired", .problem, .message(.needsPairing))
                case .unreachable:
                    (status, tone, stage) = ("Can't reach \(name)", .problem, controlsOr(.unreachable))
                    alert = Self.unreachableText(name)
                }
                isQuiet = light.connection == .connected || light.connection == .idle
            } else {
                let connected = lights.count { $0.connection == .connected }
                let unreachable = lights.filter { $0.connection == .unreachable }
                isQuiet = lights.allSatisfy { $0.connection == .connected || $0.connection == .idle }
                if connected == lights.count {
                    status = "\(lights.count) lights connected"
                } else if isQuiet {
                    status = "Ready over Bluetooth"
                } else {
                    status = "\(connected) of \(lights.count) connected"
                }
                let troubled = !unreachable.isEmpty || lights.contains { $0.connection == .needsPairing }
                tone = troubled ? .problem : isQuiet ? .live : .pending
                stage = controlsOr(unreachable.count == lights.count ? .unreachable : .connecting)
                if !unreachable.isEmpty {
                    alert = Self.unreachableText(ListFormatter.localizedString(byJoining: unreachable.map { $0.name ?? "a light" }))
                }
            }
        }
        self.alert = alert
        self.isQuiet = isQuiet
    }

    static func unreachableText(_ name: String) -> String {
        "Can't reach \(name). Close the Hue app on your phone and try again."
    }
}
