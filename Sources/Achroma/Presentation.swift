import BulbKit

/// What the window and the panel show for the store's connection, decided in one place.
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
    /// Shown above the controls when the bulb dropped but its last state is still on screen.
    let alert: String?
    /// The panel shows a status line only when something is off.
    let isQuiet: Bool

    @MainActor
    init(store: LightStore) {
        let name = store.bulbName ?? "Your light"
        self.name = name
        let controlsOr: (Message) -> Stage = { message in store.displayed.map(Stage.controls) ?? .message(message) }
        var alert: String?
        switch store.connection {
        case .bluetoothStarting(awaitingPermission: true):
            (status, tone, stage) = ("Waiting for Bluetooth access", .pending, .message(.awaitingPermission))
        case .bluetoothStarting(awaitingPermission: false):
            (status, tone, stage) = ("Starting Bluetooth…", .pending, controlsOr(.bluetoothStarting))
        case .bluetoothOff:
            (status, tone, stage) = ("Bluetooth is off", .problem, .message(.bluetoothOff))
        case .unauthorized:
            (status, tone, stage) = ("Bluetooth not allowed", .problem, .message(.unauthorized))
        case .searching:
            (status, tone, stage) = ("Looking for lights", .pending, .choose)
        case .connecting:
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
        self.alert = alert
        switch store.connection {
        case .connected, .idle: isQuiet = true
        default: isQuiet = false
        }
    }

    static func unreachableText(_ name: String) -> String {
        "Can't reach \(name). Close the Hue app on your phone and try again."
    }
}
