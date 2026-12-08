import BulbKit
import SwiftUI

extension LightScene {
    /// The swatch color, dimmed toward black for a dim scene.
    var swatch: RGB {
        let rgb: RGB =
            switch patch.look {
            case let .color(color): color.rgb
            case let .effect(running): running.effect.preview(at: Effect.stillTime)
            case nil: LightLook.offRGB
            }
        return rgb.scaled(by: 0.45 + 0.55 * (patch.brightness?.percent ?? 100) / 100)
    }

    /// Whether the light currently shows this scene.
    func isShown(by state: LightState) -> Bool {
        if let isOn = patch.isOn, isOn != state.isOn { return false }
        if let brightness = patch.brightness, brightness != state.brightness { return false }
        switch patch.look {
        case let .color(.white(mireds)): return state.effect == nil && state.color == .white(mireds)
        case let .color(.xy(x, y)):
            guard state.effect == nil, case let .xy(sx, sy) = state.color else { return false }
            return abs(sx - x) < 0.005 && abs(sy - y) < 0.005
        case let .effect(running): return state.effect == running
        case nil: return true
        }
    }
}
