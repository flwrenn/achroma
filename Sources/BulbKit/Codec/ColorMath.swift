import Foundation

/// A display color in gamma-encoded sRGB, each channel 0...1.
public struct RGB: Hashable, Sendable {
    public var r: Double
    public var g: Double
    public var b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    public func scaled(by factor: Double) -> RGB { RGB(r: r * factor, g: g * factor, b: b * factor) }
}

/// A point on the color wheel. Hue in degrees 0..<360, 0 at red. Saturation 0...1, 0 is white.
public struct HueSaturation: Hashable, Sendable {
    public var hue: Double
    public var saturation: Double

    public init(hue: Double, saturation: Double) {
        self.hue = (hue.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
        self.saturation = min(max(saturation, 0), 1)
    }

    /// The wheel's own color at this point: HSV with full value.
    public var rgb: RGB {
        let c = saturation
        let h = hue / 60
        let x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1))
        let (r, g, b): (Double, Double, Double) =
            switch h {
            case ..<1: (c, x, 0)
            case ..<2: (x, c, 0)
            case ..<3: (0, c, x)
            case ..<4: (0, x, c)
            case ..<5: (x, 0, c)
            default: (c, 0, x)
            }
        let m = 1 - c
        return RGB(r: r + m, g: g + m, b: b + m)
    }

    /// The hue and saturation of a display color, ignoring its value.
    public init(_ rgb: RGB) {
        let maxC = max(rgb.r, rgb.g, rgb.b)
        let minC = min(rgb.r, rgb.g, rgb.b)
        let delta = maxC - minC
        guard maxC > 0, delta > 0 else {
            self.init(hue: 0, saturation: 0)
            return
        }
        let hue: Double =
            switch maxC {
            case rgb.r: 60 * ((rgb.g - rgb.b) / delta)
            case rgb.g: 60 * ((rgb.b - rgb.r) / delta + 2)
            default: 60 * ((rgb.r - rgb.g) / delta + 4)
            }
        self.init(hue: hue, saturation: delta / maxC)
    }
}

/// Conversions between the wheel, CIE 1931 xy, and display colors. sRGB primaries, D65 white.
public enum ColorMath {
    /// Hue gamut C, which the LCA bulbs use.
    public static let gamut = (
        red: (x: 0.6915, y: 0.3083),
        green: (x: 0.17, y: 0.7),
        blue: (x: 0.1532, y: 0.0475)
    )

    public static func xy(_ point: HueSaturation) -> (x: Double, y: Double) {
        let rgb = point.rgb
        let (r, g, b) = (linear(rgb.r), linear(rgb.g), linear(rgb.b))
        let tristimulusX = 0.4124 * r + 0.3576 * g + 0.1805 * b
        let tristimulusY = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let tristimulusZ = 0.0193 * r + 0.1192 * g + 0.9505 * b
        let sum = tristimulusX + tristimulusY + tristimulusZ
        return clampedToGamut(x: tristimulusX / sum, y: tristimulusY / sum)
    }

    public static func hueSaturation(x: Double, y: Double) -> HueSaturation {
        HueSaturation(rgb(x: x, y: y))
    }

    /// The brightest display color with this chromaticity. Out-of-sRGB channels clip to 0.
    public static func rgb(x: Double, y: Double) -> RGB {
        let y = max(y, 1e-6)
        let tristimulusX = x / y
        let tristimulusZ = (1 - x - y) / y
        let r = max(0, 3.2406 * tristimulusX - 1.5372 - 0.4986 * tristimulusZ)
        let g = max(0, -0.9689 * tristimulusX + 1.8758 + 0.0415 * tristimulusZ)
        let b = max(0, 0.0557 * tristimulusX - 0.2040 + 1.0570 * tristimulusZ)
        let peak = max(r, g, b, 1e-6)
        return RGB(r: gamma(r / peak), g: gamma(g / peak), b: gamma(b / peak))
    }

    /// Tanner Helland's blackbody fit, good from 1000K to 40000K.
    public static func rgb(kelvin: Int) -> RGB {
        let t = Double(kelvin) / 100
        let r, g, b: Double
        if t <= 66 {
            r = 255
            g = 99.4708025861 * log(t) - 161.1195681661
            b = t <= 19 ? 0 : 138.5177312231 * log(t - 10) - 305.0447927307
        } else {
            r = 329.698727446 * pow(t - 60, -0.1332047592)
            g = 288.1221695283 * pow(t - 60, -0.0755148492)
            b = 255
        }
        let unit = { (v: Double) in min(max(v, 0), 255) / 255 }
        return RGB(r: unit(r), g: unit(g), b: unit(b))
    }

    /// A point inside the gamut triangle is returned unchanged; one outside moves to the nearest point on its edge.
    public static func clampedToGamut(x: Double, y: Double) -> (x: Double, y: Double) {
        let p = (x: x, y: y)
        let (r, g, b) = (gamut.red, gamut.green, gamut.blue)
        if isInside(p, r, g, b) { return p }
        let candidates = [closest(on: (r, g), to: p), closest(on: (g, b), to: p), closest(on: (b, r), to: p)]
        return candidates.min { distance($0, p) < distance($1, p) }!
    }

    private typealias Point = (x: Double, y: Double)

    private static func isInside(_ p: Point, _ a: Point, _ b: Point, _ c: Point) -> Bool {
        func side(_ p: Point, _ a: Point, _ b: Point) -> Double {
            (p.x - b.x) * (a.y - b.y) - (a.x - b.x) * (p.y - b.y)
        }
        let d1 = side(p, a, b), d2 = side(p, b, c), d3 = side(p, c, a)
        let negative = d1 < 0 || d2 < 0 || d3 < 0
        let positive = d1 > 0 || d2 > 0 || d3 > 0
        return !(negative && positive)
    }

    private static func closest(on edge: (Point, Point), to p: Point) -> Point {
        let (a, b) = edge
        let ab = (x: b.x - a.x, y: b.y - a.y)
        let t = min(max(((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / (ab.x * ab.x + ab.y * ab.y), 0), 1)
        return (a.x + t * ab.x, a.y + t * ab.y)
    }

    private static func distance(_ a: Point, _ b: Point) -> Double { hypot(a.x - b.x, a.y - b.y) }

    private static func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    private static func gamma(_ c: Double) -> Double {
        min(1, c <= 0.0031308 ? 12.92 * c : 1.055 * pow(c, 1 / 2.4) - 0.055)
    }
}

extension LightColor {
    /// A wheel point as the xy color the bulb takes.
    public static func color(_ point: HueSaturation) -> LightColor {
        let xy = ColorMath.xy(point)
        return .xy(x: xy.x, y: xy.y)
    }

    /// How the light looks on screen, at full brightness.
    public var rgb: RGB {
        switch self {
        case let .white(mireds): ColorMath.rgb(kelvin: mireds.kelvin)
        case let .xy(x, y): ColorMath.rgb(x: x, y: y)
        }
    }

    /// Where this color sits on the wheel. A white sits at its blackbody tint.
    public var hueSaturation: HueSaturation {
        switch self {
        case .white: HueSaturation(rgb)
        case let .xy(x, y): ColorMath.hueSaturation(x: x, y: y)
        }
    }
}
