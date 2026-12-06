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
                } animation: { _ in
                    .easeInOut(duration: 0.6)
                }
            }
        case .problem:
            Circle().fill(Theme.problem)
        }
    }
}

extension EnvironmentValues {
    /// Set by `tentative(_:)`, so each control inside tells VoiceOver its value is not yet confirmed.
    @Entry var showsUnconfirmedState = false
}

extension View {
    /// Greys out controls that show the last state seen, so it does not read as the bulb's until it reports. They
    /// stay live: a press is held until the report decides it.
    func tentative(_ isTentative: Bool) -> some View {
        environment(\.showsUnconfirmedState, isTentative)
            .saturation(isTentative ? 0 : 1)
            .opacity(isTentative ? 0.45 : 1)
            // Greys out at once, so a stale state never shows in full color, and eases back once confirmed.
            .animation(isTentative ? nil : .easeOut(duration: 0.25), value: isTentative)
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
    @Environment(\.showsUnconfirmedState) private var unconfirmed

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
        .accessibilityValue(Describe.value(isOn ? "On" : "Off", unconfirmed: unconfirmed))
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
