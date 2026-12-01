import BulbKit
import SwiftUI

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
        let mean: (KeyPath<RGB, Double>) -> Double = { channel in
            on.reduce(0) { $0 + $1[keyPath: channel] } / Double(on.count)
        }
        self.init(
            isOn: true, rgb: RGB(r: mean(\.r), g: mean(\.g), b: mean(\.b)), glow: Self.glow(brightness),
            fill: Self.byHue(on))
    }

    @MainActor
    init(target: LightTarget?, date: Date) {
        guard let target, case .all = target.id, let displayed = target.displayed else {
            self.init(state: target?.displayed, date: date)
            return
        }
        self.init(
            members: target.lights.map { LightLook(state: $0.displayed, date: date) }, brightness: displayed.brightness)
    }

    /// Colors in the mockup's order around the wheel: blue, magenta, red, yellow, green, cyan.
    static func byHue(_ colors: [RGB]) -> [RGB] {
        func hue(_ c: RGB) -> Double { atan2(3.0.squareRoot() * (c.g - c.b), 2 * c.r - c.g - c.b) }
        return colors.sorted { hue($0) < hue($1) }
    }
}
