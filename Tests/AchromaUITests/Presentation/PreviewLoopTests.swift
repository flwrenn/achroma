import BulbKit
import Testing

@testable import AchromaUI

struct PreviewLoopTests {
    static func distance(_ a: RGB, _ b: RGB) -> Double { max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b)) }

    /// A loop started at any moment, today's clock included, shows what the orb shows then. That holds only when the
    /// loop's period is one the preview really repeats after.
    @Test(arguments: Effect.allCases) func aLoopStartedAnyTimeShowsWhatTheClockShows(effect: Effect) {
        let loop = effect.previewLoop
        let today = EffectClock.time(.now, speed: Effect.defaultSpeed)
        for time in [0.37, 4.21, 1234.567, today] {
            let gap = Self.distance(effect.preview(at: loop.offset(at: time)), effect.preview(at: time))
            #expect(gap < 1e-3, "\(effect)'s \(loop.period) s loop is \(gap * 255)/255 off the clock at \(time)")
        }
    }

    @Test func aLoopTakesItsPeriodInEffectTimeAtTheEffectSpeed() {
        let loop = Effect.prism.previewLoop
        #expect(loop.period == 9)
        #expect(abs(loop.duration(speed: 0) - 9 / 0.3) < 1e-9)
        #expect(abs(loop.duration(speed: 255) - 9 / 2) < 1e-9)
    }
}
