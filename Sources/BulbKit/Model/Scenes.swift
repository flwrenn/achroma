import Foundation

public enum SceneLook: Hashable, Sendable, Codable {
    case color(LightColor)
    case effect(RunningEffect)
}

public struct ScenePatch: Hashable, Sendable, Codable {
    public var isOn: Bool?
    public var brightness: Brightness?
    public var look: SceneLook?

    public init(isOn: Bool? = true, brightness: Brightness? = nil, look: SceneLook? = nil) {
        self.isOn = isOn
        self.brightness = brightness
        self.look = look
    }

    public var lightPatch: LightPatch {
        var patch = LightPatch(isOn: isOn, brightness: brightness)
        switch look {
        case let .color(color):
            patch.color = color
            patch.effect = .stop
        case let .effect(running):
            patch.effect = .start(running.effect, speed: running.speed)
        case nil:
            break
        }
        return patch
    }
}

/// Named `LightScene`, not `Scene`, so the app target can import BulbKit next to SwiftUI.
public struct LightScene: Hashable, Sendable, Codable, Identifiable {
    public var id: UUID
    public var name: String
    public var patch: ScenePatch

    public init(id: UUID = UUID(), name: String, patch: ScenePatch) {
        self.id = id
        self.name = name
        self.patch = patch
    }
}

/// Scenes stored as JSON in `UserDefaults`. The first load seeds the defaults.
public struct SceneStorage {
    private let defaults: UserDefaults
    private static let key = "scenes"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func load() -> [LightScene] {
        guard let data = defaults.data(forKey: Self.key) else {
            let seeds = Self.seeds
            save(seeds)
            return seeds
        }
        return (try? JSONDecoder().decode([LightScene].self, from: data)) ?? []
    }

    public func save(_ scenes: [LightScene]) {
        guard let data = try? JSONEncoder().encode(scenes) else { return }
        defaults.set(data, forKey: Self.key)
    }

    public static var seeds: [LightScene] {
        [
            LightScene(
                name: "Reading",
                patch: ScenePatch(brightness: Brightness(percent: 100), look: .color(.white(Mireds(kelvin: 4000))))),
            LightScene(
                name: "Wind down",
                patch: ScenePatch(brightness: Brightness(percent: 40), look: .color(.white(Mireds(kelvin: 2200))))),
            LightScene(
                name: "Focus",
                patch: ScenePatch(brightness: Brightness(percent: 100), look: .color(.white(Mireds(kelvin: 6500))))),
            LightScene(
                name: "Night light",
                patch: ScenePatch(brightness: Brightness(percent: 5), look: .color(.white(Mireds(kelvin: 2000))))),
            LightScene(
                name: "Candlelight",
                patch: ScenePatch(brightness: Brightness(percent: 50), look: .effect(RunningEffect(effect: .candle)))),
        ]
    }
}
