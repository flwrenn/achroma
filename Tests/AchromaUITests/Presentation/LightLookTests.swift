import BulbKit
import Foundation
import Testing

@testable import AchromaUI

struct LightLookTests {
    let red = RGB(r: 1, g: 0, b: 0), yellow = RGB(r: 1, g: 1, b: 0), green = RGB(r: 0, g: 1, b: 0)
    let cyan = RGB(r: 0, g: 1, b: 0.9), blue = RGB(r: 0, g: 0, b: 1), magenta = RGB(r: 1, g: 0, b: 1)
    let warm = ColorMath.rgb(kelvin: 2700)

    func look(_ color: LightColor, on: Bool = true, percent: Double = 100) -> LightLook {
        LightLook(
            state: LightState(isOn: on, brightness: Brightness(percent: percent), color: color), date: .distantPast)
    }

    @Test func colorsAreOrderedAroundTheWheelFromBlueThroughRedToCyan() {
        #expect(
            LightLook.byHue([green, red, cyan, magenta, yellow, blue]) == [blue, magenta, red, yellow, green, cyan])
        #expect(LightLook.byHue([warm, blue]) == [blue, warm])
        #expect(LightLook.byHue([warm]) == [warm])
        #expect(LightLook.byHue([]) == [])
    }

    @Test func oneLightFillsWithItsOwnColor() {
        let shown = look(.white(Mireds(kelvin: 2700)), percent: 50)
        #expect(shown.fill == [shown.rgb])
        #expect(look(.white(Mireds(kelvin: 2700)), on: false).fill == [LightLook.offRGB])
    }

    @Test func severalLightsGlowInTheMeanOfThoseThatAreOnAndFillWithEachOfTheirColors() {
        let members = [
            look(.color(HueSaturation(hue: 0, saturation: 1))), look(.white(Mireds(kelvin: 6500)), on: false),
            look(.color(HueSaturation(hue: 240, saturation: 1))),
        ]
        let group = LightLook(members: members, brightness: Brightness(percent: 50))
        #expect(group.isOn)
        #expect(abs(group.rgb.r - (members[0].rgb.r + members[2].rgb.r) / 2) < 1e-9)
        #expect(abs(group.rgb.b - (members[0].rgb.b + members[2].rgb.b) / 2) < 1e-9)
        #expect(
            group.fill == [members[2].rgb, members[0].rgb],
            "the light that is off lent its color, or the order is not by hue")
        #expect(abs(group.glow - look(.white(Mireds(kelvin: 2700)), percent: 50).glow) < 1e-9)
    }

    @Test func oneOfSeveralLightsOnFillsSolid() {
        let members = [look(.white(Mireds(kelvin: 2700))), look(.white(Mireds(kelvin: 6500)), on: false)]
        let group = LightLook(members: members, brightness: Brightness(percent: 100))
        #expect(group.fill == [members[0].rgb])
        #expect(group.rgb == members[0].rgb)
    }

    @Test func severalLightsAllOffLookOff() {
        let group = LightLook(
            members: [look(.white(Mireds(kelvin: 2700)), on: false), look(.white(Mireds(kelvin: 6500)), on: false)],
            brightness: Brightness(percent: 80))
        #expect(!group.isOn)
        #expect(group.glow == 0)
        #expect(group.rgb == LightLook.offRGB)
    }
}
