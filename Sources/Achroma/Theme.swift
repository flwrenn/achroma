import BulbKit
import SwiftUI

/// Design tokens from the approved mockup. The only accent is the live light color.
enum Theme {
    static let base = Color(hex: 0x17130F)
    static let text = Color(hex: 0xF3EDE4)
    static let secondary = text.opacity(0.66)
    static let hairline = text.opacity(0.10)
    static let rowDivider = text.opacity(0.07)
    static let track = text.opacity(0.08)
    static let hover = text.opacity(0.05)
    static let segment = text.opacity(0.07)
    static let segmentSelected = text.opacity(0.13)
    static let problem = Color(hex: 0xE8826E)
    static let alert = Color(hex: 0xF2AB9B)
    static let offOrbLight = Color(hex: 0x3D352D)
    static let offOrbDark = Color(hex: 0x231E19)

    static let sidebarWidth: CGFloat = 260
    static let lightsSidebarWidth: CGFloat = 190
    static let mainMinWidth: CGFloat = 400
    static let easeDuration = 0.38
    static let ease = Animation.timingCurve(0.3, 0.7, 0.2, 1, duration: easeDuration)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    init(_ rgb: RGB) {
        self.init(red: rgb.r, green: rgb.g, blue: rgb.b)
    }
}

/// How a light, or several as one, looks on screen at one moment: the live color and how strongly it glows.
struct LightLook {
    /// The mockup's dim brown for an off light.
    static let offRGB = RGB(r: 70 / 255, g: 62 / 255, b: 54 / 255)

    let isOn: Bool
    let rgb: RGB
    /// 0 when off, 0.2...1 following brightness.
    let glow: Double
    /// What fills the brightness pill and the power switch: `rgb`, or for several lights each color that is on.
    let fill: [RGB]

    var color: Color { Color(rgb) }

    var fillStyle: AnyShapeStyle {
        guard fill.count > 1 else { return AnyShapeStyle(color) }
        return AnyShapeStyle(LinearGradient(colors: fill.map { Color($0) }, startPoint: .leading, endPoint: .trailing))
    }

    private static let off = LightLook(isOn: false, rgb: offRGB, glow: 0)

    private init(isOn: Bool, rgb: RGB, glow: Double, fill: [RGB]? = nil) {
        self.isOn = isOn
        self.rgb = rgb
        self.glow = glow
        self.fill = fill ?? [rgb]
    }

    private static func glow(_ brightness: Brightness) -> Double { 0.2 + 0.8 * brightness.percent / 100 }

    init(state: LightState?, date: Date) {
        guard let state, state.isOn else {
            self = .off
            return
        }
        let rgb = state.effect.map { $0.effect.preview(at: EffectClock.time(date, speed: $0.speed)) } ?? state.color.rgb
        self.init(isOn: true, rgb: rgb, glow: Self.glow(state.brightness))
    }

    /// Several lights as one: the mean color of those that are on, glowing at their aggregate brightness.
    init(members: [LightLook], brightness: Brightness) {
        let on = members.filter(\.isOn).map(\.rgb)
        guard !on.isEmpty else {
            self = .off
            return
        }
        let mean: (KeyPath<RGB, Double>) -> Double = { channel in on.reduce(0) { $0 + $1[keyPath: channel] } / Double(on.count) }
        self.init(isOn: true, rgb: RGB(r: mean(\.r), g: mean(\.g), b: mean(\.b)), glow: Self.glow(brightness), fill: Self.byHue(on))
    }

    @MainActor
    init(target: LightTarget?, date: Date) {
        guard let target, case .all = target.id, let displayed = target.displayed else {
            self.init(state: target?.displayed, date: date)
            return
        }
        self.init(members: target.lights.map { LightLook(state: $0.displayed, date: date) }, brightness: displayed.brightness)
    }

    /// Colors in the mockup's order around the wheel: blue, magenta, red, yellow, green, cyan.
    static func byHue(_ colors: [RGB]) -> [RGB] {
        func hue(_ c: RGB) -> Double { atan2(3.0.squareRoot() * (c.g - c.b), 2 * c.r - c.g - c.b) }
        return colors.sorted { hue($0) < hue($1) }
    }
}

/// Effect previews run on one clock whose rate follows the effect speed, as in the mockup.
enum EffectClock {
    static func time(_ date: Date, speed: UInt8) -> Double {
        date.timeIntervalSinceReferenceDate * (0.3 + 1.7 * Double(speed) / 255)
    }
}

extension Effect {
    /// Display order, warm to cool, as in the mockup.
    static let ordered: [Effect] = [.candle, .fireplace, .prism, .sunrise, .sunset, .sparkle, .opal, .glisten, .underwater, .cosmos, .sunbeam, .enchant]

    var name: String { String(describing: self).capitalized }

    /// An on-screen stand-in for what the bulb does, not a model of it.
    func preview(at t: Double) -> RGB {
        switch self {
        case .candle:
            let n = sin(t * 7) + 0.5 * sin(t * 13.3) + 0.3 * sin(t * 23.1)
            return hsl(28 + n * 3, 1, 0.5 + 0.05 * n)
        case .fireplace: return hsl(16 + 8 * sin(t * 1.7) + 4 * sin(t * 5.3), 1, 0.5 + 0.04 * sin(t * 9.1))
        case .prism: return hsl(t * 40, 0.9, 0.58)
        case .sunrise:
            let p = (t * 0.08).truncatingRemainder(dividingBy: 1)
            return hsl(4 + 42 * p, 1, 0.32 + 0.36 * p)
        case .sunset:
            let p = 1 - (t * 0.08).truncatingRemainder(dividingBy: 1)
            return hsl(4 + 42 * p, 1, 0.32 + 0.36 * p)
        case .sparkle: return hsl(45, 0.25, 0.7 + 0.25 * pow(max(0, sin(t * 9)), 8))
        case .opal: return hsl(200 + 70 * sin(t * 0.5), 0.5, 0.74)
        case .glisten: return hsl(40, 0.4, 0.68 + 0.12 * sin(t * 3))
        case .underwater: return hsl(192 + 16 * sin(t * 0.9), 0.85, 0.48 + 0.05 * sin(t * 2.3))
        case .cosmos: return hsl(252 + 34 * sin(t * 0.6), 0.75, 0.56)
        case .sunbeam: return hsl(42, 0.95, 0.6 + 0.07 * sin(t * 1.5))
        case .enchant: return hsl(302 + 30 * sin(t * 0.7), 0.7, 0.64)
        }
    }
}

private func hsl(_ h: Double, _ s: Double, _ l: Double) -> RGB {
    let h = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    let s = min(max(s, 0), 1), l = min(max(l, 0), 1)
    let a = s * min(l, 1 - l)
    func f(_ n: Double) -> Double {
        let k = (n + h / 30).truncatingRemainder(dividingBy: 12)
        return l - a * max(-1, min(k - 3, 9 - k, 1))
    }
    return RGB(r: f(0), g: f(8), b: f(4))
}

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
        let names: [(Double, String)] = [(12, "red"), (35, "orange"), (50, "amber"), (66, "yellow"), (90, "lime"), (150, "green"), (175, "mint"), (195, "cyan"), (215, "sky blue"), (250, "blue"), (275, "indigo"), (295, "violet"), (320, "magenta"), (345, "pink"), (361, "red")]
        if point.saturation < 0.15 { return "White" }
        var name = names.first { point.hue < $0.0 }?.1 ?? "red"
        if point.saturation < 0.4 { name = "pale " + name } else if point.saturation > 0.95, name == "red" { name = "deep red" }
        return name.prefix(1).uppercased() + name.dropFirst()
    }

    static func percent(_ brightness: Brightness) -> String { "\(Int(brightness.percent.rounded()))%" }

    /// "4000K, 100%", "Candle, 50%".
    static func scene(_ patch: ScenePatch) -> String {
        let look: String? = switch patch.look {
        // Mireds quantize 2200K to 2198K; a scene label reads better at the round number it was made from.
        case let .color(.white(mireds)): "\(Int((Double(mireds.kelvin) / 100).rounded()) * 100)K"
        case let .color(color): name(color.hueSaturation)
        case let .effect(running): running.effect.name
        case nil: nil
        }
        return [look, patch.brightness.map(percent)].compactMap { $0 }.joined(separator: ", ")
    }
}

extension LightScene {
    /// The swatch color, dimmed toward black for a dim scene.
    var swatch: RGB {
        let rgb: RGB = switch patch.look {
        case let .color(color): color.rgb
        case let .effect(running): running.effect.preview(at: 8)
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
