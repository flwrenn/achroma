import BulbKit
import SwiftUI

// MARK: Live color

/// Gives its content the look of a light or a target, ticking only while an effect runs and motion is allowed.
struct LightTimeline<Content: View>: View {
    private let effectRuns: Bool
    private let look: @MainActor (Date) -> LightLook
    private let content: (LightLook) -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(state: LightState?, @ViewBuilder content: @escaping (LightLook) -> Content) {
        effectRuns = state?.showsEffect == true
        look = { LightLook(state: state, date: $0) }
        self.content = content
    }

    init(target: LightTarget?, @ViewBuilder content: @escaping (LightLook) -> Content) {
        effectRuns = target?.lights.contains { $0.displayed?.showsEffect == true } == true
        look = { LightLook(target: target, date: $0) }
        self.content = content
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !effectRuns || reduceMotion)) { context in
            content(look(context.date))
        }
    }
}

private extension LightState {
    var showsEffect: Bool { isOn && effect != nil }
}

/// Where the orb sits, so the glow behind everything can center on it.
struct OrbCenterKey: PreferenceKey {
    static let defaultValue: Anchor<CGPoint>? = nil
    static func reduce(value: inout Anchor<CGPoint>?, nextValue: () -> Anchor<CGPoint>?) {
        value = value ?? nextValue()
    }
}

extension View {
    /// Only one orb on screen is the glow's center, so the others pass `false`.
    func reportsOrbCenter(_ isCenter: Bool = true) -> some View {
        anchorPreference(key: OrbCenterKey.self, value: .center) { isCenter ? $0 : nil }
    }

    /// Lays the soft radial glow of the light behind the view, centered on the orb.
    func glow(_ look: LightLook, spread: GlowSpread) -> some View {
        backgroundPreferenceValue(OrbCenterKey.self) { anchor in
            GeometryReader { proxy in
                if let anchor {
                    GlowLayer(look: look, spread: spread).position(proxy[anchor])
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

enum GlowSpread { case window, panel }

private struct GlowLayer: View {
    let look: LightLook
    let spread: GlowSpread

    var body: some View {
        let c = look.color
        ZStack {
            switch spread {
            case .window:
                EllipticalGradient(stops: [
                    .init(color: c.opacity(0.1), location: 0), .init(color: .clear, location: 0.8),
                ])
                .frame(width: 1560, height: 1160)
                EllipticalGradient(stops: [
                    .init(color: c.opacity(0.42), location: 0), .init(color: c.opacity(0.14), location: 0.55),
                    .init(color: .clear, location: 1),
                ])
                .frame(width: 500, height: 460)
            case .panel:
                EllipticalGradient(stops: [
                    .init(color: c.opacity(0.34), location: 0), .init(color: .clear, location: 0.7),
                ])
                .frame(width: 520, height: 340)
            }
        }
        .opacity(look.glow)
        .animation(.easeOut(duration: 0.5), value: look.glow)
    }
}

// MARK: Orb

struct Orb: View {
    let look: LightLook
    let size: CGFloat
    let name: String
    let action: () -> Void
    @Environment(\.showsUnconfirmedState) private var unconfirmed

    var body: some View {
        Button(action: action) {
            OrbFace(look: look, size: size)
        }
        .buttonStyle(OrbPressStyle())
        .reportsOrbCenter()
        .accessibilityLabel(Describe.powerAction(name, isOn: look.isOn, unconfirmed: unconfirmed))
    }
}

struct OrbFace: View {
    let look: LightLook
    let size: CGFloat
    /// The wide outer bloom. Small orbs go without it so it does not wash over their neighbors.
    var halo = true

    var body: some View {
        let c = look.color
        // Sized in fractions of the orb, so the shading follows the orb while its size animates.
        let lit = EllipticalGradient(
            stops: [
                .init(color: .white.opacity(0.9), location: 0),
                .init(color: c, location: 0.36),
                .init(color: c.opacity(0.8), location: 0.72),
                .init(color: c.opacity(0.6), location: 1),
            ],
            center: UnitPoint(x: 0.38, y: 0.32), startRadiusFraction: 0, endRadiusFraction: 0.92
        )
        let off = EllipticalGradient(
            stops: [.init(color: Theme.offOrbLight, location: 0), .init(color: Theme.offOrbDark, location: 0.72)],
            center: UnitPoint(x: 0.38, y: 0.32), startRadiusFraction: 0, endRadiusFraction: 0.92
        )
        ZStack {
            Circle().fill(off)
                .overlay(Circle().strokeBorder(.white.opacity(0.06), lineWidth: 1))
                .opacity(look.isOn ? 0 : 1)
            Circle().fill(lit)
                .colorMultiply(Color(white: 0.55 + 0.45 * look.glow))
                .opacity(look.isOn ? 1 : 0)
        }
        .frame(width: size, height: size)
        .shadow(color: c.opacity(look.isOn ? 0.6 : 0), radius: size * 0.27 * look.glow)
        .shadow(color: c.opacity(look.isOn && halo ? 0.3 : 0), radius: size * 0.64 * look.glow)
        .animation(.easeOut(duration: 0.5), value: look.isOn)
    }
}

struct OrbPressStyle: ButtonStyle {
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let scale: CGFloat = reduceMotion ? 1 : configuration.isPressed ? 0.98 : hovering ? 1.025 : 1
        configuration.label
            .scaleEffect(scale)
            .animation(.easeOut(duration: 0.25), value: scale)
            .onHover { hovering = $0 }
    }
}
