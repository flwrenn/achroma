import BulbKit
import SwiftUI

/// Effect previews run on one clock whose rate follows the effect speed, as in the mockup.
enum EffectClock {
    static func time(_ date: Date, speed: UInt8) -> Double {
        date.timeIntervalSinceReferenceDate * (0.3 + 1.7 * Double(speed) / 255)
    }
}

/// How an effect dot draws. Twelve previews at 20 Hz cost about a fifth of a core, so they play only while their window
/// appears active, and in a window in the background they go dark like an off light's dot rather than freeze on a
/// frame that reads as a running effect.
enum EffectDotMode: Equatable {
    case playing, still, dark

    init(active: Bool, reduceMotion: Bool) {
        self = !active ? .dark : reduceMotion ? .still : .playing
    }
}

extension Effect {
    /// Display order, warm to cool, as in the mockup.
    static let ordered: [Effect] = [
        .candle, .fireplace, .prism, .sunrise, .sunset, .sparkle, .opal, .glisten, .underwater, .cosmos, .sunbeam,
        .enchant,
    ]

    var name: String { String(describing: self).capitalized }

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
