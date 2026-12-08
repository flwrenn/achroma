import Testing

@testable import AchromaUI

/// A frame count would say more, but a window that is never ordered in ticks on a Mac with a display and never on
/// the CI runner, where the off-screen case then passed without the fix.
struct TickingTests {
    @Test func aClockMovesWhileRunningOnScreenWithMotionAllowed() {
        #expect(Ticking.moves(running: true, onScreen: true, reduceMotion: false))
    }

    @Test func aClockStopsWhileItsWindowIsOffScreen() {
        #expect(!Ticking.moves(running: true, onScreen: false, reduceMotion: false))
    }

    @Test func aClockStopsWhenNotRunningOrWithReduceMotion() {
        #expect(!Ticking.moves(running: false, onScreen: true, reduceMotion: false))
        #expect(!Ticking.moves(running: true, onScreen: true, reduceMotion: true))
    }
}
