import Foundation
import Testing

@testable import BulbKit

/// The app launched with a remembered bulb while Bluetooth had not powered on yet (permission still pending),
/// and the window said "Connecting…" forever: no connection had started, so no timeout could end it.
@MainActor
struct BluetoothStartupTests {
    let link = FakeLink()
    let bulb = BulbID(UUID())

    @Test func waitsForBluetoothBeforeConnecting() async {
        let store = LightStore(link: link, defaults: nil)
        store.add(bulb)

        #expect(link.connects.isEmpty, "asked the link to connect before Bluetooth was on")
        #expect(store.lights[0].connection == .waitingForBluetooth, "shows Connecting… while Bluetooth is not ready")

        link.send(.bluetooth(.on))
        await eventually { link.connects == [bulb] }
        #expect(store.lights[0].connection == .connecting)
    }

    @Test func saysItIsWaitingForPermissionThenConnects() async {
        let store = LightStore(link: link, defaults: nil)
        store.add(bulb)
        link.send(.bluetooth(.pending(awaitingPermission: true)))
        await eventually { store.bluetooth == .pending(awaitingPermission: true) }
        #expect(store.lights[0].connection == .waitingForBluetooth)
        #expect(link.connects.isEmpty)

        link.send(.bluetooth(.on))
        await eventually { store.lights[0].connection == .connecting }
        #expect(link.connects == [bulb])
    }

    @Test func bluetoothResettingMidSessionWaitsAgain() async {
        let store = LightStore(link: link, defaults: nil)
        link.send(.bluetooth(.on))
        await eventually { store.bluetooth == .on }
        store.add(bulb)
        #expect(link.connects == [bulb])
        link.send(.connected(bulb))
        await eventually { store.lights[0].connection == .connected }

        link.send(.disconnected(bulb, .unreachable))
        link.send(.bluetooth(.pending(awaitingPermission: false)))
        await eventually { store.lights[0].connection == .waitingForBluetooth }
        #expect(store.bluetooth == .pending(awaitingPermission: false))

        link.send(.bluetooth(.on))
        await eventually { link.connects == [bulb, bulb] }
    }

    /// A login start: nothing is on screen, so the light stands by until the panel or the window opens, even when
    /// the scan that runs until the idle release sees its bulb.
    @Test func aLightStandingByAtLaunchIsNotConnectedOnSight() async {
        let store = LightStore(link: link, defaults: nil)
        store.add(bulb)
        store.setInUse(false)
        link.send(.bluetooth(.on))
        await eventually { store.lights[0].connection == .idle }

        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { !store.discovered.isEmpty }
        #expect(link.connects.isEmpty)
    }
}
