import BulbKit
import SwiftUI

/// Every light inside the footprint of one orb: a ring of overlapping orbs.
struct BouquetLayout: Equatable {
    /// An orb's diameter as a fraction of the footprint.
    let scale: CGFloat
    /// Each orb's center as a fraction of the footprint, measured from its center with y down.
    let centers: [CGPoint]

    init(count: Int) {
        let scale: CGFloat =
            switch count {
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
                OrbFace(look: LightLook(state: light.displayed), size: size * layout.scale, halo: false)
                    // Each light's own: they report one after another.
                    .environment(\.readout, Readout(light))
                    // An orb and its shadow blend as one. Apart, the light of both would add up.
                    .compositingGroup()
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
            OrbFace(look: LightLook(state: target.displayed), size: size, halo: halo)
                .environment(\.readout, Readout(target))
        }
    }
}

/// The selected target on the stage: one light's orb, or the bouquet for all lights. A click switches it on or off.
struct StageOrb: View {
    static let size: CGFloat = 132

    let target: LightTarget

    var body: some View {
        Button {
            target.togglePower()
        } label: {
            TargetFace(target: target, size: Self.size, halo: true)
        }
        .buttonStyle(OrbPressStyle())
        .reportsOrbCenter()
        .accessibilityLabel(Describe.powerAction(target.name, isOn: target.displayed?.isOn == true, Readout(target)))
        .accessibilityValue(Describe.value("", Readout(target)))
    }
}
