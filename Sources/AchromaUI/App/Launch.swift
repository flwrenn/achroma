import BulbKit
import Foundation

/// How this process was started.
package enum LaunchMode: Equatable {
    case app
    /// The real interface on simulated bulbs: `--simulate [n]`, n remembered lights, 3 when not given.
    case simulate(lights: Int)
    /// Offscreen pictures of the interface: `--snapshot <dir>`. `nil` when the directory is missing.
    case snapshot(directory: String?)

    init(arguments: [String]) {
        func value(after flag: Int) -> String? {
            arguments.indices.contains(flag + 1) && !arguments[flag + 1].hasPrefix("--") ? arguments[flag + 1] : nil
        }
        if let flag = arguments.firstIndex(of: "--snapshot") {
            self = .snapshot(directory: value(after: flag))
        } else if let flag = arguments.firstIndex(of: "--simulate") {
            self = .simulate(lights: max(0, value(after: flag).flatMap(Int.init) ?? 3))
        } else {
            self = .app
        }
    }
}

@MainActor
package enum Launch {
    package static let mode = LaunchMode(arguments: CommandLine.arguments)

    /// Where the app keeps its settings. A simulated run gets a suite of its own, emptied at each start, so it
    /// never reads or writes the real app's.
    static let defaults: UserDefaults = {
        let suite: String
        switch mode {
        case .app: return .standard
        case .simulate: suite = "app.achroma.Achroma.simulate"
        case .snapshot: suite = "app.achroma.Achroma.snapshot"
        }
        guard let defaults = UserDefaults(suiteName: suite) else { fatalError("no defaults suite \(suite)") }
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }()

    static func makeStore() -> LightStore {
        switch mode {
        case .app: LightStore(link: CoreBluetoothLink(), defaults: defaults)
        case let .simulate(lights): Simulation.store(lights: lights, defaults: defaults)
        // Snapshots build a store per picture and never start the app. Should one ever ask, it gets no Bluetooth.
        case .snapshot: Simulation.store(lights: 0, defaults: nil)
        }
    }
}

/// The bulbs a simulated run has: the remembered lights, and two more in range to add.
@MainActor
enum Simulation {
    private static let names = ["Desk lamp", "Bedside", "Shelf"]

    /// Visibly different looks, the second one off.
    private static let states = [
        LightState(isOn: true, brightness: Brightness(percent: 49), color: .white(Mireds(kelvin: 3472))),
        LightState(isOn: false, brightness: Brightness(percent: 25), color: .white(Mireds(kelvin: 2200))),
        LightState(
            isOn: true, brightness: Brightness(percent: 60), color: .color(HueSaturation(hue: 262, saturation: 0.78))),
        LightState(
            isOn: true, brightness: Brightness(percent: 80), color: .color(HueSaturation(hue: 168, saturation: 0.7))),
        LightState(
            isOn: true, brightness: Brightness(percent: 35), color: .color(HueSaturation(hue: 338, saturation: 0.65))),
        LightState(isOn: true, brightness: Brightness(percent: 100), color: .white(Mireds(kelvin: 6500))),
    ]

    static func lights(_ count: Int) -> [SimulatedLink.Bulb] {
        (0..<count).map { index in
            SimulatedLink.Bulb(
                name: index < names.count ? names[index] : "Light \(index + 1)", state: states[index % states.count])
        }
    }

    static var nearby: [SimulatedLink.Bulb] {
        let state = LightState(isOn: true, brightness: Brightness(percent: 80), color: .white(Mireds(kelvin: 2700)))
        return [
            SimulatedLink.Bulb(name: "Floor lamp", state: state, rssi: -52),
            SimulatedLink.Bulb(name: "Hue white lamp", state: state, rssi: -71),
        ]
    }

    /// A store that remembers `count` simulated lights, with the first one selected.
    static func store(
        lights count: Int, defaults: UserDefaults?, connectDelay: Duration = .milliseconds(400),
        idleDisconnectDelay: Duration = LightStore.defaultIdleDisconnectDelay
    ) -> LightStore {
        let lights = lights(count)
        let store = LightStore(
            link: SimulatedLink(bulbs: lights + nearby, connectDelay: connectDelay), defaults: defaults,
            idleDisconnectDelay: idleDisconnectDelay)
        for bulb in lights { store.add(bulb.id) }
        if let first = lights.first { store.select(.light(first.id)) }
        return store
    }
}
