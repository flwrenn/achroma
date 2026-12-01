import BulbKit
import CoreGraphics
import Testing

@testable import AchromaUI

struct TemperatureDiscGeometryTests {
    /// A disc 200 pt across, so its center is (100, 100) and the knob's center travels from y 10 to y 190.
    let disc = TemperatureDiscGeometry(radius: 100, poleInset: 10)

    func distanceFromCenter(_ point: CGPoint) -> Double {
        hypot(point.x - 100, point.y - 100)
    }

    @Test func topIsCoolAndBottomIsWarm() {
        #expect(disc.fraction(at: CGPoint(x: 100, y: 0)) == 1)
        #expect(disc.fraction(at: CGPoint(x: 100, y: 200)) == 0)
        #expect(abs(disc.fraction(at: CGPoint(x: 100, y: 100)) - 0.5) < 1e-12)
    }

    @Test func temperatureRisesEvenlyWithHeight() {
        #expect(abs(disc.fraction(at: CGPoint(x: 100, y: 55)) - 0.75) < 1e-12)
        #expect(abs(disc.fraction(at: CGPoint(x: 100, y: 145)) - 0.25) < 1e-12)
    }

    @Test(arguments: [-5000.0, -40, 100, 260, 5000])
    func pointerFarAboveOrBelowReachesTheEndOfTheRange(x: Double) {
        #expect(disc.fraction(at: disc.clamped(CGPoint(x: x, y: -5000))) == 1)
        #expect(disc.fraction(at: disc.clamped(CGPoint(x: x, y: 5000))) == 0)
    }

    @Test func clampedPointIsInsideTheDiscAndBetweenThePoleBands() {
        for x in stride(from: -150.0, through: 350, by: 12.5) {
            for y in stride(from: -150.0, through: 350, by: 12.5) {
                let spot = disc.clamped(CGPoint(x: x, y: y))
                #expect(distanceFromCenter(spot) <= 100 + 1e-9, "(\(x), \(y)) clamped to \(spot)")
                #expect((10.0...190).contains(spot.y), "(\(x), \(y)) clamped to \(spot)")
            }
        }
    }

    @Test func pointInsideTheDiscIsUnchanged() {
        let inside = CGPoint(x: 70, y: 130)
        #expect(disc.clamped(inside) == inside)
    }

    @Test(arguments: [-5000.0, 5000])
    func pointerFarToTheSideKeepsItsHeightAndLandsOnTheRim(x: Double) {
        for y: CGFloat in [10, 40, 100, 163, 190] {
            let spot = disc.clamped(CGPoint(x: x, y: y))
            #expect(spot.y == y)
            #expect(abs(distanceFromCenter(spot) - 100) < 1e-9, "height \(y) landed at \(spot)")
            #expect((spot.x > 100) == (x > 100))
        }
    }

    @Test func lateralRunsFromOneRimToTheOther() {
        #expect(abs(disc.lateral(at: CGPoint(x: 0, y: 100)) + 1) < 1e-12)
        #expect(disc.lateral(at: CGPoint(x: 100, y: 100)) == 0)
        #expect(abs(disc.lateral(at: CGPoint(x: 150, y: 100)) - 0.5) < 1e-12)
        #expect(abs(disc.lateral(at: CGPoint(x: 200, y: 100)) - 1) < 1e-12)
    }

    @Test(arguments: [0.0, 0.25, 0.5, 0.8, 1], [-1.0, -0.4, 0, 0.7, 1])
    func knobPositionRoundTrips(fraction: Double, lateral: Double) {
        let spot = disc.point(fraction: fraction, lateral: lateral)
        #expect(abs(disc.fraction(at: spot) - fraction) < 1e-9)
        #expect(abs(disc.lateral(at: spot) - lateral) < 1e-9)
        let clamped = disc.clamped(spot)
        #expect(abs(clamped.x - spot.x) < 1e-9 && clamped.y == spot.y, "the knob at \(spot) is not a spot it may sit")
    }

    /// The light stores whole mireds, so the knob comes back from the light's state a little off the drop point.
    @MainActor @Test func droppedKnobStaysWhereItWasDropped() {
        let window = TemperatureDiscGeometry(radius: 104, poleInset: 208 * TemperatureDisc.poleBand)
        for x in stride(from: -40.0, through: 248, by: 8) {
            for y in stride(from: -40.0, through: 248, by: 0.5) {
                let dropped = window.clamped(CGPoint(x: x, y: y))
                let color = LightColor.white(Mireds(kelvin: Strips.kelvin(at: window.fraction(at: dropped))))
                let state = LightState(isOn: true, brightness: Brightness(percent: 100), color: color)
                let shown = window.point(fraction: Strips.kelvinFraction(state), lateral: window.lateral(at: dropped))
                #expect(hypot(shown.x - dropped.x, shown.y - dropped.y) < 2, "dropped at \(dropped), shown at \(shown)")
            }
        }
    }
}
