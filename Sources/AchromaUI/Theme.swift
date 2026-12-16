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
    static let ease = ease(duration: easeDuration)

    static func ease(duration: Double) -> Animation { .timingCurve(0.3, 0.7, 0.2, 1, duration: duration) }
}

/// The cascade that draws a light's state once its bulb reports: the orb first, then down the controls, about half a
/// second in all. Each part is inserted with the reported state, so the reveal never passes through the old one.
enum Reveal {
    case orb, glow, power, brightness, value, detail

    /// One turn of the ring while the report is on its way.
    static let spinPeriod = 0.9

    /// From blank to drawn. `nil` going blank, which is instant, and a plain fade under Reduce Motion.
    func animation(to readout: Readout, reduceMotion: Bool) -> Animation? {
        guard readout == .known else { return nil }
        guard !reduceMotion else { return .easeOut(duration: 0.15) }
        let (delay, duration): (Double, Double) =
            switch self {
            case .orb: (0, Theme.easeDuration)
            case .glow: (0.05, 0.6)
            case .power: (0.06, Theme.easeDuration)
            case .brightness: (0.1, 0.45)
            case .value: (0.1, Theme.easeDuration)
            case .detail: (0.16, Theme.easeDuration)
            }
        return Theme.ease(duration: duration).delay(delay)
    }

    /// Fades a part in from `scale` of its size, around `anchor`. Reduce Motion only fades it.
    static func grow(from scale: CGFloat, anchor: UnitPoint = .center, reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: scale, anchor: anchor))
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }

    init(_ rgb: RGB) {
        self.init(red: rgb.r, green: rgb.g, blue: rgb.b)
    }
}
