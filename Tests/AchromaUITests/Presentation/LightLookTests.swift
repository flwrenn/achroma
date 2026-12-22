import BulbKit
import Foundation
import Testing

@testable import AchromaUI

struct LightLookTests {
    let red = RGB(r: 1, g: 0, b: 0), yellow = RGB(r: 1, g: 1, b: 0), green = RGB(r: 0, g: 1, b: 0)
    let cyan = RGB(r: 0, g: 1, b: 0.9), blue = RGB(r: 0, g: 0, b: 1), magenta = RGB(r: 1, g: 0, b: 1)
    let warm = LightColor.white(Mireds(kelvin: 2700)).rgb
    let candle = RunningEffect(effect: .candle)
    let now = Date(timeIntervalSinceReferenceDate: 1234.5)

    func look(
        _ color: LightColor = .white(Mireds(kelvin: 2700)), on: Bool = true, percent: Double = 100,
        effect: RunningEffect? = nil
    ) -> LightLook {
        LightLook(state: LightState(isOn: on, brightness: Brightness(percent: percent), color: color, effect: effect))
    }

    func group(_ members: LightLook...) -> LightLook {
        LightLook(members: members, brightness: Brightness(percent: 50))
    }

    @Test func colorsAreOrderedAroundTheWheelFromBlueThroughRedToCyan() {
        #expect(
            LightLook.byHue([green, red, cyan, magenta, yellow, blue]) == [blue, magenta, red, yellow, green, cyan])
        #expect(LightLook.byHue([warm, blue]) == [blue, warm])
        #expect(LightLook.byHue([warm]) == [warm])
        #expect(LightLook.byHue([]) == [])
    }

    @Test func oneLightFillsWithItsOwnColor() {
        let shown = look(percent: 50)
        #expect(shown.rgb(at: now) == warm)
        #expect(shown.fill(at: now) == [warm])
        #expect(look(on: false).fill(at: now) == [LightLook.offRGB])
    }

    @Test func severalLightsGlowInTheMeanOfThoseThatAreOnAndFillWithEachOfTheirColors() {
        let first = look(.color(HueSaturation(hue: 0, saturation: 1)))
        let last = look(.color(HueSaturation(hue: 240, saturation: 1)))
        let group = group(first, look(.white(Mireds(kelvin: 6500)), on: false), last)
        let (a, b) = (first.rgb(at: now), last.rgb(at: now))
        #expect(group.isOn)
        #expect(abs(group.rgb(at: now).r - (a.r + b.r) / 2) < 1e-9)
        #expect(abs(group.rgb(at: now).b - (a.b + b.b) / 2) < 1e-9)
        #expect(
            group.fill(at: now) == [b, a],
            "the light that is off lent its color, or the order is not by hue")
        #expect(abs(group.glow - look(percent: 50).glow) < 1e-9)
    }

    @Test func oneOfSeveralLightsOnFillsSolid() {
        let group = group(look(), look(.white(Mireds(kelvin: 6500)), on: false))
        #expect(group.fill(at: now) == [warm])
        #expect(group.rgb(at: now) == warm)
    }

    @Test func severalLightsAllOffLookOff() {
        let group = group(look(on: false), look(.white(Mireds(kelvin: 6500)), on: false))
        #expect(!group.isOn)
        #expect(group.glow == 0)
        #expect(group.rgb(at: now) == LightLook.offRGB)
    }

    // MARK: Effects

    /// The window server plays a loop. A color that moves without one is sampled in the app 30 times a second, which
    /// takes about 40% of a core.
    @Test func lightsPlayingOneEffectTogetherAreOneLoop() {
        let playing = look(effect: candle)
        #expect(playing.loop == candle)
        #expect(group(playing, playing).loop == candle)
        #expect(group(playing, look(on: false)).loop == candle, "a light that is off broke the loop")
    }

    @Test func aMixOfEffectsMovesWithoutALoop() {
        let playing = look(effect: candle)
        let others = [
            look(), look(effect: RunningEffect(effect: .prism)), look(effect: RunningEffect(effect: .candle, speed: 1)),
        ]
        for other in others {
            for mix in [group(playing, other), group(other, playing)] {
                #expect(mix.loop == nil)
                #expect(mix.moves)
            }
        }
    }

    @Test func aStillOrDarkLightDoesNotMove() {
        for still in [look(), look(on: false, effect: candle), group(look(), look())] {
            #expect(still.loop == nil)
            #expect(!still.moves)
        }
    }

    /// Under Reduce Motion a single effect shows its still frame, so the same effects in a mix show theirs.
    @Test func aMixWithNoClockHoldsEachEffectsStillFrame() {
        let prism = Effect.prism.preview(at: Effect.stillTime)
        let slow = look(effect: RunningEffect(effect: .prism, speed: 1))
        let fast = look(effect: RunningEffect(effect: .prism, speed: 250))
        #expect(group(slow, fast).fill(at: nil) == [prism, prism])
    }

    @Test func aMixBlendsEachEffectWhereItsOwnClockIs() {
        let prism = RunningEffect(effect: .prism, speed: 40)
        let a = Effect.candle.preview(at: EffectClock.time(now, speed: candle.speed))
        let b = Effect.prism.preview(at: EffectClock.time(now, speed: 40))
        let mix = group(look(effect: candle), look(effect: prism)).rgb(at: now)
        #expect(abs(mix.r - (a.r + b.r) / 2) < 1e-9)
        #expect(abs(mix.g - (a.g + b.g) / 2) < 1e-9)
        #expect(abs(mix.b - (a.b + b.b) / 2) < 1e-9)
    }
}
