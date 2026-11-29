import BulbKit
import SwiftUI

/// Where the orbit puts its slots: the selected one in the center at full size, the others small beside it in their
/// cyclic order, half on each side and the odd one on the right.
struct OrbitLayout: Equatable {
    static let centerSize: CGFloat = 132

    /// The distance between the centers of two neighboring small orbs.
    let pitch: CGFloat
    /// The diameter of a small orb.
    let size: CGFloat
    /// False once the small orbs sit too close for their names.
    let showsLabels: Bool
    /// Each slot's center as a distance from the orbit's center. Zero for the selected slot.
    let offsets: [CGFloat]

    /// - Parameter columnWidth: the width the orbit may fill. A side that would not fit shrinks its orbs.
    init(count: Int, selected: Int, columnWidth: CGFloat) {
        let right = count / 2
        let pitch = min(62, ((columnWidth / 2 - 12 - Self.centerSize / 2) / CGFloat(max(1, right))).rounded(.down))
        let size = min(max((pitch * 0.65).rounded(), 18), 40)
        self.pitch = pitch
        self.size = size
        showsLabels = pitch >= 56
        offsets = (0..<count).map { slot in
            let ahead = (slot - selected + count) % count
            let steps = ahead <= right ? ahead : ahead - count
            guard steps != 0 else { return 0 }
            let first = Self.centerSize / 2 + (pitch - size) + size / 2
            return CGFloat(steps.signum()) * (first + CGFloat(abs(steps) - 1) * pitch)
        }
    }
}

/// Every light inside the footprint of one orb: a ring of overlapping orbs.
struct BouquetLayout: Equatable {
    /// An orb's diameter as a fraction of the footprint.
    let scale: CGFloat
    /// Each orb's center as a fraction of the footprint, measured from its center with y down.
    let centers: [CGPoint]

    init(count: Int) {
        let scale: CGFloat = switch count {
        case ...1: 1
        case 2: 0.58
        case 3: 0.54
        case 4: 0.48
        default: 0.42
        }
        self.scale = scale
        // Two lights sit left and right. More start at the top and go clockwise.
        let start: CGFloat = count == 2 ? .pi : -.pi / 2
        centers = (0..<count).map { index in
            let angle = start + CGFloat(index) * 2 * .pi / CGFloat(count)
            return CGPoint(x: cos(angle) * (1 - scale) / 2, y: sin(angle) * (1 - scale) / 2)
        }
    }
}

/// All lights drawn as one orb. Lights that are on blend as light does where they overlap.
struct Bouquet: View {
    let lights: [Light]
    let size: CGFloat

    var body: some View {
        let layout = BouquetLayout(count: lights.count)
        ZStack {
            ForEach(Array(zip(lights, layout.centers)), id: \.0.id) { light, center in
                let isOn = light.displayed?.isOn == true
                LightTimeline(state: light.displayed) { look in
                    OrbFace(look: look, size: size * layout.scale, halo: false)
                }
                .blendMode(isOn ? .screen : .normal)
                .offset(x: center.x * size, y: center.y * size)
                .zIndex(isOn ? 1 : 0)
            }
        }
        .frame(width: size, height: size)
        .compositingGroup()
    }
}

/// A target's orb in its live color: the light's own, or the bouquet for all lights.
struct TargetFace: View {
    let target: LightTarget
    let size: CGFloat
    var halo = false

    var body: some View {
        switch target.id {
        case .all:
            Bouquet(lights: target.lights, size: size)
        case .light:
            LightTimeline(state: target.displayed) { look in
                OrbFace(look: look, size: size, halo: halo)
            }
        }
    }
}

/// Every target as an orb. Clicking a small one selects it, clicking the center one toggles its power.
struct Orbit: View {
    let columnWidth: CGFloat
    @Environment(LightStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The selection the orbs last came to rest on. While it trails the store's, the orbs are moving.
    @State private var restingSelection: LightTarget.ID?

    var body: some View {
        let targets = store.targets
        let selected = targets.firstIndex { $0.id == store.selection } ?? 0
        let layout = OrbitLayout(count: targets.count, selected: selected, columnWidth: columnWidth)
        let moving = restingSelection != nil && restingSelection != store.selection
        ZStack {
            ForEach(Array(targets.enumerated()), id: \.element.id) { index, target in
                slot(target, isSelected: index == selected, layout)
                    .offset(x: layout.offsets[index])
                    .zIndex(index == selected ? 1 : 0)
            }
            // The names are their own layer. Attached to the orbs, they slid and cross-faded over the readout
            // while the orbs changed size. Here they leave at once and return when the orbs rest.
            ForEach(Array(targets.enumerated()), id: \.element.id) { index, target in
                Color.clear
                    .frame(width: layout.size, height: layout.size)
                    .overlay(alignment: .bottom) {
                        Text(target.name)
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondary)
                            .lineLimit(1)
                            .frame(width: min(60, layout.pitch - 4))
                            .alignmentGuide(.bottom) { $0[.top] - 9 }
                    }
                    .opacity(index == selected || !layout.showsLabels || moving ? 0 : 1)
                    .animation(nil, value: store.selection)
                    .offset(x: layout.offsets[index])
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .frame(height: OrbitLayout.centerSize)
        .animation(reduceMotion ? nil : Theme.ease, value: store.selection)
        .task(id: store.selection) {
            if !reduceMotion { try? await Task.sleep(for: .seconds(Theme.easeDuration - 0.04)) }
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { restingSelection = store.selection }
        }
    }

    private func slot(_ target: LightTarget, isSelected: Bool, _ layout: OrbitLayout) -> some View {
        let name = target.name
        return Button {
            if isSelected { target.togglePower() } else { store.select(target.id) }
        } label: {
            TargetFace(target: target, size: isSelected ? OrbitLayout.centerSize : layout.size, halo: isSelected)
        }
        .buttonStyle(OrbPressStyle())
        .reportsOrbCenter(isSelected)
        .accessibilityLabel(isSelected ? "Turn \(name) \(target.displayed?.isOn == true ? "off" : "on")" : "Show \(name)")
    }
}
