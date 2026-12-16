import BulbKit
import SwiftUI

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
    @Environment(\.readout) private var readout
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(LightMode.allCases, id: \.self) { mode in
                // The mode is the light's until the user picks one, so neither is chosen while its state is unknown.
                let selected = readout == .known && mode == selection
                Button {
                    selection = mode
                } label: {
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
        .animation(Reveal.detail.animation(to: readout, reduceMotion: reduceMotion), value: readout)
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

    /// Carries the controls to values the user did not drag them to, a scene or another light, instead of jumping.
    /// A drag stays out of it, so a knob never lags the pointer. Reduce Motion jumps, as the glide is all movement.
    static func glide(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : Theme.ease(duration: 0.5)
    }
}

extension AnyTransition {
    /// A plain cross-fade between the Color and White controls; the mode picker's sliding pill carries the motion.
    static func modeSwap(reduceMotion: Bool) -> AnyTransition {
        AnyTransition.opacity.animation(reduceMotion ? .easeOut(duration: 0.15) : .easeInOut(duration: 0.22))
    }
}
