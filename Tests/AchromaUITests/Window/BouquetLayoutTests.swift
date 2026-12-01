import CoreGraphics
import Testing

@testable import AchromaUI

struct BouquetLayoutTests {
    @Test func orbsShrinkAsLightsAreAdded() {
        #expect((1...7).map { BouquetLayout(count: $0).scale } == [1, 0.58, 0.54, 0.48, 0.42, 0.42, 0.42])
    }

    @Test func twoLightsSitLeftAndRight() {
        let centers = BouquetLayout(count: 2).centers
        #expect(abs(centers[0].x + 0.21) < 1e-9 && abs(centers[0].y) < 1e-9)
        #expect(abs(centers[1].x - 0.21) < 1e-9 && abs(centers[1].y) < 1e-9)
    }

    @Test func moreLightsStartAtTheTopAndGoClockwise() {
        for count in 3...8 {
            let layout = BouquetLayout(count: count)
            let top = layout.centers[0]
            #expect(abs(top.x) < 1e-9 && abs(top.y + (1 - layout.scale) / 2) < 1e-9, "\(count) lights")
            #expect(layout.centers[1].x > 0, "\(count) lights: the second orb is not to the right of the first")
        }
    }

    @Test func everyOrbTouchesTheFootprintWithoutLeavingIt() {
        for count in 1...8 {
            let layout = BouquetLayout(count: count)
            #expect(layout.centers.count == count)
            for center in layout.centers {
                #expect(abs(hypot(center.x, center.y) + layout.scale / 2 - 0.5) < 1e-9, "\(count) lights")
            }
        }
    }
}
