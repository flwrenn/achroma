import BulbKit
import Foundation

let usage = """
    usage: achroma-cli [--id <uuid>] <command>

      scan                    list bulbs advertising the Hue service for 5 s
      status                  print the bulb's state
      on | off                switch the bulb
      brightness <1-100>      brightness in percent, decimals allowed
      white <2000-6500>       white color temperature in kelvin
      color <x> <y>           CIE 1931 xy color, each 0 to 1
      effect <name> [speed]   start an effect, speed 0-255 (default 128)
      effect stop             stop the running effect

    Without --id, the first bulb advertising service FE0F is used.
    Effects: \(Effect.allCases.map(\.name).joined(separator: ", "))
    """

enum Command {
    case scan, status
    case power(Bool)
    case brightness(Brightness)
    case white(Mireds)
    case color(x: Double, y: Double)
    case startEffect(Effect, speed: UInt8)
    case stopEffect
}

struct Invocation {
    var bulb: BulbID?
    var command: Command
}

struct CLIError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

extension Effect {
    var name: String { String(describing: self) }
}

func parse(_ arguments: [String]) throws -> Invocation {
    var args = arguments
    var bulb: BulbID?
    if let flag = args.firstIndex(of: "--id") {
        guard flag + 1 < args.count, let uuid = UUID(uuidString: args[flag + 1]) else {
            throw CLIError("--id needs a bulb UUID")
        }
        bulb = BulbID(uuid)
        args.removeSubrange(flag...(flag + 1))
    }
    func number(_ text: String, in range: ClosedRange<Double>, _ what: String) throws -> Double {
        guard let value = Double(text), range.contains(value) else {
            throw CLIError("\(what) must be between \(range.lowerBound) and \(range.upperBound)")
        }
        return value
    }
    let command: Command
    switch args.first {
    case "scan" where args.count == 1: command = .scan
    case "status" where args.count == 1: command = .status
    case "on" where args.count == 1: command = .power(true)
    case "off" where args.count == 1: command = .power(false)
    case "brightness" where args.count == 2:
        command = .brightness(Brightness(percent: try number(args[1], in: 1...100, "brightness")))
    case "white" where args.count == 2:
        command = .white(Mireds(kelvin: Int(try number(args[1], in: 2000...6500, "kelvin"))))
    case "color" where args.count == 3:
        command = .color(x: try number(args[1], in: 0...1, "x"), y: try number(args[2], in: 0...1, "y"))
    case "effect" where args.count == 2 && args[1] == "stop":
        command = .stopEffect
    case "effect" where (2...3).contains(args.count):
        guard let effect = Effect.allCases.first(where: { $0.name == args[1] }) else {
            throw CLIError("unknown effect \(args[1])")
        }
        let speed = args.count == 3 ? UInt8(try number(args[2], in: 0...255, "speed")) : Effect.defaultSpeed
        command = .startEffect(effect, speed: speed)
    default:
        throw CLIError(usage)
    }
    return Invocation(bulb: bulb, command: command)
}

func describe(_ state: LightState) -> String {
    var parts = [
        state.isOn ? "on" : "off",
        String(format: "brightness %.1f%% (raw %d)", state.brightness.percent, state.brightness.raw),
    ]
    switch state.color {
    case let .white(mireds): parts.append("white \(mireds.kelvin)K (\(mireds.value) mireds)")
    case let .xy(x, y): parts.append(String(format: "color xy (%.4f, %.4f)", x, y))
    }
    if let running = state.effect { parts.append("effect \(running.effect.name) at speed \(running.speed)") }
    return parts.joined(separator: ", ")
}

@MainActor
func poll<T>(for timeout: Duration, _ probe: () throws -> T?) async throws -> T? {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if let value = try probe() { return value }
        try await Task.sleep(for: .milliseconds(50))
    }
    return try probe()
}

/// Throws for Bluetooth and connection states the CLI cannot recover from.
@MainActor
func check(_ store: LightStore) throws {
    switch store.bluetooth {
    case .off: throw CLIError("Bluetooth is off")
    case .unauthorized:
        throw CLIError(
            "this process is not allowed to use Bluetooth (System Settings > Privacy & Security > Bluetooth)")
    case .on, .pending: break
    }
    for light in store.lights {
        switch light.connection {
        case .needsPairing:
            throw CLIError(
                "bulb \(light.id) is not paired with this Mac. Make it discoverable in the Hue app, then accept the macOS pairing prompt (see README)."
            )
        case .unreachable: throw CLIError("bulb \(light.id) is unreachable")
        case .noReport: throw CLIError("bulb \(light.id) did not report its state")
        case .waitingForBluetooth, .connecting, .connected, .idle: break
        }
    }
}

@MainActor
func run(_ invocation: Invocation) async throws {
    let store = LightStore(link: CoreBluetoothLink(), defaults: nil, idleDisconnectDelay: .zero)

    if case .scan = invocation.command {
        _ = try await poll(for: .seconds(5)) { () -> Bool? in
            try check(store)
            return nil
        }
        for bulb in store.discovered { print("\(bulb.id)  \(bulb.name)  rssi \(bulb.rssi)") }
        if store.discovered.isEmpty { throw CLIError("no bulb advertising FE0F found") }
        return
    }

    let bulb: BulbID
    if let chosen = invocation.bulb {
        bulb = chosen
    } else {
        guard
            let first = try await poll(
                for: .seconds(10),
                {
                    try check(store)
                    return store.discovered.first
                })
        else {
            throw CLIError("no bulb advertising FE0F found within 10 s")
        }
        print("using \(first.name) \(first.id)")
        bulb = first.id
    }
    let light = store.add(bulb)
    let ready = try await poll(for: .seconds(25)) { () -> LightState? in
        try check(store)
        guard light.connection == .connected else { return nil }
        return light.reported
    }
    guard let before = ready else { throw CLIError("timed out connecting to \(bulb) (\(light.connection))") }

    switch invocation.command {
    case .scan, .status: print(describe(before))
    case let .power(on): light.setPower(on)
    case let .brightness(value): light.setBrightness(value)
    case let .white(mireds): light.setColor(.white(mireds))
    case let .color(x, y): light.setColor(.xy(x: x, y: y))
    case let .startEffect(effect, speed): light.startEffect(effect, speed: speed)
    case .stopEffect: light.stopEffect()
    }
    if case .status = invocation.command {
    } else {
        print("before: \(describe(before))")
        guard try await poll(for: .seconds(5), { light.isSettled ? true : nil }) != nil else {
            throw CLIError("the bulb did not settle within 5 s")
        }
        try check(store)
        if let error = light.lastWriteError { throw CLIError("write failed: \(error)") }
        print("after:  \(describe(light.reported ?? before))")
    }

    store.setInUse(false)
    _ = try await poll(for: .seconds(3)) { light.connection == .idle ? true : nil }
}

@main
struct AchromaCLI {
    static func main() async {
        do {
            try await run(try parse(Array(CommandLine.arguments.dropFirst())))
        } catch let error as CLIError {
            FileHandle.standardError.write(Data((error.message + "\n").utf8))
            exit(1)
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(1)
        }
    }
}
