import BulbKit
import SwiftUI

/// Effect previews run on one clock whose rate follows the effect speed, as in the mockup.
enum EffectClock {
    /// Effect seconds per second.
    static func rate(speed: UInt8) -> Double { 0.3 + 1.7 * Double(speed) / 255 }

    static func time(_ date: Date, speed: UInt8) -> Double {
        date.timeIntervalSinceReferenceDate * rate(speed: speed)
    }
}

/// One period of an effect's preview, for a player that repeats it on its own.
struct PreviewLoop {
    /// Samples per effect second. Core Animation interpolates between them.
    static let sampleRate = 20.0

    /// The preview at 0, 1/20, 2/20, ... effect seconds. The color after the last is the first again.
    let colors: [RGB]

    /// In effect seconds.
    var period: Double { Double(colors.count) / Self.sampleRate }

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
        return PreviewLoop(colors: (0..<count).map { preview(at: Double($0) / PreviewLoop.sampleRate) })
    }

    /// Seconds of effect time after which `preview(at:)` comes back to where it was, near enough that a loop of that
    /// length has no visible seam. Most previews are sums of sines that never repeat exactly on the 20 Hz sample grid, so
    /// each value is the shortest whole number of samples whose second pass stays within 2/255 of `preview(at:)` on every
    /// channel; Prism, Sunrise, and Sunset repeat exactly. A loop cut where a sine only crosses its starting value, going
    /// the other way, has no jump at the seam but turns the drift around, so the error is checked over the whole second
    /// pass, not just at the seam. `PreviewLoopTests` holds every value to that and names a passing period when one fails.
    private var previewPeriod: Double {
        switch self {
        case .candle: 17.95
        case .fireplace: 188.5
        case .prism: 9
        case .sunrise, .sunset: 12.5
        case .sparkle: 18.15
        case .opal: 12.55
        case .glisten: 2.1
        case .underwater: 62.85
        case .cosmos: 10.45
        case .sunbeam: 4.2
        case .enchant: 8.95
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
