import Foundation

/// The bulb's raw brightness scale, 1...254. Percent conversion lives here only.
public struct Brightness: Hashable, Sendable, Comparable {
    public static let range: ClosedRange<UInt8> = 1...254
    public let raw: UInt8

    public init?(raw: UInt8) {
        guard Self.range.contains(raw) else { return nil }
        self.raw = raw
    }

    public init(clamping raw: Int) {
        self.raw = UInt8(min(max(raw, Int(Self.range.lowerBound)), Int(Self.range.upperBound)))
    }

    /// Accepts fractions so a value printed with one decimal maps back to the same raw step.
    public init(percent: Double) {
        self.init(clamping: Int((percent / 100 * Double(Self.range.upperBound)).rounded()))
    }

    public var percent: Double { Double(raw) / Double(Self.range.upperBound) * 100 }

    public static func < (a: Brightness, b: Brightness) -> Bool { a.raw < b.raw }
}

/// Color temperature in mireds, 153...500. Kelvin conversion lives here only.
public struct Mireds: Hashable, Sendable {
    public static let range: ClosedRange<UInt16> = 153...500
    public let value: UInt16

    public init?(_ value: UInt16) {
        guard Self.range.contains(value) else { return nil }
        self.value = value
    }

    public init(clamping value: Int) {
        self.value = UInt16(min(max(value, Int(Self.range.lowerBound)), Int(Self.range.upperBound)))
    }

    public init(kelvin: Int) {
        self.init(clamping: Int((1_000_000 / Double(max(kelvin, 1))).rounded()))
    }

    public var kelvin: Int { Int((1_000_000 / Double(value)).rounded()) }
}

public enum LightColor: Hashable, Sendable, Codable {
    case white(Mireds)
    /// CIE 1931 chromaticity, each 0...1.
    case xy(x: Double, y: Double)
}

public enum Effect: UInt8, CaseIterable, Sendable, Codable {
    case candle = 1, fireplace = 2, prism = 3, sunrise = 9, sparkle = 10, opal = 11,
        glisten = 12, sunset = 13, underwater = 14, cosmos = 15, sunbeam = 16, enchant = 17

    public static let defaultSpeed: UInt8 = 128
}

public struct RunningEffect: Hashable, Sendable, Codable {
    public var effect: Effect
    public var speed: UInt8

    public init(effect: Effect, speed: UInt8 = Effect.defaultSpeed) {
        self.effect = effect
        self.speed = speed
    }
}

public struct LightState: Hashable, Sendable, Codable {
    public var isOn: Bool
    public var brightness: Brightness
    public var color: LightColor
    /// nil means no effect is running.
    public var effect: RunningEffect?

    public init(isOn: Bool, brightness: Brightness, color: LightColor, effect: RunningEffect? = nil) {
        self.isOn = isOn
        self.brightness = brightness
        self.color = color
        self.effect = effect
    }
}

public enum EffectChange: Hashable, Sendable, Codable {
    case start(Effect, speed: UInt8)
    case stop

    public var running: RunningEffect? {
        switch self {
        case let .start(effect, speed): RunningEffect(effect: effect, speed: speed)
        case .stop: nil
        }
    }
}

/// A partial change. Every field is optional; merging two patches keeps the later value per field.
public struct LightPatch: Hashable, Sendable {
    public var isOn: Bool?
    public var brightness: Brightness?
    public var color: LightColor?
    public var effect: EffectChange?
    public var transition: Duration?

    public init(
        isOn: Bool? = nil,
        brightness: Brightness? = nil,
        color: LightColor? = nil,
        effect: EffectChange? = nil,
        transition: Duration? = nil
    ) {
        self.isOn = isOn
        self.brightness = brightness
        self.color = color
        self.effect = effect
        self.transition = transition
    }

    public func merged(with later: LightPatch) -> LightPatch {
        LightPatch(
            isOn: later.isOn ?? isOn,
            brightness: later.brightness ?? brightness,
            color: later.color ?? color,
            effect: later.effect ?? effect,
            transition: later.transition ?? transition
        )
    }

    public var isEmpty: Bool { self == LightPatch() }
}

extension Brightness: Codable {
    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(UInt8.self)
        guard let value = Brightness(raw: raw) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "brightness \(raw) outside \(Self.range)"))
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(raw)
    }
}

extension Mireds: Codable {
    public init(from decoder: any Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(UInt16.self)
        guard let value = Mireds(raw) else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "mireds \(raw) outside \(Self.range)"))
        }
        self = value
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(value)
    }
}
