import CoreGraphics
import Testing
@testable import Achroma

struct OrbitLayoutTests {
    /// The main column beside the scenes sidebar in the default window.
    let column: CGFloat = 420

    @Test func theSelectedSlotIsInTheCenterAndTheOthersKeepTheirOrderAroundIt() {
        // All lights and three lights. 108 is the 132 orb's half, a 22 gap, and half a 40 orb; 62 more per step.
        #expect(OrbitLayout(count: 4, selected: 0, columnWidth: column).offsets == [0, 108, 170, -108])
        #expect(OrbitLayout(count: 4, selected: 1, columnWidth: column).offsets == [-108, 0, 108, 170])
        #expect(OrbitLayout(count: 4, selected: 2, columnWidth: column).offsets == [170, -108, 0, 108])
        #expect(OrbitLayout(count: 4, selected: 3, columnWidth: column).offsets == [108, 170, -108, 0])
    }

    @Test func halfTheOthersSitOnEachSideWithTheOddOneOnTheRight() {
        for count in 2...8 {
            for selected in 0..<count {
                let offsets = OrbitLayout(count: count, selected: selected, columnWidth: 760).offsets
                #expect(offsets.count { $0 > 0 } == count / 2, "\(count) slots, \(selected) selected")
                #expect(offsets.count { $0 < 0 } == count - 1 - count / 2, "\(count) slots, \(selected) selected")
                #expect(offsets[selected] == 0)
                #expect(Set(offsets).count == count, "two slots share a place")
            }
        }
    }

    @Test func smallOrbsAreFortyWideWithRoomForNamesWhileASideFits() {
        for count in 2...5 {
            let layout = OrbitLayout(count: count, selected: 0, columnWidth: column)
            #expect(layout.pitch == 62)
            #expect(layout.size == 40)
            #expect(layout.showsLabels)
        }
    }

    @Test func aCrowdedSideShrinksItsOrbsAndDropsTheNames() {
        // All lights and six lights: three a side in (210 - 12 - 66) / 3 = 44 each.
        let seven = OrbitLayout(count: 7, selected: 0, columnWidth: column)
        #expect(seven.pitch == 44)
        #expect(seven.size == 29)
        #expect(!seven.showsLabels)
        #expect(seven.offsets == [0, 95.5, 139.5, 183.5, -183.5, -139.5, -95.5])

        let nine = OrbitLayout(count: 9, selected: 0, columnWidth: column)
        #expect(nine.pitch == 33)
        #expect(nine.size == 21)

        // Two a side still fit a narrow column, without their names.
        let narrow = OrbitLayout(count: 5, selected: 0, columnWidth: 360)
        #expect(narrow.pitch == 51)
        #expect(narrow.size == 33)
        #expect(!narrow.showsLabels)
        #expect(OrbitLayout(count: 5, selected: 0, columnWidth: 380).showsLabels)
    }

    @Test func smallOrbsNeverShrinkBelowEighteen() {
        #expect(OrbitLayout(count: 17, selected: 0, columnWidth: 400).size == 18)
    }

    @Test func noOrbLeavesTheColumn() {
        for count in 2...9 {
            for width: CGFloat in [400, 420, 500, 760] {
                let layout = OrbitLayout(count: count, selected: count / 3, columnWidth: width)
                let reach = layout.offsets.map { abs($0) + layout.size / 2 }.max() ?? 0
                #expect(reach <= width / 2 - 12, "\(count) slots in \(width)")
            }
        }
    }
}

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
