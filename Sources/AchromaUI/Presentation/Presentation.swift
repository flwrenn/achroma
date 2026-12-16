import BulbKit
import Foundation

/// Whether the controls may draw a light's state. A state from before this connection is never drawn, lit or dark:
/// greyed out, a lit lamp read as an off one on the dark background, and the phone may have changed the bulb anyway.
enum Readout: Equatable {
    /// Confirmed on this connection.
    case known
    /// The last state seen is from before this connection, and the bulb's report is on its way. The controls are
    /// blank and the orb is a spinning ring.
    case reading
    /// The bulb connected but sent no usable state. The controls are blank and the orb is a still ring.
    case unanswered

    /// One light's.
    init(_ connection: Connection, isUnconfirmed: Bool) {
        self = !isUnconfirmed ? .known : connection == .noReport ? .unanswered : .reading
    }

    /// A target's, from its members'. Several lights draw their state while one is silent: that light's own row
    /// shows its ring, and the alert names it.
    init(_ id: LightTarget.ID, members: [Readout]) {
        if members.contains(.reading) {
            self = .reading
        } else if case .light = id, members.first == .unanswered {
            self = .unanswered
        } else {
            self = .known
        }
    }

    @MainActor
    init(_ light: Light) { self.init(light.connection, isUnconfirmed: light.isUnconfirmed) }

    @MainActor
    init(_ target: LightTarget) { self.init(target.id, members: target.lights.map(Readout.init)) }
}

/// What the window and the panel show for Bluetooth and the selected target, decided in one place.
struct Presentation {
    enum Tone { case live, pending, problem }

    enum Stage: Equatable {
        case controls(LightState)
        /// The first light.
        case choose
        /// One more light, with the others to go back to.
        case add
        case message(Message)
    }

    enum Message: Equatable {
        case bluetoothOff, unauthorized
        case bluetoothStarting, awaitingPermission
        case connecting
        case needsPairing
        /// `alert` says who.
        case unreachable
        /// Every light of the target needs pairing, and `pairingHint` says how.
        case unpaired

        /// The selected target is what is in the way, so another one may still work. False when Bluetooth is.
        var concernsTarget: Bool {
            switch self {
            case .connecting, .needsPairing, .unreachable, .unpaired: true
            case .bluetoothOff, .unauthorized, .bluetoothStarting, .awaitingPermission: false
            }
        }
    }

    /// What the decision needs to know of the selected target.
    struct Target {
        var id: LightTarget.ID
        var members: [Member]
        var displayed: LightState?
    }

    struct Member {
        var name: String?
        var connection: Connection
        var isUnconfirmed = false

        var readout: Readout { Readout(connection, isUnconfirmed: isUnconfirmed) }
    }

    let name: String
    let status: String
    let tone: Tone
    let stage: Stage
    /// The controls are laid out, drawn or blank, also while adding a light has taken the stage from them. The scenes
    /// sidebar follows this, so it does not go blank behind the chooser.
    let hasControls: Bool
    /// The state the controls show. `nil` while `readout` is not known, when they are laid out blank.
    let controlled: LightState?
    let readout: Readout
    /// Shown above the controls when a bulb dropped but its last state is still on screen.
    let alert: String?
    /// Several lights are selected and some still need pairing, which only happens one light at a time. Waits for
    /// `alert` to clear: there is room for one line above the controls.
    let pairingHint: String?
    /// The panel shows a status line only when something is off.
    let isQuiet: Bool

    @MainActor
    init(store: LightStore, adding: Bool = false) {
        let target = store.target.map { target in
            Target(
                id: target.id,
                members: target.lights.map {
                    Member(name: $0.name, connection: $0.connection, isUnconfirmed: $0.isUnconfirmed)
                },
                displayed: target.displayed)
        }
        self.init(bluetooth: store.bluetooth, target: target, adding: adding)
    }

    /// - Parameter adding: the user asked to add a light. Shown once Bluetooth is on, in place of the target's stage.
    init(bluetooth: BluetoothAvailability, target: Target?, adding: Bool = false) {
        let name = Self.name(target?.id, light: target?.members.first?.name)
        self.name = name
        let controlsOr: (Message) -> Stage = { message in (target?.displayed).map(Stage.controls) ?? .message(message) }
        var alert: String?
        var pairingHint: String?
        var isQuiet = false
        let tone: Tone
        let stage: Stage
        switch (bluetooth, target) {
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
            let members = target.members
            if case .light = target.id, let light = members.first {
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
                case .noReport:
                    (status, tone, stage) = ("No response", .problem, controlsOr(.unreachable))
                    alert = Self.noReportText(name)
                case .unreachable:
                    (status, tone, stage) = ("Can't reach \(name)", .problem, controlsOr(.unreachable))
                    alert = Self.unreachableText(name)
                }
                isQuiet = light.connection == .connected || light.connection == .idle
            } else {
                let names: ([Member]) -> String = {
                    ListFormatter.localizedString(byJoining: $0.map { $0.name ?? "a light" })
                }
                let connected = members.count { $0.connection == .connected }
                let unreachable = members.filter { $0.connection == .unreachable }
                let silent = members.filter { $0.connection == .noReport }
                let unpaired = members.filter { $0.connection == .needsPairing }
                isQuiet = members.allSatisfy { $0.connection == .connected || $0.connection == .idle }
                if connected == members.count {
                    status = "\(members.count) lights connected"
                } else if isQuiet {
                    status = "Ready over Bluetooth"
                } else {
                    status = "\(connected) of \(members.count) connected"
                }
                let troubled = !unreachable.isEmpty || !silent.isEmpty || !unpaired.isEmpty
                tone = troubled ? .problem : isQuiet ? .live : .pending
                // With no state to show, say what is in the way: a light may still answer, or none will.
                let settled = unreachable.count + silent.count + unpaired.count == members.count
                stage = controlsOr(!settled ? .connecting : unpaired.count == members.count ? .unpaired : .unreachable)
                if !unreachable.isEmpty {
                    alert = Self.unreachableText(names(unreachable))
                } else if !silent.isEmpty {
                    alert = Self.noReportText(names(silent))
                } else if !unpaired.isEmpty {
                    pairingHint =
                        unpaired.count == 1
                        ? "\(names(unpaired)) isn't paired. Choose it to pair it."
                        : "\(names(unpaired)) aren't paired. Choose one to pair it."
                }
            }
        }
        let readout = target.map { Readout($0.id, members: $0.members.map(\.readout)) } ?? .known
        let laidOut: LightState? = if case let .controls(state) = stage { state } else { nil }
        self.readout = readout
        hasControls = laidOut != nil
        controlled = readout == .known ? laidOut : nil
        // A live dot takes the light's color, which would draw the state the controls leave blank.
        self.tone = readout == .reading && tone == .live ? .pending : tone
        self.stage = adding && bluetooth == .on && target != nil ? .add : stage
        self.alert = alert
        self.pairingHint = pairingHint
        self.isQuiet = isQuiet
    }

    /// What a target is called. A light is nameless until its bulb has been seen once.
    static func name(_ id: LightTarget.ID?, light: String?) -> String {
        switch id {
        case .all: "All lights"
        case .light, nil: light ?? "Your light"
        }
    }

    /// What a light's row says beside its name: its brightness, or what keeps it from being controlled. Nothing
    /// while Bluetooth itself is not on, since the header says so. A state not yet confirmed reads as still
    /// connecting, the word the row shows for most of a reopen.
    static func rowStatus(_ connection: Connection, _ state: LightState?, _ readout: Readout) -> String {
        switch connection {
        case .waitingForBluetooth: ""
        case .connecting: "Connecting"
        case .needsPairing: "Not paired"
        case .unreachable: "Can't reach"
        case .noReport: "No response"
        case .connected, .idle:
            (readout == .known ? state : nil).map { $0.isOn ? Describe.percent($0.brightness) : "Off" } ?? "Connecting"
        }
    }

    /// What the all lights row says beside its name: how many are on, once no light's report is on its way.
    static func allRowStatus(on count: Int, _ readout: Readout) -> String {
        readout == .known ? "\(count) on" : "Connecting"
    }

    /// What a panel row says in place of its switch when no member can take a power change until it is paired.
    static func rowBlock(_ connections: [Connection]) -> String? {
        connections.allSatisfy { $0 == .needsPairing } ? "Not paired" : nil
    }

    static func unreachableText(_ name: String) -> String {
        "Can't reach \(name). Close the Hue app on your phone and try again."
    }

    private static func noReportText(_ name: String) -> String {
        "No state received from \(name)."
    }
}
