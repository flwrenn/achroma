import BulbKit
import SwiftUI

/// The two panes beside the controls. Each opens and closes by resizing the window on its own edge.
enum Sidebar: CaseIterable {
    case lights, scenes

    var width: CGFloat {
        switch self {
        case .lights: Theme.lightsSidebarWidth
        case .scenes: Theme.sidebarWidth
        }
    }

    var edge: HorizontalEdge { self == .lights ? .leading : .trailing }

    /// Whether the lights sidebar starts open before the user has chosen. The stage shows one target, so with a
    /// second light the list is the way to it.
    static func lightsOpenUnasked(lights: Int) -> Bool { lights > 1 }

    /// The window frame once this sidebar has opened or closed. The window grows or shrinks on the sidebar's edge,
    /// so the controls stay where they are, and moves only when it would leave the screen.
    func frame(from frame: CGRect, opening: Bool, within visible: CGRect?) -> CGRect {
        var frame = frame
        let change = opening ? width : -width
        frame.size.width += change
        guard let visible else { return frame }
        switch edge {
        case .leading:
            frame.origin.x -= change
            if frame.minX < visible.minX { frame.origin.x = min(visible.minX, visible.maxX - frame.width) }
        case .trailing:
            if frame.maxX > visible.maxX { frame.origin.x = max(visible.minX, visible.maxX - frame.width) }
        }
        return frame
    }
}

/// Every target as a row, and the way to add a light. Clicking a row selects it.
struct LightsSidebar: View {
    @Environment(LightStore.self) private var store
    @Environment(Presence.self) private var presence
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle("Lights").padding(.leading, 6).padding(.bottom, 6)
                ForEach(Array(store.targets.enumerated()), id: \.element.id) { index, target in
                    if index > 0 { Theme.rowDivider.frame(height: 1) }
                    row(target)
                }
                // With no light yet, the window is already the chooser.
                if !store.lights.isEmpty {
                    TextLink(title: "Add a light") { presence.addingLight = true }
                        .padding(.top, 12)
                        .padding(.leading, 2)
                }
            }
            .padding(.top, 6)
            .padding(.horizontal, 10)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.never)
    }

    private func row(_ target: LightTarget) -> some View {
        let selected = target.id == store.selection
        let readout = Readout(target)
        let status = status(target, readout)
        return Button {
            presence.addingLight = false
            withAnimation(Motion.glide(reduceMotion: reduceMotion)) { store.select(target.id) }
        } label: {
            HStack(spacing: 10) {
                switch target.id {
                case .all:
                    // Drawn a little past the swatch's box, as the bouquet's orbs are small at this size.
                    Bouquet(lights: target.lights, size: 18).padding(-2)
                case .light:
                    LightTimeline(state: target.displayed) { Swatch(rgb: $0.rgb, size: 14) }
                        .readoutFace(readout, size: 14)
                }
                Text(target.name)
                    .fontWeight(selected ? .semibold : .regular)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(status)
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Theme.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            .font(.system(size: 14))
            .foregroundStyle(Theme.text)
            .padding(.vertical, 9)
            .padding(.horizontal, 6)
        }
        .buttonStyle(HoverRow(selected: selected))
        .accessibilityLabel(target.name)
        .accessibilityValue(status)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            if case let .light(bulb) = target.id {
                Button("Forget This Light") { store.forget(bulb) }
            }
        }
    }

    private func status(_ target: LightTarget, _ readout: Readout) -> String {
        guard case .light = target.id, let light = target.lights.first else {
            return Presentation.allRowStatus(on: target.onCount, readout)
        }
        return Presentation.rowStatus(light.connection, light.displayed, readout)
    }
}
