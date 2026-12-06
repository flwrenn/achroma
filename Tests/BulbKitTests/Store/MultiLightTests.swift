import Foundation
import Testing

@testable import BulbKit

/// Two remembered lights, both connected and reporting on at brightness 125, white 288 mireds.
@MainActor
struct TwoLightsTests {
    let a = BulbID(UUID())
    let b = BulbID(UUID())
    let link = FakeLink()
    let sleeper = ManualSleeper()
    let store: LightStore
    let first: Light
    let second: Light

    init() async {
        let sleeper = sleeper
        let store = LightStore(link: link, defaults: nil, sleep: { await sleeper.sleep($0) })
        link.send(.bluetooth(.on))
        await eventually { store.bluetooth == .on }
        let (first, second) = (store.add(a), store.add(b))
        link.send(.connected(a))
        link.send(.connected(b))
        await eventually { first.reported != nil && second.reported != nil }
        self.store = store
        self.first = first
        self.second = second
    }

    /// The bulb notifies a white state, and the test waits until its light has it.
    func report(_ light: Light, on: Bool = true, brightness: UInt8 = 125) async {
        link.send(.state(light.id, Data([1, 1, on ? 1 : 0, 2, 1, brightness, 3, 2, 0x20, 0x01])))
        await eventually { light.reported?.isOn == on && light.reported?.brightness.raw == brightness }
    }

    func settle() async {
        for _ in 0..<50 { await Task.yield() }
    }

    var all: LightTarget {
        get throws { try #require(store.target(for: .all)) }
    }

    // MARK: Each light on its own

    @Test func aLightThatAlreadyNeededPairingDoesNotStopChecksForTheOthers() async {
        link.send(.disconnected(b, .notPaired))
        await eventually { second.connection == .needsPairing }
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: LightStore.defaultIdleDisconnectDelay) }
        sleeper.fire(LightStore.defaultIdleDisconnectDelay)
        await eventually { first.connection == .idle }

        store.checkReleasedLights()
        #expect(first.connection == .connecting, "a light unpaired before the release stopped every check")
    }

    @Test func aLightWithNoStateYetIsCheckedAtTheRelease() async {
        let link = FakeLink()
        let sleeper = sleeper
        let store = LightStore(link: link, defaults: nil, sleep: { await sleeper.sleep($0) })
        // A login start: nothing on screen, so the lights stand by when Bluetooth comes on.
        store.setInUse(false)
        let light = store.add(a)
        link.send(.bluetooth(.on))
        await eventually { light.connection == .idle }
        await eventually { sleeper.isWaiting(for: LightStore.defaultIdleDisconnectDelay) }
        sleeper.fire(LightStore.defaultIdleDisconnectDelay)
        await eventually { light.connection == .connecting }
        #expect(link.connects == [a], "the menu bar showed off for the first five minutes after login")
    }

    @Test func aLightKnownToNeedPairingIsNotCheckedAfterTheReleaseClearsIt() async {
        link.readFailure = .notPaired
        second.retry()
        link.send(.disconnected(b, nil))
        link.send(.connected(b))
        await eventually { second.connection == .needsPairing }
        link.readFailure = nil
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: LightStore.defaultIdleDisconnectDelay) }
        sleeper.fire(LightStore.defaultIdleDisconnectDelay)
        await eventually { first.connection == .idle }
        link.send(.disconnected(b, nil))
        await eventually { second.connection == .idle }

        let connectsToB = link.connects.count { $0 == b }
        store.checkReleasedLights()
        #expect(link.connects.count { $0 == b } == connectsToB, "the check raised the pairing prompt again")
        #expect(first.connection == .connecting)
    }

    @Test func bothLightsConnectAndAnIntentToOneWritesOnlyToThatBulb() async {
        #expect(link.connects == [a, b])
        #expect(first.connection == .connected)
        #expect(second.connection == .connected)

        second.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        await settle()
        #expect(link.writes(to: b) == [hex("020130")])
        #expect(link.writes(to: a).isEmpty)
        #expect(first.isSettled)
    }

    @Test func eachLightCoalescesItsOwnQueueWhileBothHaveAWriteInFlight() async {
        first.setBrightness(Brightness(raw: 10)!)
        second.setBrightness(Brightness(raw: 20)!)
        await eventually { link.writesWaiting(to: a) == 1 && link.writesWaiting(to: b) == 1 }

        for raw: UInt8 in [30, 40] { first.setBrightness(Brightness(raw: raw)!) }
        second.setBrightness(Brightness(raw: 50)!)
        second.setColor(.white(Mireds(250)!))
        #expect(link.writes.count == 2)

        link.completeWrite(to: b)
        await eventually { link.writes(to: b).count == 2 }
        // brightness 50 (0x32), white 250 mireds (0x00fa)
        #expect(link.writes(to: b) == [hex("020114"), hex("0201320302fa00")])
        #expect(link.writes(to: a) == [hex("02010a")], "one light's acknowledgement flushed the other's queue")

        link.completeWrite(to: a)
        await eventually { link.writes(to: a).count == 2 }
        #expect(link.writes(to: a).last == hex("020128"))
    }

    @Test func aStateNotificationForOneBulbChangesOnlyThatLight() async {
        await report(second, brightness: 0x30)
        #expect(second.displayed?.brightness.raw == 0x30)
        #expect(first.reported?.brightness.raw == 125)
    }

    @Test func aDropOfOneLightLeavesTheOtherConnectedWithItsQueuedIntents() async {
        for light in [first, second] { light.setBrightness(Brightness(raw: 48)!) }
        await eventually { link.writesWaiting == 2 }
        for light in [first, second] { light.setBrightness(Brightness(raw: 93)!) }

        link.drop(a, .unreachable)
        await eventually { first.connection == .connecting }
        #expect(second.connection == .connected)
        #expect(link.writesWaiting(to: b) == 1, "the other light's write in flight was failed with the drop")
        #expect(link.connects == [a, b, a])

        link.completeWrite(to: b)
        await eventually { link.writes(to: b).count == 2 }
        #expect(link.writes(to: b).last == hex("02015d"))

        link.send(.connected(a))
        await eventually { link.writes(to: a).count == 2 }
        #expect(link.writes(to: a).last == hex("02015d"))
    }

    @Test func aWriteRefusedForPairingAsksOnlyThatLightToPair() async {
        second.setPower(false)
        await eventually { link.writesWaiting(to: b) == 1 }
        link.completeWrite(to: b, throwing: .notPaired)
        await eventually { second.connection == .needsPairing }
        #expect(first.connection == .connected)
        #expect(first.lastWriteError == nil)
    }

    // MARK: What the lights share

    @Test func idleReleaseDisconnectsEveryLightAndStopsScanningUntilReopeningReconnectsThem() async {
        store.setDiscovering(true)
        #expect(link.scanning)
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        #expect(link.disconnects.isEmpty)

        sleeper.fire(.seconds(30))
        await eventually { link.disconnects.count == 2 }
        #expect(Set(link.disconnects) == [a, b])
        #expect(!link.scanning, "an idle app kept scanning for bulbs")
        #expect(first.connection == .idle)
        #expect(second.connection == .idle)
        link.send(.disconnected(a, nil))
        link.send(.disconnected(b, nil))
        await settle()

        store.setInUse(true)
        #expect(link.connects == [a, b, a, b])
        #expect(first.connection == .connecting)
        #expect(second.connection == .connecting)
        #expect(link.scanning)
    }

    @Test func scanningStopsOnceEveryLightIsConnectedAndResumesWhenOneDrops() async {
        #expect(!link.scanning, "kept scanning with every light connected")

        link.drop(a, .unreachable)
        await eventually { first.connection == .unreachable }
        #expect(second.connection == .connected)
        #expect(link.scanning)

        first.retry()
        link.send(.connected(a))
        await eventually { first.connection == .connected }
        #expect(!link.scanning)
    }

    @Test func scanningRunsWhileDiscoveringEvenWithEveryLightConnected() {
        store.setDiscovering(true)
        #expect(link.scanning)
        store.setDiscovering(false)
        #expect(!link.scanning)
    }

    @Test func bluetoothTurningOffSendsEveryLightToWaitingAndOnAgainReconnectsAll() async {
        link.drop(a, .unreachable)
        link.drop(b, .unreachable)
        link.send(.bluetooth(.off))
        await eventually { store.bluetooth == .off }
        #expect(first.connection == .waitingForBluetooth)
        #expect(second.connection == .waitingForBluetooth)
        #expect(link.connects == [a, b])

        link.send(.bluetooth(.on))
        await eventually { store.bluetooth == .on }
        #expect(link.connects == [a, b, a, b])
        #expect(first.connection == .connecting)
        #expect(second.connection == .connecting)
    }

    @Test func aNearbyBulbStopsBeingListedOnceItIsAdded() async {
        let third = BulbID(UUID())
        link.send(.discovered(a, name: "Desk lamp", rssi: -50))
        link.send(.discovered(third, name: "Bedside", rssi: -70))
        await eventually { store.discovered.count == 2 }
        #expect(store.nearby.map(\.id) == [third])
        #expect(first.name == "Desk lamp")

        store.add(third)
        #expect(store.nearby.isEmpty)
        #expect(store.lights.last?.name == "Bedside")
    }

    // MARK: Selection

    @Test func addSelectsTheNewLight() {
        #expect(store.selection == .light(b))
        #expect(store.target?.lights.map(\.id) == [b])
    }

    @Test func addingABulbTwiceChangesNothing() {
        #expect(store.add(a) === first)
        #expect(store.lights.map(\.id) == [a, b])
        #expect(store.selection == .light(b))
        #expect(link.connects == [a, b])
    }

    @Test func selectingABulbThatIsNotALightIsIgnored() {
        store.select(.light(BulbID(UUID())))
        #expect(store.selection == .light(b))
    }

    @Test func forgetDisconnectsThatBulbRemovesItAndMovesTheSelection() {
        store.forget(b)
        #expect(link.disconnects == [b])
        #expect(store.lights.map(\.id) == [a])
        #expect(store.selection == .light(a))
    }

    @Test func forgettingALightThatIsNotSelectedKeepsTheSelection() {
        store.forget(a)
        #expect(link.disconnects == [a])
        #expect(store.selection == .light(b))
    }

    @Test func forgettingDownToOneLightTurnsAllLightsIntoThatLight() {
        store.select(.all)
        store.forget(a)
        #expect(store.selection == .light(b))
    }

    @Test func forgettingTheLastLightLeavesNoTarget() {
        store.forget(a)
        store.forget(b)
        #expect(store.lights.isEmpty)
        #expect(store.selection == nil)
        #expect(store.target == nil)
        #expect(link.scanning, "nothing looks for a bulb to add")
    }

    @Test func aForgottenLightNoLongerReachesItsBulb() async {
        link.drop(b, .unreachable)
        await eventually { second.connection == .unreachable }
        store.forget(b)

        second.setBrightness(Brightness(raw: 48)!)
        second.retry()
        link.send(.connected(b))
        await settle()
        #expect(link.connects == [a, b], "a forgotten light reconnected its bulb")
        #expect(link.writes.isEmpty)
    }

    // MARK: All lights as one target

    @Test func powerReachesEveryMember() async throws {
        await report(second, on: false)
        try all.setPower(true)
        await eventually { link.writesWaiting == 2 }
        #expect(link.writes(to: a) == [hex("010101")])
        #expect(link.writes(to: b) == [hex("010101")])
    }

    @Test func brightnessReachesOnlyTheMembersThatAreOn() async throws {
        await report(second, on: false)
        try all.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        await settle()
        #expect(link.writes(to: a) == [hex("020130")])
        #expect(link.writes(to: b).isEmpty, "a light that is off was given the new brightness")
    }

    @Test func brightnessReachesEveryMemberWhenNoneIsOn() async throws {
        await report(first, on: false)
        await report(second, on: false)
        try all.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 2 }
        #expect(link.writes(to: a) == [hex("020130")])
        #expect(link.writes(to: b) == [hex("020130")])
    }

    @Test func retryingTheUnreachableLeavesALightThatNeedsPairingAlone() async throws {
        link.drop(a, .unreachable)
        link.send(.disconnected(b, .notPaired))
        await eventually { first.connection == .unreachable && second.connection == .needsPairing }
        let (connects, disconnects) = (link.connects, link.disconnects)

        try all.retryUnreachable()
        #expect(first.connection == .connecting)
        #expect(second.connection == .needsPairing)
        #expect(link.connects == connects + [a])
        #expect(link.disconnects == disconnects, "retrying dropped the unpaired light's link to ask for pairing again")
    }

    @Test func togglingAllLightsSwitchesThemOffWhenAnyIsOnAndOnWhenNoneIs() async throws {
        await report(second, on: false)
        try all.togglePower()
        await eventually { link.writesWaiting == 2 }
        #expect(link.writes(to: a) == [hex("010100")])
        #expect(link.writes(to: b) == [hex("010100")])
        link.completeWrite(to: a)
        link.completeWrite(to: b)
        await report(first, on: false)

        try all.togglePower()
        await eventually { link.writesWaiting == 2 }
        #expect(link.writes(to: a).last == hex("010101"))
        #expect(link.writes(to: b).last == hex("010101"))
    }

    @Test func aMemberTurnedOnBeforeItsFirstStateGetsTheBrightnessToo() async throws {
        let c = BulbID(UUID())
        store.add(c)
        await report(first, on: false)
        await report(second, on: false)
        try all.setPower(true)
        try all.setBrightness(Brightness(raw: 48)!)
        link.send(.connected(c))
        await eventually { !link.writes(to: c).isEmpty }
        #expect(link.writes(to: c) == [hex("010101020130")])
    }

    @Test func colorAndEffectsReachOnlyTheMembersThatAreOn() async throws {
        await report(second, on: false)
        try all.setColor(.white(Mireds(250)!))
        await eventually { link.writesWaiting == 1 }
        link.completeWrite(to: a)
        try all.startEffect(.candle, speed: 128)
        await eventually { link.writes.count == 2 }
        link.completeWrite(to: a)
        try all.stopEffect()
        await eventually { link.writes.count == 3 }
        await settle()
        #expect(link.writes(to: a) == [hex("0302fa00"), hex("060101080180"), hex("060100")])
        #expect(link.writes(to: b).isEmpty)
    }

    @Test func aSceneReachesEveryMember() async throws {
        await report(second, on: false)
        let scene = LightScene(
            name: "Cool", patch: ScenePatch(brightness: Brightness(raw: 254)!, look: .color(.white(Mireds(250)!))))
        try all.apply(scene)
        await eventually { link.writesWaiting == 2 }
        // on, brightness 254 (0xfe), white 250 mireds (0x00fa)
        #expect(link.writes(to: a) == [hex("0101010201fe0302fa00")])
        #expect(link.writes(to: b) == [hex("0101010201fe0302fa00")])
    }

    @Test func retryReachesEveryMemberThatDropped() async throws {
        link.drop(a, .unreachable)
        await eventually { first.connection == .unreachable }
        try all.retry()
        #expect(link.connects == [a, b, a])
        #expect(second.connection == .connected)
    }

    @Test func allLightsShowOnWhenAnyMemberIsOnAtTheMeanBrightnessOfThoseOn() async throws {
        await report(first, brightness: 100)
        await report(second, brightness: 200)
        #expect(try all.displayed?.isOn == true)
        #expect(try all.displayed?.brightness.raw == 150)

        await report(second, on: false, brightness: 200)
        #expect(try all.displayed?.isOn == true)
        #expect(try all.displayed?.brightness.raw == 100)

        await report(first, on: false, brightness: 100)
        #expect(try all.displayed?.isOn == false)
        #expect(try all.displayed?.brightness.raw == 150)
    }

    @Test func allLightsShowTheColorAndEffectOfTheFirstMemberThatIsOn() async throws {
        // The second light: on, brightness 68, a color, candle running.
        let candle = hex("0101010201440404427e3d6a060101080180")
        await report(first, on: false)
        link.send(.state(b, candle))
        await eventually { second.reported?.effect != nil }
        #expect(try all.displayed?.color == second.reported?.color)
        #expect(try all.displayed?.effect == RunningEffect(effect: .candle, speed: 128))

        // Both on now, the first one plain white.
        await report(first)
        #expect(try all.displayed?.color == .white(Mireds(288)!))
        #expect(try all.displayed?.effect == nil)

        link.send(.state(a, candle))
        await eventually { first.reported?.effect != nil }
        #expect(try all.displayed?.effect == RunningEffect(effect: .candle, speed: 128))

        // The first member still runs the effect, the other no longer does.
        await report(second)
        #expect(try all.displayed?.color == first.reported?.color)
        #expect(try all.displayed?.effect == nil, "showed an effect only some of the lights are running")
    }

    @Test func allLightsShowARequestedValueBeforeTheBulbsConfirmIt() async throws {
        try all.setBrightness(Brightness(raw: 48)!)
        #expect(try all.displayed?.brightness.raw == 48)
        #expect(try !all.isSettled)
    }

    @Test func allLightsHaveNoStateUntilAMemberReportsOne() async throws {
        let link = FakeLink()
        let store = LightStore(link: link, defaults: nil)
        store.add(a)
        store.add(b)
        let all = try #require(store.target(for: .all))
        #expect(all.displayed == nil)

        link.send(.state(b, Data([1, 1, 1, 2, 1, 80, 3, 2, 0x20, 0x01])))
        await eventually { all.displayed != nil }
        #expect(all.displayed?.brightness.raw == 80)
    }

    @Test func aOneMemberTargetBehavesAsTheLightItself() async throws {
        store.select(.light(a))
        let target = try #require(store.target)
        await report(first, on: false, brightness: 60)
        #expect(target.displayed == first.displayed)

        target.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        await settle()
        #expect(link.writes(to: a) == [hex("020130")])
        #expect(link.writes(to: b).isEmpty)
        #expect(target.displayed == first.displayed)
        #expect(!target.isSettled)

        // The bulb acknowledges the write, then reports the value.
        link.completeWrite(to: a)
        await eventually { sleeper.isWaiting(for: .seconds(2)) }
        await report(first, on: false, brightness: 48)
        #expect(target.isSettled)
    }
}

@MainActor
struct LightSelectionTests {
    let a = BulbID(UUID())
    let b = BulbID(UUID())
    let link = FakeLink()

    @Test func allLightsIsRejectedWithOneLightAndAcceptedWithTwo() {
        let store = LightStore(link: link, defaults: nil)
        #expect(store.selection == nil)
        #expect(store.target == nil)

        store.add(a)
        store.select(.all)
        #expect(store.selection == .light(a))

        store.add(b)
        store.select(.all)
        #expect(store.selection == .all)
        #expect(store.target?.lights.map(\.id) == [a, b])
    }

    @Test func scansWithNoLightsAndUntilEveryLightIsConnected() async {
        let store = LightStore(link: link, defaults: nil)
        #expect(link.scanning)
        link.send(.bluetooth(.on))
        await eventually { store.bluetooth == .on }

        store.add(a)
        store.add(b)
        link.send(.connected(a))
        await eventually { store.lights[0].connection == .connected }
        #expect(link.scanning, "stopped scanning with a light still not connected")

        link.send(.connected(b))
        await eventually { store.lights[1].connection == .connected }
        #expect(!link.scanning)
    }
}

@MainActor
struct LightMemoryTests {
    let a = BulbID(UUID())
    let b = BulbID(UUID())

    /// A private defaults suite, removed when the test is done.
    func withDefaults(_ body: (UserDefaults) async throws -> Void) async rethrows {
        let suite = "LightMemoryTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        try await body(defaults)
    }

    @Test func addedLightsTheirNamesAndTheSelectionAreRestoredAtTheNextLaunch() async {
        await withDefaults { defaults in
            let link = FakeLink()
            let store = LightStore(link: link, defaults: defaults)
            link.send(.discovered(a, name: "Desk lamp", rssi: -50))
            await eventually { !store.discovered.isEmpty }
            store.add(a)
            #expect(store.selection == .light(a))
            store.add(b)
            #expect(store.selection == .light(b))
            link.send(.discovered(b, name: "Bedside", rssi: -60))
            await eventually { store.lights[1].name == "Bedside" }
            store.select(.all)

            let relaunched = LightStore(link: FakeLink(), defaults: defaults)
            #expect(relaunched.lights.map(\.id) == [a, b])
            #expect(relaunched.lights.map(\.name) == ["Desk lamp", "Bedside"])
            #expect(relaunched.selection == .all)
            #expect(relaunched.lights.map(\.connection) == [.waitingForBluetooth, .waitingForBluetooth])
        }
    }

    @Test func aNameLearnedLaterIsRestoredAtTheNextLaunch() async {
        await withDefaults { defaults in
            let link = FakeLink()
            let store = LightStore(link: link, defaults: defaults)
            store.add(a)
            link.send(.discovered(a, name: "Hue lamp", rssi: -60))
            await eventually { store.lights[0].name == "Hue lamp" }

            #expect(LightStore(link: FakeLink(), defaults: defaults).lights.first?.name == "Hue lamp")
        }
    }

    @Test func aSelectedLightIsRestoredAtTheNextLaunch() async {
        await withDefaults { defaults in
            let store = LightStore(link: FakeLink(), defaults: defaults)
            store.add(a)
            store.add(b)
            store.select(.light(a))

            #expect(LightStore(link: FakeLink(), defaults: defaults).selection == .light(a))
        }
    }

    @Test func aForgottenLightStaysForgottenAtTheNextLaunch() async {
        await withDefaults { defaults in
            let store = LightStore(link: FakeLink(), defaults: defaults)
            store.add(a)
            store.add(b)
            store.forget(b)

            let relaunched = LightStore(link: FakeLink(), defaults: defaults)
            #expect(relaunched.lights.map(\.id) == [a])
            #expect(relaunched.selection == .light(a))
        }
    }

    @Test func restoredLightsConnectOnceBluetoothIsOn() async {
        await withDefaults { defaults in
            let store = LightStore(link: FakeLink(), defaults: defaults)
            store.add(a)
            store.add(b)

            let link = FakeLink()
            let relaunched = LightStore(link: link, defaults: defaults)
            link.send(.bluetooth(.on))
            await eventually { relaunched.bluetooth == .on }
            #expect(link.connects == [a, b])
        }
    }

    @Test func theSingleLightAppsRememberedBulbBecomesTheFirstLightAndItsKeysStay() async {
        await withDefaults { defaults in
            defaults.set(a.uuid.uuidString, forKey: "rememberedBulb")
            defaults.set("Desk lamp", forKey: "rememberedBulbName")

            let store = LightStore(link: FakeLink(), defaults: defaults)
            #expect(store.lights.map(\.id) == [a])
            #expect(store.lights.first?.name == "Desk lamp")
            #expect(store.selection == .light(a))

            store.add(b)
            #expect(
                defaults.string(forKey: "rememberedBulb") == a.uuid.uuidString, "the single-light app lost its bulb")
            #expect(defaults.string(forKey: "rememberedBulbName") == "Desk lamp")
            #expect(LightStore(link: FakeLink(), defaults: defaults).lights.map(\.id) == [a, b])
        }
    }

    @Test func aForgottenLightDoesNotComeBackFromTheSingleLightAppsMemory() async {
        await withDefaults { defaults in
            defaults.set(a.uuid.uuidString, forKey: "rememberedBulb")

            LightStore(link: FakeLink(), defaults: defaults).forget(a)
            #expect(defaults.string(forKey: "rememberedBulb") == a.uuid.uuidString)
            #expect(LightStore(link: FakeLink(), defaults: defaults).lights.isEmpty)
        }
    }

    @Test func aStoreWithoutDefaultsRemembersNothing() {
        let store = LightStore(link: FakeLink(), defaults: nil)
        #expect(store.lights.isEmpty)
        #expect(store.selection == nil)
    }
}
