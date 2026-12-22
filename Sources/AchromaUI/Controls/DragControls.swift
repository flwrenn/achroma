import BulbKit
import SwiftUI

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
    @Environment(\.readout) private var readout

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
        .accessibilityValue(Describe.value(valueText, readout))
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
    @Environment(\.readout) private var readout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // The track spans the bulb's raw range, so every step left dims and every step right brightens.
        let lowest = Double(Brightness.range.lowerBound), span = Double(Brightness.range.upperBound) - lowest
        let fraction = (Double(brightness.raw) - lowest) / span
        let known = readout == .known
        DragTrack(
            fraction: fraction, inset: 0, label: "Brightness", valueText: Describe.percent(brightness),
            onChange: { onChange(Brightness(clamping: Int((lowest + span * $0).rounded()))) }
        ) { width in
            let cap = height / 2
            let fill = cap + fraction * (width - cap)
            let knob = max(fill - cap * 0.62 - 3, cap * 0.38)
            ZStack(alignment: .leading) {
                Theme.track.clipShape(Capsule())
                if known {
                    // Fills from empty to the level, with the knob riding the edge.
                    LivePaint(look: look, coat: .each).frame(width: fill)
                        .cut(alignment: .leading) { Capsule().frame(width: width) }
                        .transition(reduceMotion ? .opacity : .unroll)
                    RoundedRectangle(cornerRadius: 3)
                        .fill(Theme.base.opacity(0.4))
                        .frame(width: 6, height: height * 0.44)
                        .offset(x: knob)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(x: cap * 0.38 - knob)))
                }
            }
            .liveShadow(look, opacity: known && look.isOn ? 0.25 : 0, radius: height * 0.34 * look.glow) {
                ZStack(alignment: .leading) {
                    Theme.track
                    Color.black.frame(width: fill)
                }
                .clipShape(Capsule())
            }
            .animation(Reveal.brightness.animation(to: readout, reduceMotion: reduceMotion), value: readout)
        }
        .frame(height: height)
        .animation(Reveal.brightness.animation(to: readout, reduceMotion: reduceMotion), value: readout)
    }
}

private struct Unroll: ViewModifier {
    let progress: CGFloat

    func body(content: Content) -> some View {
        content.mask(alignment: .leading) { Rectangle().scaleEffect(x: progress, anchor: .leading) }
    }
}

extension AnyTransition {
    /// Uncovers the view from its leading edge.
    fileprivate static var unroll: AnyTransition {
        .modifier(active: Unroll(progress: 0), identity: Unroll(progress: 1))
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
    @Environment(\.readout) private var readout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let inset = max(height, thumbSize) / 2
        DragTrack(fraction: fraction, inset: inset, label: label, valueText: valueText, onChange: onChange) { width in
            let center = inset + fraction * (width - 2 * inset)
            ZStack(alignment: .leading) {
                if readout == .known {
                    Capsule().fill(fill).frame(height: height).transition(.opacity)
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
                    .offset(x: center - thumbSize / 2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(
                        Reveal.grow(
                            from: 0.5, anchor: UnitPoint(x: width > 0 ? center / width : 0, y: 0.5),
                            reduceMotion: reduceMotion))
                } else {
                    Capsule().fill(Theme.track).frame(height: height).transition(.opacity)
                }
            }
            .frame(maxHeight: .infinity)
            .animation(Reveal.detail.animation(to: readout, reduceMotion: reduceMotion), value: readout)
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

    static let hueStops = stride(from: 0.0, through: 360, by: 30).map {
        Color(HueSaturation(hue: $0.truncatingRemainder(dividingBy: 360), saturation: 1).rgb)
    }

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
                fill: AnyShapeStyle(Theme.text.opacity(0.14)), fraction: Double(running.speed) / 255, height: 6,
                thumbSize: 18, thumb: .solid,
                label: "Effect speed", valueText: "\(Int(Double(running.speed) / 255 * 100))%",
                onChange: { onChange(UInt8(($0 * 255).rounded())) }
            )
            Text("Fast").foregroundStyle(Theme.secondary)
        }
        .font(.system(size: 12))
    }
}
