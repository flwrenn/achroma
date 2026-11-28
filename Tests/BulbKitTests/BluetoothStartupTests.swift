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
        store.choose(bulb)

        #expect(link.connects.isEmpty, "asked the link to connect before Bluetooth was on")
        #expect(store.connection != .connecting(bulb), "shows Connecting… while Bluetooth is not ready")

        link.send(.bluetooth(.on))
        await eventually { link.connects == [bulb] }
        #expect(store.connection == .connecting(bulb))
    }
}
