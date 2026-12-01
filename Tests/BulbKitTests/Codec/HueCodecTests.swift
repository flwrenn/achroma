import Foundation
import Testing

@testable import BulbKit

/// Fixtures captured from the real LCA012 bulb, listed in docs/architecture.md.
struct HueCodecTests {
    @Test func decodesWhiteState() throws {
        let state = try HueCodec.decodeState(hex("01010102017d03022001"))
        #expect(state == LightState(isOn: true, brightness: Brightness(raw: 125)!, color: .white(Mireds(288)!)))
        #expect(Mireds(288)!.kelvin == 3472)
    }

    @Test func decodesXYState() throws {
        let state = try HueCodec.decodeState(hex("01010102017d0404a3ac3852"))
        #expect(state.isOn)
        #expect(state.brightness.raw == 125)
        #expect(state.effect == nil)
        try expectXY(state.color, 0.6744, 0.3212)
    }

    @Test func decodesRunningEffect() throws {
        let state = try HueCodec.decodeState(hex("0101010201440404427e3d6a060101080180"))
        #expect(state.isOn)
        #expect(state.brightness.raw == 68)
        #expect(state.effect == RunningEffect(effect: .candle, speed: 128))
        try expectXY(state.color, 0.4932, 0.4150)
    }

    @Test func effectIDZeroMeansNoEffect() throws {
        let state = try HueCodec.decodeState(hex("01010102017d03022001060100"))
        #expect(state.effect == nil)
    }

    @Test func encodesBrightnessWithTransition() {
        let patch = LightPatch(brightness: Brightness(raw: 48)!, transition: .seconds(1))
        #expect(HueCodec.encode(patch) == hex("02013005020a00"))
    }

    @Test func encodesEffectStartAndStop() {
        #expect(HueCodec.encode(LightPatch(effect: .start(.candle, speed: 128))) == hex("060101080180"))
        #expect(HueCodec.encode(LightPatch(effect: .stop)) == hex("060100"))
    }

    /// On the bulb, a stop sent with a color reverts to the effect's base color, and a color alone ends the effect.
    @Test func stopIsLeftOutOfAColorWrite() {
        #expect(HueCodec.encode(LightPatch(color: .white(Mireds(288)!), effect: .stop)) == hex("03022001"))
        #expect(HueCodec.encode(LightPatch(brightness: Brightness(raw: 48)!, effect: .stop)) == hex("020130060100"))
    }

    @Test func encodedColorDecodesBack() throws {
        let patch = LightPatch(isOn: true, brightness: Brightness(raw: 200)!, color: .xy(x: 0.675, y: 0.322))
        let state = try HueCodec.decodeState(HueCodec.encode(patch))
        #expect(state.brightness.raw == 200)
        try expectXY(state.color, 0.675, 0.322)
    }

    @Test func encodesAStateAsTheSnapshotTheBulbSends() throws {
        let white = LightState(isOn: true, brightness: Brightness(raw: 125)!, color: .white(Mireds(288)!))
        #expect(HueCodec.encode(white) == hex("01010102017d03022001"))

        let candle = hex("0101010201440404427e3d6a060101080180")
        #expect(HueCodec.encode(try HueCodec.decodeState(candle)) == candle)

        let off = LightState(isOn: false, brightness: Brightness(raw: 64)!, color: .xy(x: 0.2, y: 0.3))
        let decoded = try HueCodec.decodeState(HueCodec.encode(off))
        #expect(!decoded.isOn)
        #expect(decoded.brightness.raw == 64)
        #expect(decoded.effect == nil)
        try expectXY(decoded.color, 0.2, 0.3)
    }

    @Test func decodesEveryFieldTheEncoderWrites() throws {
        let patch = LightPatch(
            isOn: false, brightness: Brightness(raw: 48)!, color: .white(Mireds(250)!), transition: .milliseconds(400))
        #expect(try HueCodec.decodePatch(HueCodec.encode(patch)) == patch)

        let start = LightPatch(effect: .start(.prism, speed: 200))
        #expect(try HueCodec.decodePatch(HueCodec.encode(start)) == start)
        #expect(try HueCodec.decodePatch(hex("060100")) == LightPatch(effect: .stop))
        #expect(try HueCodec.decodePatch(Data()) == LightPatch())
    }

    @Test func skipsUnknownTags() throws {
        // tag 0x42 with 3 bytes of payload, then tag 7 with 1 byte, wrapped around a known state
        let state = try HueCodec.decodeState(hex("4203aabbcc01010102017d0701ff03022001"))
        #expect(state == LightState(isOn: true, brightness: Brightness(raw: 125)!, color: .white(Mireds(288)!)))
    }

    @Test func truncatedInputThrows() {
        #expect(throws: HueCodec.DecodeError.self) { try HueCodec.decodeState(hex("01010102017d030220")) }
        #expect(throws: HueCodec.DecodeError.self) { try HueCodec.decodeState(hex("01010102017d03")) }
    }

    @Test func stateWithoutColorThrows() {
        #expect(throws: HueCodec.DecodeError.missingField("color")) { try HueCodec.decodeState(hex("01010102017d")) }
    }

    @Test func percentAndKelvinRoundTrip() {
        #expect(Brightness(percent: 49.2).raw == 125)
        #expect(Brightness(percent: 0).raw == 1)
        #expect(Brightness(percent: 100).raw == 254)
        #expect(Mireds(kelvin: 3472).value == 288)
        #expect(Mireds(kelvin: 6500).value == 154)
        #expect(Mireds(kelvin: 1000).value == 500)
    }

    @Test func mergedPatchKeepsLaterValuePerField() {
        let early = LightPatch(isOn: true, brightness: Brightness(raw: 10)!, color: .white(Mireds(300)!))
        let later = LightPatch(brightness: Brightness(raw: 20)!, effect: .stop)
        #expect(
            early.merged(with: later)
                == LightPatch(isOn: true, brightness: Brightness(raw: 20)!, color: .white(Mireds(300)!), effect: .stop))
    }
}

func hex(_ string: String) -> Data {
    var data = Data()
    var index = string.startIndex
    while index < string.endIndex {
        let next = string.index(index, offsetBy: 2)
        data.append(UInt8(string[index..<next], radix: 16)!)
        index = next
    }
    return data
}

func expectXY(_ color: LightColor, _ x: Double, _ y: Double, sourceLocation: SourceLocation = #_sourceLocation) throws {
    guard case let .xy(gotX, gotY) = color else {
        Issue.record("expected xy, got \(color)", sourceLocation: sourceLocation)
        return
    }
    #expect(abs(gotX - x) < 0.0001, sourceLocation: sourceLocation)
    #expect(abs(gotY - y) < 0.0001, sourceLocation: sourceLocation)
}
