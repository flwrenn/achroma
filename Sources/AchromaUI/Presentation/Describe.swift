import BulbKit
import SwiftUI

/// The words the interface uses for a light.
enum Describe {
    static func light(_ state: LightState) -> String {
        guard state.isOn else { return "Off" }
        if let running = state.effect { return "\(running.effect.name) effect" }
        return color(state.color)
    }

    /// The line under the orb: one light's look, or how many of several are on.
    @MainActor
    static func target(_ target: LightTarget, _ state: LightState) -> String {
        guard case .all = target.id else { return light(state) }
        return "\(target.onCount) of \(target.lights.count) on"
    }

    /// What VoiceOver reads for a value the controls leave blank, so the last state seen is not taken for the bulb's.
    static func value(_ value: String, _ readout: Readout) -> String {
        switch readout {
        case .known: value
        case .reading: "Checking the light"
        case .unanswered: "Unknown"
        }
    }

    /// What a power control does. Until the bulb reports, the state it would flip is not known.
    static func powerAction(_ name: String, isOn: Bool, _ readout: Readout) -> String {
        readout == .known ? "Turn \(name) \(isOn ? "off" : "on")" : "Switch \(name) on or off"
    }

    static func color(_ color: LightColor) -> String {
        switch color {
        case let .white(mireds):
            let k = mireds.kelvin
            return "\(k)K " + (k < 3800 ? "warm white" : k < 5000 ? "neutral white" : "cool white")
        case .xy:
            return name(color.hueSaturation)
        }
    }

    static func name(_ point: HueSaturation) -> String {
        let names: [(Double, String)] = [
            (12, "red"), (35, "orange"), (50, "amber"), (66, "yellow"), (90, "lime"), (150, "green"), (175, "mint"),
            (195, "cyan"), (215, "sky blue"), (250, "blue"), (275, "indigo"), (295, "violet"), (320, "magenta"),
            (345, "pink"), (361, "red"),
        ]
        if point.saturation < 0.15 { return "White" }
        var name = names.first { point.hue < $0.0 }?.1 ?? "red"
        if point.saturation < 0.4 {
            name = "pale " + name
        } else if point.saturation > 0.95, name == "red" {
            name = "deep red"
        }
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    static func percent(_ brightness: Brightness) -> String { "\(Int(brightness.percent.rounded()))%" }

    /// "4000K, 100%", "Candle, 50%".
    static func scene(_ patch: ScenePatch) -> String {
        let look: String? =
            switch patch.look {
            // Mireds quantize 2200K to 2198K; a scene label reads better at the round number it was made from.
            case let .color(.white(mireds)): "\(Int((Double(mireds.kelvin) / 100).rounded()) * 100)K"
            case let .color(color): name(color.hueSaturation)
            case let .effect(running): running.effect.name
            case nil: nil
            }
        return [look, patch.brightness.map(percent)].compactMap { $0 }.joined(separator: ", ")
    }
}
