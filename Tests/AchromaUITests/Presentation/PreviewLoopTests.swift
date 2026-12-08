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

    /// What Core Animation shows: the colors spaced evenly over one period, blended in a straight line, back to the
    /// first at the end.
    static func played(_ loop: PreviewLoop, at time: Double) -> RGB {
        let position = loop.offset(at: time) / loop.period * Double(loop.colors.count)
        let index = Int(position)
        let a = loop.colors[index % loop.colors.count], b = loop.colors[(index + 1) % loop.colors.count]
        let f = position - Double(index)
        return RGB(r: a.r + (b.r - a.r) * f, g: a.g + (b.g - a.g) * f, b: a.b + (b.b - a.b) * f)
    }

    /// The played loop follows the preview at every moment, flashes and flickers included. Sunrise and Sunset restart
    /// from one end of their ramp, which the loop blends over one sample, so those few moments are left out.
    @Test(arguments: Effect.allCases) func aPlayedLoopFollowsThePreview(effect: Effect) {
        let loop = effect.previewLoop
        let step = loop.period / Double(loop.colors.count)
        var worst = (gap: 0.0, time: 0.0)
        for i in 0..<20_000 {
            let time = loop.period * Double(i) / 20_000
            if effect == .sunrise || effect == .sunset, time > loop.period - step { continue }
            let gap = Self.distance(Self.played(loop, at: time), effect.preview(at: time))
            if gap > worst.gap { worst = (gap, time) }
        }
        #expect(worst.gap * 255 < 2, "\(effect)'s loop is \(worst.gap * 255)/255 off the preview at \(worst.time)")
    }

    /// A dot's layer takes its rate as a `Float` and the orb's clock as a `Double`. Any gap between the two adds up:
    /// a week at the default speed put a Sparkle dot 20/255 off the orb.
    @Test func theDotAndTheOrbRunAtTheSameRate() {
        for speed in UInt8.min...UInt8.max {
            let rate = EffectClock.rate(speed: speed)
            #expect(Double(Float(rate)) == rate, "speed \(speed): the layer runs at \(Float(rate)), the orb at \(rate)")
        }
    }

    @Test func aLoopTakesItsPeriodInEffectTimeAtTheEffectSpeed() {
        let loop = Effect.prism.previewLoop
        #expect(loop.period == 9)
        #expect(abs(loop.duration(speed: 0) - 9 / 0.3) < 1e-5)
        #expect(abs(loop.duration(speed: 255) - 9 / 2) < 1e-5)
    }
}
