import Foundation

/// Pure encode and decode of characteristic 0007, a list of TLV records `[tag, length, value…]`.
/// Notifications on 0007 carry a full snapshot (measured: every fade step repeats on, brightness and color).
public enum HueCodec {
    public enum DecodeError: Error, Equatable {
        case truncated(offset: Int)
        case malformed(tag: UInt8)
        case missingField(String)
    }

    private enum Tag {
        static let on: UInt8 = 1
        static let brightness: UInt8 = 2
        static let mireds: UInt8 = 3
        static let xy: UInt8 = 4
        static let transition: UInt8 = 5
        static let effect: UInt8 = 6
        static let effectSpeed: UInt8 = 8
    }

    private static let xyScale = Double(UInt16.max)

    public static func decodeState(_ bytes: Data) throws -> LightState {
        var isOn: Bool?
        var brightness: Brightness?
        var color: LightColor?
        var effectID: UInt8?
        var speed: UInt8?

        for (tag, value) in try records(bytes) {
            func requireCount(_ count: Int) throws {
                guard value.count == count else { throw DecodeError.malformed(tag: tag) }
            }
            switch tag {
            case Tag.on:
                try requireCount(1)
                isOn = value[0] != 0
            case Tag.brightness:
                try requireCount(1)
                brightness = Brightness(clamping: Int(value[0]))
            case Tag.mireds:
                try requireCount(2)
                let mireds = uint16(value, 0)
                if mireds != .max { color = .white(Mireds(clamping: Int(mireds))) }
            case Tag.xy:
                try requireCount(4)
                color = .xy(x: Double(uint16(value, 0)) / xyScale, y: Double(uint16(value, 2)) / xyScale)
            case Tag.effect:
                try requireCount(1)
                effectID = value[0]
            case Tag.effectSpeed:
                try requireCount(1)
                speed = value[0]
            default:
                continue
            }
        }

        guard let isOn else { throw DecodeError.missingField("on") }
        guard let brightness else { throw DecodeError.missingField("brightness") }
        guard let color else { throw DecodeError.missingField("color") }
        let effect = effectID.flatMap(Effect.init(rawValue:)).map {
            RunningEffect(effect: $0, speed: speed ?? Effect.defaultSpeed)
        }
        return LightState(isOn: isOn, brightness: brightness, color: color, effect: effect)
    }

    public static func encode(_ patch: LightPatch) -> Data {
        var out = Data()
        func record(_ tag: UInt8, _ value: [UInt8]) {
            out.append(tag)
            out.append(UInt8(value.count))
            out.append(contentsOf: value)
        }
        if let isOn = patch.isOn { record(Tag.on, [isOn ? 1 : 0]) }
        if let brightness = patch.brightness { record(Tag.brightness, [brightness.raw]) }
        switch patch.color {
        case let .white(mireds): record(Tag.mireds, le(mireds.value))
        case let .xy(x, y): record(Tag.xy, le(scaled(x)) + le(scaled(y)))
        case nil: break
        }
        if let transition = patch.transition { record(Tag.transition, le(hundredMilliseconds(transition))) }
        switch patch.effect {
        case let .start(effect, speed):
            record(Tag.effect, [effect.rawValue])
            record(Tag.effectSpeed, [speed])
        case .stop where patch.color == nil:
            record(Tag.effect, [0])
        case .stop, nil:
            // A color write ends a running effect by itself. A stop record in the same write, in either
            // order, reverts to the effect's base color instead (measured on the LCA012).
            break
        }
        return out
    }

    private static func records(_ bytes: Data) throws -> [(UInt8, [UInt8])] {
        let bytes = [UInt8](bytes)
        var result: [(UInt8, [UInt8])] = []
        var index = 0
        while index < bytes.count {
            guard index + 1 < bytes.count else { throw DecodeError.truncated(offset: index) }
            let tag = bytes[index], length = Int(bytes[index + 1])
            let start = index + 2, end = start + length
            guard end <= bytes.count else { throw DecodeError.truncated(offset: index) }
            result.append((tag, Array(bytes[start..<end])))
            index = end
        }
        return result
    }

    private static func uint16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    private static func le(_ value: UInt16) -> [UInt8] {
        [UInt8(value & 0xFF), UInt8(value >> 8)]
    }

    private static func scaled(_ coordinate: Double) -> UInt16 {
        UInt16((min(max(coordinate, 0), 1) * xyScale).rounded())
    }

    private static func hundredMilliseconds(_ duration: Duration) -> UInt16 {
        let (seconds, attoseconds) = duration.components
        let units = (Double(seconds) * 10 + Double(attoseconds) / 1e17).rounded()
        return UInt16(min(max(units, 0), Double(UInt16.max)))
    }
}
