import BulbKit
import SwiftUI

/// How a light, or several as one, looks on screen: what colors it and how strongly it glows. A running effect is named
/// here, not sampled, so a look stays the same value while the effect plays and nothing that draws it runs again.
/// `LivePaint` moves the color.
struct LightLook: Equatable {
    enum Paint: Equatable {
        case color(RGB)
        case effect(RunningEffect)

        /// - Parameter date: `nil` for the still frame an effect shows under Reduce Motion.
        func rgb(at date: Date?) -> RGB {
            switch self {
            case let .color(rgb): rgb
            case let .effect(running):
                running.effect.preview(
                    at: date.map { EffectClock.time($0, speed: running.speed) } ?? Effect.stillTime)
            }
        }
    }

    /// The mockup's dim brown for an off light.
    static let offRGB = RGB(r: 70 / 255, g: 62 / 255, b: 54 / 255)

    let isOn: Bool
    /// 0 when off, 0.2...1 following brightness.
    let glow: Double
    /// One for each light that is on, or the off brown. Never empty.
    let paints: [Paint]

    static let off = LightLook(isOn: false, glow: 0, paints: [.color(offRGB)])

    private init(isOn: Bool, glow: Double, paints: [Paint]) {
        self.isOn = isOn
        self.glow = glow
        self.paints = paints
    }

    private static func glow(_ brightness: Brightness) -> Double { 0.2 + 0.8 * brightness.percent / 100 }

    init(state: LightState?) {
        guard let state, state.isOn else {
            self = .off
            return
        }
        self.init(
            isOn: true, glow: Self.glow(state.brightness),
            paints: [state.effect.map(Paint.effect) ?? .color(state.color.rgb)])
    }

    /// Several lights as one: colored by those that are on, glowing at their aggregate brightness.
    init(members: [LightLook], brightness: Brightness) {
        let on = members.filter(\.isOn)
        guard !on.isEmpty else {
            self = .off
            return
        }
        self.init(isOn: true, glow: Self.glow(brightness), paints: on.flatMap(\.paints))
    }

    @MainActor
    init(target: LightTarget?) {
        guard let target, case .all = target.id, let displayed = target.displayed else {
            self.init(state: target?.displayed)
            return
        }
        self.init(members: target.lights.map { LightLook(state: $0.displayed) }, brightness: displayed.brightness)
    }

    /// The one effect that colors all of it, which a single loop can play. `nil` for still colors and for a mix.
    var loop: RunningEffect? {
        guard case let .effect(running) = paints[0], paints.allSatisfy({ $0 == paints[0] }) else { return nil }
        return running
    }

    /// Some of the color comes from an effect.
    var moves: Bool { paints.contains { if case .effect = $0 { true } else { false } } }

    /// The mean of the paints.
    func rgb(at date: Date?) -> RGB {
        let colors = paints.map { $0.rgb(at: date) }
        let mean: (KeyPath<RGB, Double>) -> Double = { channel in
            colors.reduce(0) { $0 + $1[keyPath: channel] } / Double(colors.count)
        }
        return RGB(r: mean(\.r), g: mean(\.g), b: mean(\.b))
    }

    /// Each paint's color, for the brightness pill and the power switch.
    func fill(at date: Date?) -> [RGB] { Self.byHue(paints.map { $0.rgb(at: date) }) }

    /// Colors in the mockup's order around the wheel: blue, magenta, red, yellow, green, cyan.
    static func byHue(_ colors: [RGB]) -> [RGB] {
        func hue(_ c: RGB) -> Double { atan2(3.0.squareRoot() * (c.g - c.b), 2 * c.r - c.g - c.b) }
        return colors.sorted { hue($0) < hue($1) }
    }
}
