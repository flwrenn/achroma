import BulbKit
import SwiftUI

/// Effect previews run on one clock whose rate follows the effect speed, as in the mockup.
enum EffectClock {
    /// Effect seconds per second. Rounded to a `Float`, the type of a Core Animation layer's speed, so a dot's loop and
    /// the orb run at exactly one rate. Unrounded, a Sparkle dot drifted 20/255 off the orb in a week.
    static func rate(speed: UInt8) -> Double { Double(Float(0.3 + 1.7 * Double(speed) / 255)) }

    static func time(_ date: Date, speed: UInt8) -> Double {
        date.timeIntervalSinceReferenceDate * rate(speed: speed)
    }
}

/// One period of an effect's preview, for a player that repeats it on its own.
struct PreviewLoop {
    /// Roughly how many samples per effect second. Core Animation blends between them in straight lines, so at 20
    /// Sparkle's flash peaked between samples and played 15/255 dimmer than the orb's, and Candle lost 6/255.
    static let sampleRate = 60.0

    /// In effect seconds.
    let period: Double
    /// Evenly spaced over one period from 0. The color after the last is the first again.
    let colors: [RGB]

    /// Seconds one pass takes at this speed.
    func duration(speed: UInt8) -> Double { period / EffectClock.rate(speed: speed) }

    /// How far into a pass the preview is at `time` in effect seconds, so a loop that starts there agrees with
    /// `EffectClock`, the orb, and the other dots. Starting from the top would put every dot back at its first color on each
    /// change of speed, so a dragged speed slider would freeze them.
    func offset(at time: Double) -> Double {
        let p = time.truncatingRemainder(dividingBy: period)
        return p < 0 ? p + period : p
    }
}

extension Effect {
    /// Display order, warm to cool, as in the mockup.
    static let ordered: [Effect] = [
        .candle, .fireplace, .prism, .sunrise, .sunset, .sparkle, .opal, .glisten, .underwater, .cosmos, .sunbeam,
        .enchant,
    ]

    var name: String { String(describing: self).capitalized }

    /// The moment a still preview shows, under Reduce Motion and for a scene.
    static let stillTime = 8.0

    var previewLoop: PreviewLoop {
        let count = Int((previewPeriod * PreviewLoop.sampleRate).rounded())
        let step = previewPeriod / Double(count)
        return PreviewLoop(period: previewPeriod, colors: (0..<count).map { preview(at: Double($0) * step) })
    }

    /// Seconds of effect time after which `preview(at:)` repeats exactly. For the sines that is 2π over the largest
    /// frequency every one of them is a whole multiple of. A loop of any other length drifts from the clock: a 18.15 s
    /// Sparkle loop showed a color up to 79/255 away from the orb's at the same moment.
    private var previewPeriod: Double {
        switch self {
        case .candle: 2 * .pi / 0.7  // 7, 13.3, and 23.1 per second
        case .fireplace: 2 * .pi / 0.1  // 1.7, 5.3, and 9.1
        case .prism: 9  // 40 degrees of hue a second
        case .sunrise, .sunset: 12.5  // 0.08 of the way a second
        case .sparkle: 2 * .pi / 9
        case .opal: 2 * .pi / 0.5
        case .glisten: 2 * .pi / 3
        case .underwater: 2 * .pi / 0.1  // 0.9 and 2.3
        case .cosmos: 2 * .pi / 0.6
        case .sunbeam: 2 * .pi / 1.5
        case .enchant: 2 * .pi / 0.7
        }
    }

    /// An on-screen stand-in for what the bulb does, not a model of it.
    func preview(at t: Double) -> RGB {
        switch self {
        case .candle:
            let n = sin(t * 7) + 0.5 * sin(t * 13.3) + 0.3 * sin(t * 23.1)
            return hsl(28 + n * 3, 1, 0.5 + 0.05 * n)
        case .fireplace: return hsl(16 + 8 * sin(t * 1.7) + 4 * sin(t * 5.3), 1, 0.5 + 0.04 * sin(t * 9.1))
        case .prism: return hsl(t * 40, 0.9, 0.58)
        case .sunrise:
            let p = (t * 0.08).truncatingRemainder(dividingBy: 1)
            return hsl(4 + 42 * p, 1, 0.32 + 0.36 * p)
        case .sunset:
            let p = 1 - (t * 0.08).truncatingRemainder(dividingBy: 1)
            return hsl(4 + 42 * p, 1, 0.32 + 0.36 * p)
        case .sparkle: return hsl(45, 0.25, 0.7 + 0.25 * pow(max(0, sin(t * 9)), 8))
        case .opal: return hsl(200 + 70 * sin(t * 0.5), 0.5, 0.74)
        case .glisten: return hsl(40, 0.4, 0.68 + 0.12 * sin(t * 3))
        case .underwater: return hsl(192 + 16 * sin(t * 0.9), 0.85, 0.48 + 0.05 * sin(t * 2.3))
        case .cosmos: return hsl(252 + 34 * sin(t * 0.6), 0.75, 0.56)
        case .sunbeam: return hsl(42, 0.95, 0.6 + 0.07 * sin(t * 1.5))
        case .enchant: return hsl(302 + 30 * sin(t * 0.7), 0.7, 0.64)
        }
    }
}

private func hsl(_ h: Double, _ s: Double, _ l: Double) -> RGB {
    let h = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    let s = min(max(s, 0), 1), l = min(max(l, 0), 1)
    let a = s * min(l, 1 - l)
    func f(_ n: Double) -> Double {
        let k = (n + h / 30).truncatingRemainder(dividingBy: 12)
        return l - a * max(-1, min(k - 3, 9 - k, 1))
    }
    return RGB(r: f(0), g: f(8), b: f(4))
}
