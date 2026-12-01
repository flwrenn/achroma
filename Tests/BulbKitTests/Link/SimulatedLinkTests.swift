import Foundation
import Testing

@testable import BulbKit

/// A store on simulated bulbs: two it remembers, one more that is only nearby.
@MainActor
struct SimulatedLinkTests {
    let desk = SimulatedLink.Bulb(
        name: "Desk lamp", state: LightState(isOn: true, brightness: Brightness(raw: 125)!, color: .white(Mireds(288)!))
    )
    let shelf = SimulatedLink.Bulb(
        name: "Shelf",
        state: LightState(
            isOn: false, brightness: Brightness(raw: 60)!, color: .xy(x: 0.2, y: 0.1),
            effect: RunningEffect(effect: .candle)))
    let floor = SimulatedLink.Bulb(
        name: "Floor lamp",
        state: LightState(isOn: true, brightness: Brightness(raw: 200)!, color: .white(Mireds(400)!)), rssi: -70)
    let link: SimulatedLink
    let store: LightStore
    let first: Light
    let second: Light

    init() async {
        let link = SimulatedLink(bulbs: [desk, shelf, floor], connectDelay: .zero, sleep: { _ in })
        let store = LightStore(link: link, defaults: nil)
        await eventually { store.bluetooth == .on && store.discovered.count == 3 }
        let (first, second) = (store.add(desk.id), store.add(shelf.id))
        await eventually { first.reported != nil && second.reported != nil }
        self.link = link
        self.store = store
        self.first = first
        self.second = second
    }

    @Test func rememberedBulbsConnectWithTheirNamesAndStartingStates() {
        #expect(store.lights.map(\.name) == ["Desk lamp", "Shelf"])
        #expect(store.lights.map(\.connection) == [.connected, .connected])
        #expect(first.reported == desk.state)
        #expect(second.reported?.isOn == false)
        #expect(second.reported?.effect == RunningEffect(effect: .candle))
    }

    @Test func aBulbThatIsNotALightIsListedNearbyUntilItIsAdded() async {
        #expect(store.nearby.map(\.name) == ["Floor lamp"])
        #expect(store.nearby.first?.rssi == -70)

        let third = store.add(floor.id)
        await eventually { third.reported != nil }
        #expect(store.nearby.isEmpty)
        #expect(third.reported == floor.state)
    }

    @Test func aWriteToOneLightChangesOnlyThatBulb() async {
        second.setBrightness(Brightness(raw: 48)!)
        await eventually { second.reported?.brightness.raw == 48 }
        #expect(second.isSettled, "the bulb's report did not confirm the write")
        #expect(first.reported == desk.state)
        #expect(link.bulbs.map(\.state.brightness.raw) == [125, 48, 200])
    }

    @Test func aWriteToAllLightsReachesEveryBulb() async throws {
        let all = try #require(store.target(for: .all))
        all.setPower(false)
        await eventually { all.isSettled }
        #expect(store.lights.map { $0.reported?.isOn } == [false, false])
        #expect(link.bulbs.map(\.state.isOn) == [false, false, true])
    }

    @Test func aColorWriteEndsTheRunningEffectAndAnEffectStartsAndStops() async {
        second.setBrightness(Brightness(raw: 48)!)
        await eventually { second.reported?.brightness.raw == 48 }
        #expect(second.reported?.effect == RunningEffect(effect: .candle), "a brightness write ended the effect")

        second.setColor(.white(Mireds(250)!))
        await eventually { second.reported?.color == .white(Mireds(250)!) }
        #expect(second.reported?.effect == nil)

        second.startEffect(.prism, speed: 200)
        await eventually { second.reported?.effect == RunningEffect(effect: .prism, speed: 200) }
        second.stopEffect()
        await eventually { second.reported?.effect == nil }
    }

    @Test func aDisconnectedBulbTakesNoWriteUntilItReconnects() async {
        store.forget(shelf.id)
        await #expect(throws: LinkError.unreachable) { try await link.write(hex("010101"), to: shelf.id) }
        await #expect(throws: LinkError.unreachable) { try await link.readState(of: shelf.id) }
        #expect(link.bulbs[1].state.isOn == false)

        let again = store.add(shelf.id)
        await eventually { again.connection == .connected }
        again.setPower(true)
        await eventually { link.bulbs[1].state.isOn }
    }

    @Test func aBulbThatIsNotInRangeIsUnreachable() async {
        let gone = store.add(BulbID(UUID()))
        await eventually { gone.connection == .unreachable }
        #expect(first.connection == .connected)
    }
}
