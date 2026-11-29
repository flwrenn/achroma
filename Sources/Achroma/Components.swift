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
    static func reduce(value: inout Anchor<CGPoint>?, nextValue: () -> Anchor<CGPoint>?) { value = value ?? nextValue() }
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
                EllipticalGradient(stops: [.init(color: c.opacity(0.1), location: 0), .init(color: .clear, location: 0.8)])
                    .frame(width: 1560, height: 1160)
                EllipticalGradient(stops: [.init(color: c.opacity(0.42), location: 0), .init(color: c.opacity(0.14), location: 0.55), .init(color: .clear, location: 1)])
                    .frame(width: 500, height: 460)
            case .panel:
                EllipticalGradient(stops: [.init(color: c.opacity(0.34), location: 0), .init(color: .clear, location: 0.7)])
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

    var body: some View {
        Button(action: action) {
            OrbFace(look: look, size: size)
        }
        .buttonStyle(OrbPressStyle())
        .reportsOrbCenter()
        .accessibilityLabel(look.isOn ? "Turn \(name) off" : "Turn \(name) on")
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

// MARK: Sliders

/// A horizontal track the user drags or steps with the arrow keys. `fraction` is 0...1.
/// `inset` is how far from each edge 0 and 1 sit, so a thumb stays inside the track.
struct DragTrack<Content: View>: View {
    let fraction: Double
    let inset: CGFloat
    let label: String
    let valueText: String
    let onChange: (Double) -> Void
    @ViewBuilder let content: (_ width: CGFloat) -> Content

    var body: some View {
        GeometryReader { proxy in
            content(proxy.size.width)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0).onChanged { drag in
                        let usable = max(1, proxy.size.width - 2 * inset)
                        onChange(min(max((drag.location.x - inset) / usable, 0), 1))
                    }
                )
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { step(-0.02) }
        .onKeyPress(.rightArrow) { step(0.02) }
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(valueText)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: _ = step(0.05)
            case .decrement: _ = step(-0.05)
            @unknown default: break
            }
        }
    }

    private func step(_ delta: Double) -> KeyPress.Result {
        onChange(min(max(fraction + delta, 0), 1))
        return .handled
    }
}

/// The brightness slider: a pill filled with the light color up to the value.
struct BrightnessPill: View {
    let brightness: Brightness
    let look: LightLook
    let height: CGFloat
    let onChange: (Brightness) -> Void

    var body: some View {
        // The track spans the bulb's raw range, so every step left dims and every step right brightens.
        let lowest = Double(Brightness.range.lowerBound), span = Double(Brightness.range.upperBound) - lowest
        let fraction = (Double(brightness.raw) - lowest) / span
        DragTrack(fraction: fraction, inset: 0, label: "Brightness", valueText: Describe.percent(brightness), onChange: { onChange(Brightness(clamping: Int((lowest + span * $0).rounded()))) }) { width in
            let cap = height / 2
            let fill = cap + fraction * (width - cap)
            ZStack(alignment: .leading) {
                Theme.track
                Rectangle().fill(look.fillStyle).frame(width: fill)
                RoundedRectangle(cornerRadius: 3)
                    .fill(Theme.base.opacity(0.4))
                    .frame(width: 6, height: height * 0.44)
                    .offset(x: max(fill - cap * 0.62 - 3, cap * 0.38))
            }
            .clipShape(Capsule())
        }
        .frame(height: height)
        .shadow(color: look.color.opacity(look.isOn ? 0.25 : 0), radius: height * 0.34 * look.glow)
    }
}

/// A gradient strip with a ring thumb: hue, color temperature, effect speed.
struct GradientStrip: View {
    enum Thumb { case ring, solid }

    let fill: AnyShapeStyle
    let fraction: Double
    let height: CGFloat
    let thumbSize: CGFloat
    var thumb: Thumb = .ring
    /// Hidden while an effect drives the color, so the knob never contradicts the orb.
    var showsThumb = true
    let label: String
    let valueText: String
    let onChange: (Double) -> Void

    var body: some View {
        let inset = max(height, thumbSize) / 2
        DragTrack(fraction: fraction, inset: inset, label: label, valueText: valueText, onChange: onChange) { width in
            ZStack(alignment: .leading) {
                Capsule().fill(fill).frame(height: height)
                Group {
                    switch thumb {
                    case .ring:
                        Circle().strokeBorder(Theme.text, lineWidth: thumbSize > 20 ? 3 : 2.5)
                    case .solid:
                        Circle().fill(Theme.text)
                    }
                }
                .frame(width: thumbSize, height: thumbSize)
                .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                .opacity(showsThumb ? 1 : 0)
                .offset(x: inset - thumbSize / 2 + fraction * (width - 2 * inset))
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: max(height, thumbSize))
    }
}

enum Strips {
    static let kelvinRange = 2000.0...6500.0

    static var temperature: AnyShapeStyle {
        AnyShapeStyle(LinearGradient(colors: temperatureStops, startPoint: .leading, endPoint: .trailing))
    }

    /// Warm to cool, evenly spaced across `kelvinRange`.
    static let temperatureStops = stride(from: 2000, through: 6500, by: 500).map { Color(ColorMath.rgb(kelvin: $0)) }

    static var hue: AnyShapeStyle {
        AnyShapeStyle(LinearGradient(colors: hueStops, startPoint: .leading, endPoint: .trailing))
    }

    static let hueStops = stride(from: 0.0, through: 360, by: 30).map { Color(HueSaturation(hue: $0.truncatingRemainder(dividingBy: 360), saturation: 1).rgb) }

    static func kelvinFraction(_ state: LightState) -> Double {
        guard case let .white(mireds) = state.color else { return (4000 - kelvinRange.lowerBound) / 4500 }
        return min(max((Double(mireds.kelvin) - kelvinRange.lowerBound) / 4500, 0), 1)
    }

    static func kelvin(at fraction: Double) -> Int { Int(kelvinRange.lowerBound + fraction * 4500) }
}

struct TemperatureStrip: View {
    let state: LightState
    let height: CGFloat
    let thumbSize: CGFloat
    let onChange: (LightColor) -> Void

    var body: some View {
        GradientStrip(
            fill: Strips.temperature, fraction: Strips.kelvinFraction(state), height: height, thumbSize: thumbSize,
            showsThumb: state.effect == nil,
            label: "Color temperature", valueText: Describe.color(state.color),
            onChange: { onChange(.white(Mireds(kelvin: Strips.kelvin(at: $0)))) }
        )
    }
}

struct HueStrip: View {
    let state: LightState
    let height: CGFloat
    let thumbSize: CGFloat
    let onChange: (LightColor) -> Void

    var body: some View {
        let current = state.color.hueSaturation
        GradientStrip(
            fill: Strips.hue, fraction: current.hue / 360, height: height, thumbSize: thumbSize,
            showsThumb: state.effect == nil,
            label: "Color", valueText: Describe.name(current),
            onChange: { fraction in
                let saturation = current.saturation < 0.4 ? 0.85 : current.saturation
                onChange(.color(HueSaturation(hue: min(fraction * 360, 359.9), saturation: saturation)))
            }
        )
    }
}

struct SpeedSlider: View {
    let running: RunningEffect
    let onChange: (UInt8) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text("Slow").foregroundStyle(Theme.secondary)
            GradientStrip(
                fill: AnyShapeStyle(Theme.text.opacity(0.14)), fraction: Double(running.speed) / 255, height: 6, thumbSize: 18, thumb: .solid,
                label: "Effect speed", valueText: "\(Int(Double(running.speed) / 255 * 100))%",
                onChange: { onChange(UInt8(($0 * 255).rounded())) }
            )
            Text("Fast").foregroundStyle(Theme.secondary)
        }
        .font(.system(size: 12))
    }
}

// MARK: Color wheel

/// Hue around the rim, saturation toward the center, with a draggable knob.
struct ColorWheel: View {
    let point: HueSaturation
    /// Hidden while an effect drives the color, so the knob never contradicts the orb.
    var showsKnob = true
    let onChange: (HueSaturation) -> Void
    @State private var dragging: HueSaturation?

    var body: some View {
        let shown = dragging ?? point
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let radius = side / 2
            let angle = shown.hue * .pi / 180
            ZStack {
                Circle().fill(AngularGradient(colors: Strips.hueStops, center: .center, startAngle: .degrees(-90), endAngle: .degrees(270)))
                Circle().fill(RadialGradient(colors: [.white, .white.opacity(0)], center: .center, startRadius: 0, endRadius: radius))
                Circle().strokeBorder(.white.opacity(0.08), lineWidth: 1)
                PickerKnob(color: Color(shown.rgb))
                    .position(x: radius * (1 + shown.saturation * sin(angle)), y: radius * (1 - shown.saturation * cos(angle)))
                    .opacity(showsKnob || dragging != nil ? 1 : 0)
            }
            .frame(width: side, height: side)
            .contentShape(Circle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        let dx = Double(drag.location.x - radius), dy = Double(drag.location.y - radius)
                        let picked = HueSaturation(hue: atan2(dx, -dy) * 180 / .pi, saturation: hypot(dx, dy) / Double(radius))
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
            let (dh, ds): (Double, Double) = switch press.key {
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
        .accessibilityValue("\(Describe.name(shown)), saturation \(Int(shown.saturation * 100))%")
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

    /// The share of the diameter each pole band takes.
    static let poleBand = 0.07

    /// Solid inside each pole band, where the knob's center never goes, so the knob always sits on the color it picks.
    private static let fill: LinearGradient = {
        let colors = Strips.temperatureStops
        let stops = colors.enumerated().map { index, color in
            Gradient.Stop(color: color, location: poleBand + (1 - 2 * poleBand) * Double(index) / Double(colors.count - 1))
        }
        return LinearGradient(stops: stops, startPoint: .bottom, endPoint: .top)
    }()

    var body: some View {
        GeometryReader { proxy in
            let side = min(proxy.size.width, proxy.size.height)
            let geometry = TemperatureDiscGeometry(radius: side / 2, poleInset: side * Self.poleBand)
            let knob = dragging ?? geometry.point(fraction: Strips.kelvinFraction(state), lateral: lateral)
            ZStack {
                Circle().fill(Self.fill)
                Circle().strokeBorder(.white.opacity(0.08), lineWidth: 1)
                PickerKnob(color: Color(ColorMath.rgb(kelvin: Strips.kelvin(at: geometry.fraction(at: knob)))))
                    .position(knob)
                    .opacity(state.effect == nil || dragging != nil ? 1 : 0)
            }
            .frame(width: side, height: side)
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
        .accessibilityValue(Describe.color(state.color))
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

// MARK: Mode picker

enum LightMode: String, CaseIterable {
    case color = "Color", white = "White"

    init(_ color: LightColor) {
        switch color {
        case .white: self = .white
        case .xy: self = .color
        }
    }
}

struct ModePicker: View {
    @Binding var selection: LightMode
    let compact: Bool
    @Namespace private var pill
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(LightMode.allCases, id: \.self) { mode in
                let selected = mode == selection
                Button { selection = mode } label: {
                    Text(mode.rawValue)
                        .font(.system(size: compact ? 12 : 13, weight: .medium))
                        .foregroundStyle(selected ? Theme.text : Theme.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, compact ? 4 : 7)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: compact ? 6 : 8)
                                    .fill(Theme.segmentSelected)
                                    .matchedGeometryEffect(id: "selection", in: pill)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(compact ? 2 : 3)
        .background(RoundedRectangle(cornerRadius: compact ? 8 : 10).fill(Theme.segment))
        .animation(Motion.modeSwitch(reduceMotion: reduceMotion), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Light mode")
    }
}

enum Motion {
    /// The spring shared by the mode picker's pill and the swap of the controls under it, so they move as one gesture.
    static func modeSwitch(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.42, bounce: 0.14)
    }
}

extension AnyTransition {
    /// A plain cross-fade between the Color and White controls; the mode picker's sliding pill carries the motion.
    static func modeSwap(reduceMotion: Bool) -> AnyTransition {
        AnyTransition.opacity.animation(reduceMotion ? .easeOut(duration: 0.15) : .easeInOut(duration: 0.22))
    }
}

// MARK: Rows

struct HoverRow: ButtonStyle {
    var selected = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Theme.segment : hovering || configuration.isPressed ? Theme.hover : .clear))
            .onHover { hovering = $0 }
    }
}

struct Swatch: View {
    let rgb: RGB
    let size: CGFloat
    var selected = false

    var body: some View {
        let c = Color(rgb)
        Circle()
            .fill(c)
            .frame(width: size, height: size)
            .shadow(color: c.opacity(0.7), radius: 5)
            .overlay {
                if selected {
                    Circle().strokeBorder(Theme.text, lineWidth: 1.5).padding(-3.5)
                }
            }
    }
}

struct SceneList: View {
    let scenes: [LightScene]
    let compact: Bool
    let isShown: (LightScene) -> Bool
    let apply: (LightScene) -> Void

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(scenes.enumerated()), id: \.element.id) { index, scene in
                if index > 0 { Theme.rowDivider.frame(height: 1) }
                let shown = isShown(scene)
                Button { apply(scene) } label: {
                    HStack(spacing: 10) {
                        Text(scene.name)
                            .fontWeight(shown ? .semibold : .regular)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Text(Describe.scene(scene.patch))
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                        Swatch(rgb: scene.swatch, size: compact ? 12 : 14, selected: shown)
                    }
                    .font(.system(size: compact ? 13 : 14))
                    .foregroundStyle(Theme.text)
                    .padding(.vertical, compact ? 7 : 10)
                    .padding(.horizontal, compact ? 4 : 6)
                }
                .buttonStyle(HoverRow())
                .accessibilityLabel(scene.name)
                .accessibilityValue(Describe.scene(scene.patch))
                .accessibilityAddTraits(shown ? .isSelected : [])
            }
        }
    }
}

/// The two-column effects list with its speed slider, shown while an effect runs.
struct EffectsSection: View {
    let state: LightState
    let compact: Bool
    let toggle: (Effect) -> Void
    let setSpeed: (RunningEffect, UInt8) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 0) {
                ForEach(Effect.ordered, id: \.self) { effect in
                    let running = state.effect?.effect == effect
                    Button { toggle(effect) } label: {
                        HStack(spacing: 8) {
                            EffectDot(effect: effect, speed: state.effect?.speed ?? Effect.defaultSpeed)
                            Text(effect.name)
                                .lineLimit(1)
                                .fixedSize()
                            Spacer(minLength: 0)
                        }
                        .font(.system(size: 13))
                        .foregroundStyle(running ? Theme.text : Theme.secondary)
                        .padding(.vertical, compact ? 6 : 8)
                        .padding(.horizontal, 4)
                    }
                    .buttonStyle(HoverRow())
                    .accessibilityLabel(effect.name)
                    .accessibilityAddTraits(running ? .isSelected : [])
                }
            }
            if let running = state.effect {
                SpeedSlider(running: running) { setSpeed(running, $0) }
                    .padding(.top, compact ? 8 : 14)
                    .padding(.horizontal, compact ? 4 : 6)
                    .padding(.bottom, compact ? 6 : 0)
            }
        }
    }
}

/// A small dot playing a preview of the effect. Still when motion is reduced.
struct EffectDot: View {
    let effect: Effect
    let speed: UInt8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion)) { context in
            Swatch(rgb: effect.preview(at: reduceMotion ? 8 : EffectClock.time(context.date, speed: speed)), size: 10)
        }
        .accessibilityHidden(true)
    }
}

// MARK: Small parts

struct StatusLabel: View {
    let text: String
    let tone: Presentation.Tone
    let look: LightLook
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 7) {
            dot.frame(width: 7, height: 7)
            Text(text)
        }
        .font(.system(size: 12))
        .foregroundStyle(Theme.secondary)
    }

    @ViewBuilder private var dot: some View {
        switch tone {
        case .live:
            let c = look.isOn ? look.color : Theme.secondary
            Circle().fill(c).shadow(color: c.opacity(look.isOn ? 0.8 : 0), radius: 4)
        case .pending:
            let ring = Circle().strokeBorder(Theme.secondary, lineWidth: 1.5)
            if reduceMotion {
                ring
            } else {
                // Scoped to the ring. A `withAnimation(.repeatForever)` here once swept the sidebar's launch layout
                // into the same endless transaction, so the sidebar bounced for as long as the app ran.
                ring.phaseAnimator([1.0, 0.25]) { content, opacity in
                    content.opacity(opacity)
                } animation: { _ in .easeInOut(duration: 0.6) }
            }
        case .problem:
            Circle().fill(Theme.problem)
        }
    }
}

struct SectionTitle: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Theme.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct PowerSwitch: View {
    let isOn: Bool
    let look: LightLook
    var label = "Power"
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Capsule()
                .fill(isOn ? look.fillStyle : AnyShapeStyle(Theme.text.opacity(0.16)))
                .frame(width: 38, height: 22)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(isOn ? .white : Theme.text).frame(width: 18, height: 18).padding(2)
                }
                .animation(.easeOut(duration: 0.25), value: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

/// Plain text that brightens on hover, for quiet actions like "Open Achroma" and "Try again".
struct TextLink: View {
    let title: String
    var size: CGFloat = 13
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: size))
                .foregroundStyle(hovering ? Theme.text : Theme.secondary)
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// A soft filled button for the few explicit actions in non-happy states.
struct SoftButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Capsule().fill(Theme.segmentSelected))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}
