import Testing

@testable import AchromaUI

struct EffectDotModeTests {
    @Test func aDotPlaysInAWindowInFocus() {
        #expect(EffectDotMode(active: true, reduceMotion: false) == .playing)
    }

    @Test func aDotHoldsOneFrameWithReduceMotion() {
        #expect(EffectDotMode(active: true, reduceMotion: true) == .still)
    }

    @Test func aDotGoesDarkInAWindowInTheBackground() {
        #expect(EffectDotMode(active: false, reduceMotion: false) == .dark)
        #expect(EffectDotMode(active: false, reduceMotion: true) == .dark)
    }
}
