import BulbKit
import SwiftUI

// MARK: Rows

struct HoverRow: ButtonStyle {
    var selected = false
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background(
                RoundedRectangle(cornerRadius: 8).fill(
                    selected ? Theme.segment : hovering || configuration.isPressed ? Theme.hover : .clear)
            )
            .onHover { hovering = $0 }
    }
}

// MARK: Small parts

struct StatusLabel: View {
    let text: String
    let tone: Presentation.Tone
    let look: LightLook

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
            if look.isOn {
                LiveDot(look: look, glow: 0.8, radius: 4)
            } else {
                Circle().fill(Theme.secondary)
            }
        case .pending:
            Circle().strokeBorder(Theme.secondary, lineWidth: 1.5).modifier(Pulse())
        case .problem:
            Circle().fill(Theme.problem)
        }
    }
}

extension EnvironmentValues {
    /// Set by `readout(_:)`, so each control inside draws the light's state only once it is known.
    @Entry var readout = Readout.known
}

extension View {
    /// Draws the controls inside blank until the light's state is known, and reveals it in `Reveal`'s cascade once
    /// it is. Blank controls are inert: there is nothing shown to adjust.
    func readout(_ readout: Readout) -> some View {
        environment(\.readout, readout).disabled(readout != .known)
    }
}

/// A value in words, or a dash while the light's state is not known. Both take the same line, so the reveal does not
/// move what is around it.
struct ReadoutText: View {
    let text: String
    var alignment: Alignment = .trailing
    @Environment(\.readout) private var readout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: alignment) {
            if readout == .known {
                Text(text).transition(.opacity)
            } else {
                Text("–").foregroundStyle(Theme.text.opacity(0.4)).transition(.opacity)
            }
        }
        .animation(Reveal.value.animation(to: readout, reduceMotion: reduceMotion), value: readout)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Describe.value(text, readout))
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
    @Environment(\.readout) private var readout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                if readout == .known {
                    ZStack {
                        Capsule().fill(Theme.text.opacity(0.16)).opacity(isOn ? 0 : 1)
                        LivePaint(look: look, coat: .each).cut { Capsule() }.opacity(isOn ? 1 : 0)
                    }
                    .transition(.opacity)
                    // The thumb comes from the middle, where it says neither on nor off.
                    Circle().fill(isOn ? .white : Theme.text).frame(width: 18, height: 18).padding(2)
                        .frame(maxWidth: .infinity, alignment: isOn ? .trailing : .leading)
                        .transition(
                            Reveal.grow(from: 0.5, reduceMotion: reduceMotion)
                                .combined(with: reduceMotion ? .identity : .offset(x: isOn ? -8 : 8)))
                } else {
                    Capsule().strokeBorder(Theme.text.opacity(0.16), lineWidth: 1.5).transition(.opacity)
                }
            }
            .frame(width: 38, height: 22)
            .contentShape(Capsule())
            .animation(Reveal.power.animation(to: readout, reduceMotion: reduceMotion), value: readout)
            .animation(.easeOut(duration: 0.25), value: isOn)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(Describe.value(isOn ? "On" : "Off", readout))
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
