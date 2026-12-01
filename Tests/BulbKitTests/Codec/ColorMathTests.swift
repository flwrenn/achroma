import Testing

@testable import BulbKit

struct ColorMathTests {
    func hueDistance(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b).truncatingRemainder(dividingBy: 360)
        return min(d, 360 - d)
    }

    @Test(arguments: [0.0, 30, 60, 120, 180, 210, 240, 280, 320])
    func hueSurvivesTheRoundTripThroughXY(hue: Double) {
        let xy = ColorMath.xy(HueSaturation(hue: hue, saturation: 0.8))
        let back = ColorMath.hueSaturation(x: xy.x, y: xy.y)
        #expect(hueDistance(back.hue, hue) < 3, "hue \(hue) came back as \(back.hue)")
        #expect(abs(back.saturation - 0.8) < 0.08, "saturation came back as \(back.saturation)")
    }

    @Test func pointOutsideTheGamutLandsOnItsEdge() {
        // Far past the red corner.
        let clamped = ColorMath.clampedToGamut(x: 0.8, y: 0.2)
        #expect(clamped.x != 0.8 || clamped.y != 0.2)
        // On the red-blue edge, so it lies on the line between those corners.
        let (r, b) = (ColorMath.gamut.red, ColorMath.gamut.blue)
        let cross = (clamped.x - r.x) * (b.y - r.y) - (clamped.y - r.y) * (b.x - r.x)
        #expect(abs(cross) < 1e-9)
        #expect(clamped.x <= r.x && clamped.x >= b.x)
    }

    @Test func pointInsideTheGamutIsUnchanged() {
        let inside = ColorMath.clampedToGamut(x: 0.3127, y: 0.329)
        #expect(inside.x == 0.3127 && inside.y == 0.329)
    }

    @Test func pureRedIsKeptInsideGamutC() {
        let red = ColorMath.xy(HueSaturation(hue: 0, saturation: 1))
        let again = ColorMath.clampedToGamut(x: red.x, y: red.y)
        #expect(abs(again.x - red.x) < 1e-12 && abs(again.y - red.y) < 1e-12)
    }

    @Test func warmWhiteRendersWarm() {
        let rgb = LightColor.white(Mireds(kelvin: 3472)).rgb
        #expect(rgb.r > rgb.g && rgb.g > rgb.b)
    }

    @Test func coolWhiteRendersBluerThanWarm() {
        let warm = ColorMath.rgb(kelvin: 2000), cool = ColorMath.rgb(kelvin: 6500)
        #expect(cool.b > warm.b)
    }

    @Test func capturedDeepRedRendersRed() {
        // The bulb's report for a deep red, from the codec fixtures.
        let rgb = LightColor.xy(x: 0.6744, y: 0.3212).rgb
        #expect(rgb.r > 0.99, "\(rgb)")
        #expect(rgb.g < 0.3 && rgb.b < 0.3, "\(rgb)")
        #expect(hueDistance(LightColor.xy(x: 0.6744, y: 0.3212).hueSaturation.hue, 0) < 10)
    }
}
