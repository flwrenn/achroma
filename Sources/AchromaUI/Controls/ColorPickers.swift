import BulbKit
import SwiftUI

// MARK: Color wheel

/// Hue around the rim, saturation toward the center, with a draggable knob.
struct ColorWheel: View {
    let point: HueSaturation
    /// Hidden while an effect drives the color, so the knob never contradicts the orb.
    var showsKnob = true
    let onChange: (HueSaturation) -> Void
    @State private var dragging: HueSaturation?
    @Environment(\.readout) private var readout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shown = dragging ?? point
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let radius = side / 2
            let angle = shown.hue * .pi / 180
            let knob = CGPoint(
                x: radius * (1 + shown.saturation * sin(angle)), y: radius * (1 - shown.saturation * cos(angle)))
            ZStack {
                if readout == .known {
                    ZStack {
                        Circle().fill(
                            AngularGradient(
                                colors: Strips.hueStops, center: .center, startAngle: .degrees(-90),
                                endAngle: .degrees(270)))
                        Circle().fill(
                            RadialGradient(
                                colors: [.white, .white.opacity(0)], center: .center, startRadius: 0, endRadius: radius)
                        )
                    }
                    .transition(.opacity)
                } else {
                    Circle().fill(Theme.track).transition(.opacity)
                }
                Circle().strokeBorder(.white.opacity(0.08), lineWidth: 1)
                if readout == .known {
                    PickerKnob(color: Color(shown.rgb))
                        .position(knob)
                        .opacity(showsKnob || dragging != nil ? 1 : 0)
                        .transition(PickerKnob.reveal(at: knob, side: side, reduceMotion: reduceMotion))
                }
            }
            .frame(width: side, height: side)
            .animation(Reveal.detail.animation(to: readout, reduceMotion: reduceMotion), value: readout)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let dx = Double(drag.location.x - radius), dy = Double(drag.location.y - radius)
                        let picked = HueSaturation(
                            hue: atan2(dx, -dy) * 180 / .pi, saturation: hypot(dx, dy) / Double(radius))
                        dragging = picked
                        onChange(picked)
                    }
                    .onEnded { _ in dragging = nil }
            )
        }
        .aspectRatio(1, contentMode: .fit)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            let (dh, ds): (Double, Double) =
                switch press.key {
                case .leftArrow: (-5, 0)
                case .rightArrow: (5, 0)
                case .upArrow: (0, 0.05)
                default: (0, -0.05)
                }
            onChange(HueSaturation(hue: point.hue + dh, saturation: point.saturation + ds))
            return .handled
        }
        .accessibilityElement()
        .accessibilityLabel("Color")
        .accessibilityValue(
            Describe.value("\(Describe.name(shown)), saturation \(Int(shown.saturation * 100))%", readout))
    }
}

/// The handle on the color wheel and the temperature disc, filled with the color it picks.
private struct PickerKnob: View {
    let color: Color

    var body: some View {
        Circle()
            .fill(color)
            .overlay(Circle().strokeBorder(Theme.text, lineWidth: 3))
            .frame(width: 26, height: 26)
            .shadow(color: .black.opacity(0.45), radius: 4, y: 2)
    }

    /// Grows in where it sits on a picker `side` points across.
    static func reveal(at point: CGPoint, side: CGFloat, reduceMotion: Bool) -> AnyTransition {
        let anchor = side > 0 ? UnitPoint(x: point.x / side, y: point.y / side) : .center
        return Reveal.grow(from: 0.5, anchor: anchor, reduceMotion: reduceMotion)
    }
}

// MARK: Temperature disc

/// Where the knob may sit on the temperature disc, and which temperature each spot means.
/// Cool at the top and warm at the bottom, as in the Hue app.
/// Points are in the disc's own coordinates: origin at its top left, y down.
struct TemperatureDiscGeometry {
    let radius: CGFloat
    /// The knob's center stays this far below the top and above the bottom of the disc, so each end of the range
    /// is a band the pointer can reach from anywhere, not a single point at the pole.
    let poleInset: CGFloat

    /// The nearest spot the knob may sit. Height is clamped first and the chord second, never radially: a pointer
    /// dragged outside the disc keeps its height, so the temperature keeps following it.
    func clamped(_ point: CGPoint) -> CGPoint {
        let y = min(max(point.y, poleInset), 2 * radius - poleInset)
        let reach = halfChord(at: y)
        return CGPoint(x: min(max(point.x, radius - reach), radius + reach), y: y)
    }

    /// 0 at the warm end (bottom), 1 at the cool end (top).
    func fraction(at point: CGPoint) -> Double {
        let travel = 2 * (radius - poleInset)
        // SwiftUI can lay the disc out at zero size, and a NaN here would trap when it becomes a whole kelvin.
        guard travel > 0 else { return 0.5 }
        return min(max((2 * radius - poleInset - point.y) / travel, 0), 1)
    }

    /// -1...1 across the chord at the point's height.
    func lateral(at point: CGPoint) -> Double {
        let spot = clamped(point)
        let reach = halfChord(at: spot.y)
        return reach > 0 ? (spot.x - radius) / reach : 0
    }

    func point(fraction: Double, lateral: Double) -> CGPoint {
        let y = 2 * radius - poleInset - fraction * 2 * (radius - poleInset)
        return CGPoint(x: radius + lateral * halfChord(at: y), y: y)
    }

    private func halfChord(at y: CGFloat) -> CGFloat {
        max(0, radius * radius - (y - radius) * (y - radius)).squareRoot()
    }
}

/// Color temperature as a disc the size of the color wheel, with a draggable knob.
struct TemperatureDisc: View {
    let state: LightState
    /// Where the knob sits across the disc, -1...1. Every spot at one height is the same temperature, so this is not
    /// part of the light's state. The caller holds it, so the knob keeps its place while the disc is off screen.
    @Binding var lateral: Double
    let onChange: (LightColor) -> Void
    @State private var dragging: CGPoint?
    @Environment(\.readout) private var readout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The share of the diameter each pole band takes.
    static let poleBand = 0.07

    /// Solid inside each pole band, where the knob's center never goes, so the knob always sits on the color it picks.
    private static let fill: LinearGradient = {
        let colors = Strips.temperatureStops
        let stops = colors.enumerated().map { index, color in
            Gradient.Stop(
                color: color, location: poleBand + (1 - 2 * poleBand) * Double(index) / Double(colors.count - 1))
        }
        return LinearGradient(stops: stops, startPoint: .bottom, endPoint: .top)
    }()

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let geometry = TemperatureDiscGeometry(radius: side / 2, poleInset: side * Self.poleBand)
            let knob = dragging ?? geometry.point(fraction: Strips.kelvinFraction(state), lateral: lateral)
            ZStack {
                if readout == .known {
                    Circle().fill(Self.fill).transition(.opacity)
                } else {
                    Circle().fill(Theme.track).transition(.opacity)
                }
                Circle().strokeBorder(.white.opacity(0.08), lineWidth: 1)
                if readout == .known {
                    PickerKnob(color: Color(ColorMath.rgb(kelvin: Strips.kelvin(at: geometry.fraction(at: knob)))))
                        .position(knob)
                        .opacity(state.effect == nil || dragging != nil ? 1 : 0)
                        .transition(PickerKnob.reveal(at: knob, side: side, reduceMotion: reduceMotion))
                }
            }
            .frame(width: side, height: side)
            .animation(Reveal.detail.animation(to: readout, reduceMotion: reduceMotion), value: readout)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let picked = geometry.clamped(drag.location)
                        dragging = picked
                        lateral = geometry.lateral(at: picked)
                        pick(geometry.fraction(at: picked))
                    }
                    .onEnded { _ in dragging = nil }
            )
        }
        .aspectRatio(1, contentMode: .fit)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(keys: [.upArrow, .rightArrow]) { _ in step(0.02) }
        .onKeyPress(keys: [.downArrow, .leftArrow]) { _ in step(-0.02) }
        .accessibilityElement()
        .accessibilityLabel("Color temperature")
        .accessibilityValue(Describe.value(Describe.color(state.color), readout))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: _ = step(0.05)
            case .decrement: _ = step(-0.05)
            @unknown default: break
            }
        }
    }

    private func pick(_ fraction: Double) {
        onChange(.white(Mireds(kelvin: Strips.kelvin(at: fraction))))
    }

    private func step(_ delta: Double) -> KeyPress.Result {
        pick(min(max(Strips.kelvinFraction(state) + delta, 0), 1))
        return .handled
    }
}
