import BulbKit
import SwiftUI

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
    @Environment(\.showsUnconfirmedState) private var unconfirmed

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(scenes.enumerated()), id: \.element.id) { index, scene in
                if index > 0 { Theme.rowDivider.frame(height: 1) }
                let shown = isShown(scene)
                Button {
                    apply(scene)
                } label: {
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
                .accessibilityValue(Describe.selection(Describe.scene(scene.patch), shown, unconfirmed: unconfirmed))
                .accessibilityAddTraits(shown && !unconfirmed ? .isSelected : [])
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
    @Environment(\.showsUnconfirmedState) private var unconfirmed

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible())], spacing: 0) {
                ForEach(Effect.ordered, id: \.self) { effect in
                    let running = state.effect?.effect == effect
                    Button {
                        toggle(effect)
                    } label: {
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
                    .accessibilityValue(Describe.selection("", running, unconfirmed: unconfirmed))
                    .accessibilityAddTraits(running && !unconfirmed ? .isSelected : [])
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

/// A small dot playing a preview of the effect, as `EffectDotMode` says.
struct EffectDot: View {
    let effect: Effect
    let speed: UInt8
    @Environment(\.appearsActive) private var appearsActive
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let mode = EffectDotMode(active: appearsActive, reduceMotion: reduceMotion)
        ZStack {
            OrbFace(look: .off, size: 10, halo: false)
            if mode != .dark {
                Clock(interval: 1.0 / 20, running: mode == .playing) { date in
                    Swatch(rgb: effect.preview(at: mode == .still ? 8 : EffectClock.time(date, speed: speed)), size: 10)
                }
                .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : Theme.ease, value: mode)
        .accessibilityHidden(true)
    }
}
