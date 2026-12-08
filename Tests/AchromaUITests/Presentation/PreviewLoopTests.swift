import BulbKit
import Testing

@testable import AchromaUI

struct PreviewLoopTests {
    /// Two 8-bit steps on any channel, below what a 10 pt dot shows.
    static let tolerance = 2.0 / 255

    static func distance(_ a: RGB, _ b: RGB) -> Double { max(abs(a.r - b.r), abs(a.g - b.g), abs(a.b - b.b)) }

    /// The worst gap, over the second pass of a loop of `count` samples, between the loop and the preview it stands for.
    static func secondPassError(_ effect: Effect, count: Int) -> Double {
        (0..<count).map { i in
            distance(effect.preview(at: Double(i) / 20), effect.preview(at: Double(count + i) / 20))
        }.max() ?? .infinity
    }

    /// The shortest period from 1 to 400 effect seconds that would pass, for the failure message.
    static func passingPeriod(_ effect: Effect) -> String {
        guard let count = (20...8000).first(where: { secondPassError(effect, count: $0) <= tolerance }) else {
            return "none up to 400 s"
        }
        return "\(Double(count) / 20) s"
    }

    @Test(arguments: Effect.allCases) func playedOnRepeatTheLoopShowsThePreview(effect: Effect) {
        let loop = effect.previewLoop
        let n = loop.colors.count
        let worst =
            (0..<2 * n).map { i in
                Self.distance(loop.colors[i % n], effect.preview(at: Double(i) / PreviewLoop.sampleRate))
            }.max() ?? .infinity
        #expect(
            worst <= Self.tolerance,
            "\(effect)'s \(loop.period) s loop is \(worst * 255)/255 off the preview on its second pass; try \(Self.passingPeriod(effect))"
        )
    }

    @Test func aLoopTakesItsPeriodInEffectTimeAtTheEffectSpeed() {
        let loop = Effect.prism.previewLoop
        #expect(loop.period == 9)
        #expect(abs(loop.duration(speed: 0) - 9 / 0.3) < 1e-9)
        #expect(abs(loop.duration(speed: 255) - 9 / 2) < 1e-9)
    }

    @Test func aLoopStartedAnyTimeShowsWhatTheClockShows() {
        let loop = Effect.prism.previewLoop
        for time in [0, 4.5, 1234.55, -3.05] {
            let index = Int((loop.offset(at: time) * PreviewLoop.sampleRate).rounded()) % loop.colors.count
            #expect(Self.distance(loop.colors[index], Effect.prism.preview(at: time)) <= Self.tolerance, "at \(time)")
        }
    }
}
