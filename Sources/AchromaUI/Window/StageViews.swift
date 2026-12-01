import AppKit
import BulbKit
import SwiftUI

/// What fills the controls area when there is no light to control yet.
struct StageMessageView: View {
    let message: Presentation.Message
    let presentation: Presentation
    let compact: Bool
    @Environment(LightStore.self) private var store

    var body: some View {
        let name = presentation.name
        VStack(alignment: compact ? .leading : .center, spacing: compact ? 8 : 12) {
            switch message {
            case .bluetoothOff:
                title("Bluetooth is off")
                line("Turn Bluetooth on in Control Center to reach \(name.lowercasedIfGeneric).")
            case .unauthorized:
                title("Bluetooth isn't allowed")
                line(
                    "Achroma reaches your light over Bluetooth. Allow it in System Settings > Privacy & Security > Bluetooth."
                )
                SoftButton(title: "Open Bluetooth Settings") {
                    if let url = URL(
                        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth")
                    {
                        NSWorkspace.shared.open(url)
                    }
                }
            case .bluetoothStarting:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    line("Waiting for Bluetooth to start…")
                }
            case .awaitingPermission:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    title("Waiting for Bluetooth access")
                }
                line("If macOS asks whether Achroma may use Bluetooth, choose Allow.")
            case .connecting:
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    line("Connecting to \(name.lowercasedIfGeneric)…")
                }
            case .needsPairing:
                title("Pair \(name)")
                PairingSteps(compact: compact)
                SoftButton(title: "Try again") { store.target?.retry() }
                if case let .light(bulb) = store.selection {
                    TextLink(title: "Forget this light") { store.forget(bulb) }
                        .padding(.leading, compact ? -4 : 0)
                }
            case .unreachable:
                line(presentation.alert ?? Presentation.unreachableText(name))
                SoftButton(title: "Try again") { store.target?.retryUnreachable() }
            case .unpaired:
                line(presentation.pairingHint ?? "")
            }
        }
        .multilineTextAlignment(compact ? .leading : .center)
        .frame(maxWidth: compact ? .infinity : 320, alignment: compact ? .leading : .center)
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.system(size: compact ? 14 : 17, weight: .semibold)).foregroundStyle(Theme.text)
    }

    private func line(_ text: String) -> some View {
        Text(text).font(.system(size: 13)).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// The README's Make Discoverable steps.
struct PairingSteps: View {
    let compact: Bool

    private let steps = [
        "In the Hue app on your phone, open Settings > Voice Assistants > Amazon Alexa (or Google Home) and tap Make Discoverable.",
        "Close the Hue app so the phone lets go of the light.",
        "Choose Try again here and accept the pairing prompt.",
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1)").font(.system(size: 12, weight: .semibold)).monospacedDigit().foregroundStyle(
                        Theme.text)
                    Text(step).font(.system(size: 13)).foregroundStyle(Theme.secondary).fixedSize(
                        horizontal: false, vertical: true)
                }
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: compact ? .infinity : 320, alignment: .leading)
    }
}

/// Lists the bulbs in range that are not remembered yet: the first light to choose, or one more to add.
struct BulbChooser: View {
    let compact: Bool
    /// There are lights to go back to, so the chooser can be cancelled.
    var adding = false
    @Environment(LightStore.self) private var store
    @Environment(Presence.self) private var presence

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(adding ? "Add a light" : "Choose a light")
                .font(.system(size: compact ? 14 : 17, weight: .semibold))
                .foregroundStyle(Theme.text)
            if store.nearby.isEmpty {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Looking for Hue lights nearby…").font(.system(size: 13)).foregroundStyle(Theme.secondary)
                }
                .padding(.vertical, 6)
            } else {
                VStack(spacing: 0) {
                    ForEach(store.nearby.sorted { $0.rssi > $1.rssi }) { bulb in
                        Button {
                            store.add(bulb.id)
                            presence.addingLight = false
                        } label: {
                            HStack {
                                Text(bulb.name).font(.system(size: 14)).foregroundStyle(Theme.text)
                                Spacer()
                                Image(systemName: "wifi", variableValue: signal(bulb.rssi))
                                    .font(.system(size: 12))
                                    .foregroundStyle(Theme.secondary)
                                    .accessibilityLabel("Signal")
                            }
                            .padding(.vertical, compact ? 7 : 10)
                            .padding(.horizontal, 6)
                        }
                        .buttonStyle(HoverRow())
                    }
                }
            }
            Text("Not listed? Make it discoverable in the Hue app and close the app.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if adding {
                TextLink(title: "Cancel") { presence.addingLight = false }
                    .padding(.leading, -4)
            }
        }
        .frame(maxWidth: compact ? .infinity : 320, alignment: .leading)
    }

    /// 0...1 for the symbol's bars, -90 dBm empty to -50 dBm full. A retrieved bulb reports 0, shown full.
    private func signal(_ rssi: Int) -> Double {
        guard rssi < 0 else { return 1 }
        return min(max(Double(rssi + 90) / 40, 0.1), 1)
    }
}

private extension String {
    /// "Your light" reads as "your light" mid-sentence; a real name stays as it is.
    var lowercasedIfGeneric: String { self == "Your light" ? "your light" : self }
}
