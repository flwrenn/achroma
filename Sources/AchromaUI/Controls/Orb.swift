import BulbKit
import SwiftUI

// MARK: Glow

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

    /// Lays the soft radial glow of the light behind the view, centered on the orb. None until the state is known.
    func glow(_ look: LightLook, _ readout: Readout, spread: GlowSpread) -> some View {
        backgroundPreferenceValue(OrbCenterKey.self) { anchor in
            GeometryReader { proxy in
                if let anchor {
                    GlowLayer(look: look, readout: readout, spread: spread).position(proxy[anchor])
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
    let readout: Readout
    let spread: GlowSpread
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if readout == .known {
                bloom
                    .opacity(look.glow)
                    .animation(.easeOut(duration: 0.5), value: look.glow)
                    .transition(Reveal.grow(from: 0.6, reduceMotion: reduceMotion))
            }
        }
        .animation(Reveal.glow.animation(to: readout, reduceMotion: reduceMotion), value: readout)
    }

    @ViewBuilder private var bloom: some View {
        let c = Color.black
        switch spread {
        case .window:
            LivePaint(look: look).frame(width: 1560, height: 1160).mask {
                ZStack {
                    EllipticalGradient(stops: [
                        .init(color: c.opacity(0.1), location: 0), .init(color: c.opacity(0), location: 0.8),
                    ])
                    EllipticalGradient(stops: [
                        .init(color: c.opacity(0.42), location: 0), .init(color: c.opacity(0.14), location: 0.55),
                        .init(color: c.opacity(0), location: 1),
                    ])
                    .frame(width: 500, height: 460)
                }
            }
        case .panel:
            LivePaint(look: look).frame(width: 520, height: 340).mask {
                EllipticalGradient(stops: [
                    .init(color: c.opacity(0.34), location: 0), .init(color: c.opacity(0), location: 0.7),
                ])
            }
        }
    }
}

// MARK: Orb

struct Orb: View {
    let look: LightLook
    let size: CGFloat
    let name: String
    let action: () -> Void
    @Environment(\.readout) private var readout

    var body: some View {
        Button(action: action) {
            OrbFace(look: look, size: size)
        }
        .buttonStyle(OrbPressStyle())
        .reportsOrbCenter()
        .accessibilityLabel(Describe.powerAction(name, isOn: look.isOn, readout))
        .accessibilityValue(Describe.value("", readout))
    }
}

/// A light as an orb, or a ring while its state is not known.
struct OrbFace: View {
    let look: LightLook
    let size: CGFloat
    /// The wide outer bloom. Small orbs go without it so it does not wash over their neighbors.
    var halo = true
    @Environment(\.readout) private var readout

    var body: some View {
        face.readoutFace(readout, size: size)
    }

    @ViewBuilder private var face: some View {
        let near = size * 0.27 * look.glow, far = size * 0.64 * look.glow
        ZStack {
            Circle()
                .fill(
                    Self.shading([
                        .init(color: Theme.offOrbLight, location: 0), .init(color: Theme.offOrbDark, location: 0.72),
                    ])
                )
                .overlay(Circle().strokeBorder(.white.opacity(0.06), lineWidth: 1))
                .opacity(look.isOn ? 0 : 1)
            lit
                // Dims the paint and the highlight together. The mask below keeps it inside the orb.
                .overlay(Color.black.opacity(0.45 * (1 - look.glow)))
                .mask(silhouette)
                .opacity(look.isOn ? 1 : 0)
        }
        .frame(width: size, height: size)
        // The paint is a square, and its mask does not keep clicks out of the corners.
        .contentShape(Circle())
        .liveShadow(look, opacity: look.isOn ? 0.6 : 0, radius: near) { silhouette }
        .liveShadow(look, opacity: look.isOn && halo ? 0.3 : 0, radius: far) {
            // The far shadow falls from the orb and its near shadow together.
            ZStack {
                silhouette.blur(radius: near).opacity(0.6)
                silhouette
            }
        }
        .animation(.easeOut(duration: 0.5), value: look.isOn)
    }

    /// The light's color with a white highlight fading into it.
    @ViewBuilder private var lit: some View {
        if look.moves {
            // SwiftUI blends white into a color perceptually, which a white overlay cannot do over a color that moves.
            // These stops were fitted to that blend over the loops of the effects: 6/255 off on average, 29/255 at worst.
            LivePaint(look: look)
                .overlay(
                    Self.shading([
                        .init(color: .white, location: 0), .init(color: .white.opacity(0.55), location: 0.18),
                        .init(color: .white.opacity(0.22), location: 0.306),
                        .init(color: .white.opacity(0), location: 0.36),
                    ]))
        } else {
            Self.shading([.init(color: .white, location: 0), .init(color: Color(look.rgb(at: nil)), location: 0.36)])
        }
    }

    /// How solid the lit orb is, center to edge.
    private var silhouette: some View {
        Circle().fill(
            Self.shading([
                .init(color: .black.opacity(0.9), location: 0), .init(color: .black, location: 0.36),
                .init(color: .black.opacity(0.8), location: 0.72), .init(color: .black.opacity(0.6), location: 1),
            ]))
    }

    /// Sized in fractions of the orb, so the shading follows the orb while its size animates.
    private static func shading(_ stops: [Gradient.Stop]) -> EllipticalGradient {
        EllipticalGradient(
            stops: stops, center: UnitPoint(x: 0.38, y: 0.32), startRadiusFraction: 0, endRadiusFraction: 0.92)
    }
}

extension View {
    /// Shows this face of a light once its state is known, and a ring of `size` until then, so the state from before
    /// this connection is never drawn, lit or dark. The face is inserted with the reported state when it lands.
    func readoutFace(_ readout: Readout, size: CGFloat) -> some View {
        modifier(ReadoutFace(readout: readout, size: size))
    }
}

private struct ReadoutFace: ViewModifier {
    let readout: Readout
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        ZStack {
            if readout == .known {
                content.transition(Reveal.grow(from: 0.6, reduceMotion: reduceMotion))
            } else {
                ReadingRing(spins: readout == .reading).transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .animation(Reveal.orb.animation(to: readout, reduceMotion: reduceMotion), value: readout)
    }
}

/// An orb with no state in it: a faint ring, with a bright arc turning while the bulb's report is on its way. Still,
/// with no arc, once the bulb has not answered, and under Reduce Motion.
struct ReadingRing: View {
    let spins: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().strokeBorder(Theme.text.opacity(0.12), lineWidth: 2)
            if spins && !reduceMotion {
                Circle()
                    .strokeBorder(
                        AngularGradient(
                            stops: [
                                .init(color: .clear, location: 0.62),
                                .init(color: Theme.text.opacity(0.75), location: 1),
                            ],
                            center: .center),
                        lineWidth: 2
                    )
                    .modifier(Spin(period: Reveal.spinPeriod))
            }
        }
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
