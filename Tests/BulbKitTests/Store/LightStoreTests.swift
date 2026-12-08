import Foundation
import Testing

@testable import BulbKit

@MainActor
final class FakeLink: BulbLink {
    let events: AsyncStream<LinkEvent>
    private let continuation: AsyncStream<LinkEvent>.Continuation
    var stateToRead = hex("01010102017d03022001")
    private var sent: [(bulb: BulbID, data: Data)] = []
    private(set) var connects: [BulbID] = []
    private(set) var disconnects: [BulbID] = []
    private(set) var scanning = false
    /// Each start of a scan. By CoreBluetooth's documented default a scan reports a bulb once.
    private(set) var scanStarts = 0
    private var writeWaiters: [(bulb: BulbID, continuation: CheckedContinuation<Void, any Error>)] = []
    private var ready: Set<BulbID> = []
    private var powered = false

    init() { (events, continuation) = AsyncStream.makeStream() }

    func start() {}
    func connect(_ bulb: BulbID) {
        connects.append(bulb)
        if !powered { send(.disconnected(bulb, .unreachable)) }
    }
    /// As `CoreBluetoothLink.end` does, a requested disconnect fails the reads still waiting.
    func disconnect(_ bulb: BulbID) {
        disconnects.append(bulb)
        for waiter in readWaiters where waiter.bulb == bulb { waiter.continuation.resume(returning: true) }
        readWaiters.removeAll { $0.bulb == bulb }
    }
    func setScanning(_ wanted: Bool) {
        if wanted, !scanning { scanStarts += 1 }
        scanning = wanted
    }
    var readFailure: LinkError?
    /// While true, reads wait for `answerReads()`.
    var holdReads = false
    /// Each resumes with whether the read failed.
    private var readWaiters: [(bulb: BulbID, continuation: CheckedContinuation<Bool, Never>)] = []
    func answerReads() {
        holdReads = false
        for waiter in readWaiters { waiter.continuation.resume(returning: false) }
        readWaiters = []
    }
    var readsWaiting: Int { readWaiters.count }
    func readState(of bulb: BulbID) async throws -> Data {
        if holdReads, await withCheckedContinuation({ readWaiters.append((bulb, $0)) }) { throw LinkError.unreachable }
        if let readFailure { throw readFailure }
        return stateToRead
    }

    func write(_ data: Data, to bulb: BulbID) async throws {
        guard ready.contains(bulb) else { throw LinkError.unreachable }
        sent.append((bulb, data))
        try await withCheckedThrowingContinuation { writeWaiters.append((bulb, $0)) }
    }

    /// Every write in the order it was sent, whichever bulb it went to.
    var writes: [Data] { sent.map(\.data) }
    func writes(to bulb: BulbID) -> [Data] { sent.filter { $0.bulb == bulb }.map(\.data) }

    var writesWaiting: Int { writeWaiters.count }
    func writesWaiting(to bulb: BulbID) -> Int { writeWaiters.count { $0.bulb == bulb } }

    /// Answers the oldest write still waiting, or the oldest one to `bulb`.
    func completeWrite(to bulb: BulbID? = nil, throwing error: LinkError? = nil) {
        guard let index = writeWaiters.firstIndex(where: { bulb == nil || $0.bulb == bulb }) else {
            Issue.record("no write is waiting")
            return
        }
        let waiter = writeWaiters.remove(at: index).continuation
        if let error { waiter.resume(throwing: error) } else { waiter.resume() }
    }

    func send(_ event: LinkEvent) {
        switch event {
        case let .bluetooth(availability): powered = availability == .on
        case let .connected(bulb): ready.insert(bulb)
        case let .disconnected(bulb, _): ready.remove(bulb)
        default: break
        }
        continuation.yield(event)
    }

    /// What `CoreBluetoothLink.end` does when a bulb's link dies: fails its write in flight as unreachable, then
    /// reports the drop with its reason.
    func drop(_ bulb: BulbID, _ error: LinkError) {
        ready.remove(bulb)
        while writesWaiting(to: bulb) > 0 { completeWrite(to: bulb, throwing: .unreachable) }
        send(.disconnected(bulb, error))
    }
}

/// Stands in for `Task.sleep` so tests decide when a timer fires.
@MainActor
final class ManualSleeper {
    private var waiting: [(duration: Duration, continuation: CheckedContinuation<Void, Never>)] = []

    func sleep(_ duration: Duration) async {
        await withCheckedContinuation { waiting.append((duration, $0)) }
    }

    func isWaiting(for duration: Duration) -> Bool { waiting.contains { $0.duration == duration } }

    func fire(_ duration: Duration) {
        let due = waiting.filter { $0.duration == duration }
        waiting.removeAll { $0.duration == duration }
        for entry in due { entry.continuation.resume() }
    }
}

@MainActor
func eventually(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async {
    for _ in 0..<1000 {
        if condition() { return }
        await Task.yield()
    }
    Issue.record("condition never became true", sourceLocation: sourceLocation)
}

@MainActor
struct LightStoreTests {
    let bulb = BulbID(UUID())
    let link = FakeLink()
    let sleeper = ManualSleeper()
    let store: LightStore
    let light: Light

    init() async {
        let sleeper = sleeper
        let store = LightStore(link: link, defaults: nil, sleep: { await sleeper.sleep($0) })
        link.send(.bluetooth(.on))
        await eventually { store.bluetooth == .on }
        let light = store.add(bulb)
        link.send(.connected(bulb))
        await eventually { light.reported != nil }
        self.store = store
        self.light = light
    }

    /// Brightness 125, white 288 mireds, as the fake link reads on connect.
    func notify(brightness: UInt8) {
        link.send(.state(bulb, Data([1, 1, 1, 2, 1, brightness, 3, 2, 0x20, 0x01])))
    }

    @Test func connectsAndReadsState() {
        #expect(link.connects == [bulb])
        #expect(light.connection == .connected)
        #expect(
            light.displayed == LightState(isOn: true, brightness: Brightness(raw: 125)!, color: .white(Mireds(288)!)))
    }

    @Test func intentsDuringAWriteCoalesceIntoOneFollowUp() async {
        light.setBrightness(Brightness(raw: 10)!)
        await eventually { link.writesWaiting == 1 }
        for raw: UInt8 in [20, 30, 35] { light.setBrightness(Brightness(raw: raw)!) }
        light.setColor(.white(Mireds(250)!))
        light.setBrightness(Brightness(raw: 40)!)
        #expect(link.writes == [hex("02010a")])

        link.completeWrite()
        await eventually { link.writesWaiting == 1 && link.writes.count == 2 }
        // brightness 40 (0x28), white 250 mireds (0x00fa)
        #expect(link.writes.last == hex("0201280302fa00"))

        link.completeWrite()
        await eventually { light.isSettled || sleeper.isWaiting(for: .seconds(2)) }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.writes.count == 2)
    }

    @Test func intermediateFadeNotificationDoesNotMoveDisplayed() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        link.completeWrite()
        notify(brightness: 0x4a)
        await eventually { light.reported?.brightness.raw == 0x4a }
        #expect(light.displayed?.brightness.raw == 48)

        notify(brightness: 0x30)
        await eventually { light.reported?.brightness.raw == 0x30 }
        #expect(light.isSettled)

        // The target is gone, so a change made elsewhere shows up immediately.
        notify(brightness: 0x69)
        await eventually { light.reported?.brightness.raw == 0x69 }
        #expect(light.displayed?.brightness.raw == 0x69)
    }

    @Test func fadePassingAQueuedValueDoesNotConfirmIt() async {
        // Brightness 48 is on its way; the drag has already moved on to 93, which waits for that write.
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 93)!)

        // The fade toward 48 passes 93 and then 62. Neither may move the slider off 93: 93 has not been sent.
        notify(brightness: 93)
        await eventually { light.reported?.brightness.raw == 93 }
        notify(brightness: 62)
        await eventually { light.reported?.brightness.raw == 62 }
        #expect(light.displayed?.brightness.raw == 93)
    }

    @Test func fadePassingAnUnacknowledgedValueDoesNotConfirmIt() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 93)!)
        link.completeWrite()
        // 93 is now on its way, but the bulb has not acknowledged it and is still fading toward 48.
        await eventually { link.writesWaiting == 1 && link.writes.count == 2 }

        notify(brightness: 93)
        await eventually { light.reported?.brightness.raw == 93 }
        notify(brightness: 62)
        await eventually { light.reported?.brightness.raw == 62 }
        #expect(light.displayed?.brightness.raw == 93)
    }

    @Test func returningToTheReportedValueWaitsForTheBulbToConfirmIt() async {
        // Measured on the bulb: both acknowledgements arrive before any notification, so when the return to 125 is
        // acknowledged the last report still says 125. The bulb then reports a dip and comes back.
        light.setBrightness(Brightness(raw: 65)!)
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 125)!)
        link.completeWrite()
        await eventually { link.writesWaiting == 1 && link.writes.count == 2 }
        link.completeWrite()
        for _ in 0..<50 { await Task.yield() }
        #expect(!light.isSettled, "a report older than the write confirmed it")

        notify(brightness: 116)
        await eventually { light.reported?.brightness.raw == 116 }
        #expect(light.displayed?.brightness.raw == 125)
        notify(brightness: 125)
        await eventually { light.isSettled }
    }

    /// Switches the fake bulb's power and waits for the acknowledgement to be handled. Once per test: the sleeper
    /// keeps a write's timers, so a second call would not wait for its own.
    func switchPower(_ on: Bool) async {
        light.setPower(on)
        await eventually { link.writesWaiting == 1 }
        link.completeWrite()
        await eventually { sleeper.isWaiting(for: .seconds(2)) }
    }

    @Test func powerFadeDoesNotMoveDisplayedBrightness() async {
        // Captured from the LCA012 resting at brightness 102: switched on, it reported 63 and then 102.
        link.send(.state(bulb, hex("0101000201660302c701")))
        await eventually { light.reported?.isOn == false }
        await switchPower(true)
        link.send(.state(bulb, hex("01010102013f0302c701")))
        await eventually { light.reported?.brightness.raw == 63 }
        #expect(light.displayed?.brightness.raw == 102, "the fade to on showed as a brightness change")
        link.send(.state(bulb, hex("0101010201660302c701")))
        await eventually { light.reported?.brightness.raw == 102 }
        #expect(light.isSettled)
    }

    @Test func brightnessHeldThroughAPowerFadeIsReleasedAfterTwoSeconds() async {
        await switchPower(false)
        // The bulb settles on another brightness than the one it had, as when the phone changes it mid-fade.
        link.send(.state(bulb, hex("01010002015003022001")))
        await eventually { light.reported?.brightness.raw == 80 }
        #expect(light.displayed?.brightness.raw == 125)

        sleeper.fire(.seconds(2))
        await eventually { light.displayed?.brightness.raw == 80 }
        #expect(light.isSettled)
    }

    @Test func aFailedPowerWriteKeepsAnAcknowledgedBrightness() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        link.completeWrite()
        await eventually { sleeper.isWaiting(for: .seconds(2)) }
        light.setPower(false)
        await eventually { link.writesWaiting == 1 }
        link.completeWrite(throwing: .other("refused"))
        await eventually { light.lastWriteError != nil }

        notify(brightness: 0x4a)
        await eventually { light.reported?.brightness.raw == 0x4a }
        #expect(light.displayed?.brightness.raw == 48, "the failed power write dropped the brightness on its way")
    }

    @Test func aFailedBrightnessWriteIsNotKeptByAQueuedPowerWrite() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        light.setPower(false)
        link.completeWrite(throwing: .other("refused"))
        await eventually { link.writes.count == 2 }
        #expect(light.displayed?.brightness.raw == 125, "a brightness that never reached the bulb is still shown")
    }

    @Test(arguments: [LinkError.unreachable, .other("CBErrorDomain 0")])
    func intentQueuedBehindAWriteSurvivesTheLinkDying(of error: LinkError) async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 93)!)

        link.drop(bulb, error)
        await eventually { light.connection == .connecting }
        #expect(light.displayed?.brightness.raw == 93)

        link.send(.connected(bulb))
        await eventually { link.writes.count == 2 }
        #expect(link.writes.last == hex("02015d"))
    }

    @Test func intentQueuedBehindAWriteSurvivesADropReportedBeforeTheWriteFails() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 93)!)

        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        link.completeWrite(throwing: .unreachable)
        await eventually { light.connection == .connecting }

        link.send(.connected(bulb))
        await eventually { link.writes.count == 2 }
        #expect(link.writes.last == hex("02015d"))
    }

    /// Switched off at the wall and on again, the bulb drops and then advertises. Scanning is on while it is gone, so
    /// seeing it is the sign it is back.
    @Test func aDroppedLightReconnectsWhenTheBulbIsSeenAgain() async {
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        #expect(link.scanning)

        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { light.connection == .connecting }
        #expect(link.connects == [bulb, bulb], "the light stayed unreachable until the user pressed Try again")
        link.send(.connected(bulb))
        await eventually { light.connection == .connected }
    }

    /// Before the idle release the scan still runs, so the bulb can be seen with no window or panel open.
    @Test func aLightIsNotReconnectedOnSightWithNothingOnScreen() async {
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: LightStore.defaultIdleDisconnectDelay) }

        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { store.discovered.contains { $0.id == bulb } }
        #expect(link.connects == [bulb], "the bulb was taken from the phone with nothing on screen")
    }

    /// The bulb was seen while it still refused the connection. A link that reports each bulb once per scan would not
    /// report it again, and the light would stay unreachable while it advertised.
    @Test func aBulbSeenBeforeItsLightGaveUpIsLookedForAgain() async {
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { light.connection == .connecting }
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        let starts = link.scanStarts

        await eventually { sleeper.isWaiting(for: LightStore.rescanDelay) }
        sleeper.fire(LightStore.rescanDelay)
        await eventually { link.scanStarts > starts }
        #expect(link.scanning)
    }

    @Test func aRestartedScanWaitsTwentySecondsBeforeTheNext() async {
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { light.connection == .connecting }
        let starts = link.scanStarts
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.scanStarts == starts, "a bulb that keeps refusing restarted the scan at every failure")
    }

    /// The bulb connects and drops again before it reports. Each drop starts a fresh scan that reports the bulb at
    /// once, so without a pause per bulb it would reconnect as fast as it fails.
    @Test func aBulbThatKeepsDroppingIsTriedAgainOnlyAfterTwentySeconds() async {
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { light.connection == .connecting }
        link.send(.connected(bulb))
        await eventually { light.connection == .connected }
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }

        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        for _ in 0..<50 { await Task.yield() }
        #expect(link.connects.count == 2, "a bulb that keeps dropping was reconnected at once, over and over")

        let starts = link.scanStarts
        sleeper.fire(LightStore.rescanDelay)
        await eventually { link.scanStarts > starts }
        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { link.connects.count == 3 }
    }

    @Test func noScanIsRestartedWithNothingOnScreen() async {
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: LightStore.defaultIdleDisconnectDelay) }
        let starts = link.scanStarts
        sleeper.fire(LightStore.rescanDelay)
        for _ in 0..<50 { await Task.yield() }
        #expect(link.scanStarts == starts)
    }

    /// The bulb refuses the read on an unpaired link and keeps the link up, then drops it later.
    @Test func aLightRefusedForPairingStillNeedsPairingWhenTheBulbDropsTheLink() async {
        link.readFailure = .notPaired
        link.drop(bulb, .unreachable)
        await eventually { light.connection == .unreachable }
        light.retry()
        link.send(.connected(bulb))
        await eventually { light.connection == .needsPairing }

        link.drop(bulb, .unreachable)
        for _ in 0..<50 { await Task.yield() }
        #expect(light.connection == .needsPairing, "the pairing steps turned into Can't reach")
        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { store.discovered.contains { $0.id == bulb } }
        #expect(link.connects.count == 2, "macOS would ask to pair again with no press from the user")
    }

    @Test func aNeedsPairingLightIsNotReconnectedOnSight() async {
        link.drop(bulb, .notPaired)
        await eventually { light.connection == .needsPairing }

        link.send(.discovered(bulb, name: "Desk lamp", rssi: -60))
        await eventually { store.discovered.contains { $0.id == bulb } }
        #expect(link.connects == [bulb], "macOS would ask to pair again with no press from the user")
    }

    @Test func bluetoothSwitchedOffMidWriteStillReadsAsBluetoothOff() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 93)!)

        link.drop(bulb, .unreachable)
        link.send(.bluetooth(.off))
        await eventually { store.bluetooth == .off }
        for _ in 0..<50 { await Task.yield() }
        #expect(
            light.connection == .waitingForBluetooth,
            "the link's refusal of a reconnect that raced the power-off read as unreachable")

        link.send(.bluetooth(.on))
        await eventually { light.connection == .connecting }
        link.send(.connected(bulb))
        await eventually { link.writes.last == hex("02015d") }
    }

    @Test func targetClearsTwoSecondsAfterItsWriteCompletes() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        #expect(!sleeper.isWaiting(for: .seconds(2)))
        link.completeWrite()
        notify(brightness: 0x4a)
        await eventually { light.reported?.brightness.raw == 0x4a && sleeper.isWaiting(for: .seconds(2)) }
        #expect(light.displayed?.brightness.raw == 48)

        sleeper.fire(.seconds(2))
        await eventually { light.displayed?.brightness.raw == 0x4a }
        #expect(light.isSettled)
    }

    @Test func newerIntentOutlivesTheOlderTimeout() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        link.completeWrite()
        await eventually { sleeper.isWaiting(for: .seconds(2)) }
        light.setBrightness(Brightness(raw: 60)!)
        await eventually { link.writesWaiting == 1 }
        sleeper.fire(.seconds(2))
        for _ in 0..<50 { await Task.yield() }
        #expect(light.displayed?.brightness.raw == 60)
    }

    @Test func settingAColorDropsTheRunningEffectAtOnce() async {
        link.send(.state(bulb, hex("0101010201440404427e3d6a060101080180")))
        await eventually { light.reported?.effect != nil }
        light.setColor(.white(Mireds(288)!))
        #expect(light.displayed?.effect == nil)
        #expect(light.displayed?.color == .white(Mireds(288)!))
    }

    @Test func notPairedWriteFailureAsksForPairing() async {
        light.setPower(false)
        await eventually { link.writesWaiting == 1 }
        link.completeWrite(throwing: .notPaired)
        await eventually { light.connection == .needsPairing }
        #expect(light.lastWriteError == .notPaired)
        #expect(light.displayed?.isOn == true)
    }

    @Test func aLaterSuccessfulWriteClearsTheWriteError() async {
        light.setBrightness(Brightness(raw: 48)!)
        await eventually { link.writesWaiting == 1 }
        link.completeWrite(throwing: .other("refused"))
        await eventually { light.lastWriteError == .other("refused") }

        light.setBrightness(Brightness(raw: 93)!)
        await eventually { link.writesWaiting == 1 }
        link.completeWrite()
        await eventually { light.lastWriteError == nil }
    }

    @Test func notPairedDisconnectAsksForPairing() async {
        link.send(.disconnected(bulb, .notPaired))
        await eventually { light.connection == .needsPairing }
    }

    @Test func idleDisconnectReleasesTheBulbAndTheNextIntentReconnects() async {
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        #expect(link.disconnects.isEmpty)
        sleeper.fire(.seconds(30))
        await eventually { link.disconnects == [bulb] }
        link.send(.disconnected(bulb, nil))
        await eventually { light.connection == .idle }

        light.setBrightness(Brightness(raw: 90)!)
        #expect(light.connection == .connecting)
        #expect(link.connects == [bulb, bulb])
        link.send(.connected(bulb))
        await eventually { link.writes == [hex("02015a")] }
    }

    /// Releases the bulb as the idle timer does, then lets something else switch it off.
    func releaseAndSwitchOffElsewhere() async {
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        sleeper.fire(.seconds(30))
        await eventually { link.disconnects == [bulb] }
        link.send(.disconnected(bulb, nil))
        await eventually { light.connection == .idle }
        link.stateToRead = hex("01010002017d03022001")
    }

    @Test func aPowerToggleAfterAnIdleReleaseActsOnWhatTheBulbReportsNow() async {
        await releaseAndSwitchOffElsewhere()
        #expect(light.displayed?.isOn == true, "the last state seen is still shown")

        light.togglePower()
        #expect(light.displayed?.isOn == false, "the press shows at once")
        #expect(light.connection == .connecting)
        link.send(.connected(bulb))
        await eventually { !link.writes.isEmpty }
        #expect(link.writes == [hex("010101")], "the toggle was decided on the state from before the release")
        #expect(light.displayed?.isOn == true)
    }

    @Test func reopeningShowsTheLastStateSeenAsUnconfirmedUntilTheBulbReports() async {
        #expect(!light.isUnconfirmed)
        await releaseAndSwitchOffElsewhere()
        #expect(light.isUnconfirmed, "a panel mounted before the reconnect began showed the old state in full")

        store.setInUse(true)
        #expect(light.connection == .connecting)
        #expect(light.displayed?.isOn == true)
        #expect(light.isUnconfirmed, "the state from before the release was shown as the bulb's")

        link.send(.connected(bulb))
        await eventually { light.reported?.isOn == false }
        #expect(!light.isUnconfirmed)
        #expect(light.displayed?.isOn == false)
    }

    @Test func whileReleasedEachLightIsCheckedEveryFiveMinutesAndLetGo() async {
        await releaseAndSwitchOffElsewhere()
        await eventually { sleeper.isWaiting(for: LightStore.checkInterval) }
        sleeper.fire(LightStore.checkInterval)
        await eventually { light.connection == .connecting }

        link.send(.connected(bulb))
        await eventually { link.disconnects == [bulb, bulb] }
        #expect(light.displayed?.isOn == false, "the menu bar kept the state from before the release")
        #expect(light.connection == .idle, "the check held on to the bulb")
        #expect(!link.scanning)
        await eventually { sleeper.isWaiting(for: LightStore.checkInterval) }
    }

    @Test func reopeningDuringACheckKeepsTheLightConnected() async {
        await releaseAndSwitchOffElsewhere()
        await eventually { sleeper.isWaiting(for: LightStore.checkInterval) }
        sleeper.fire(LightStore.checkInterval)
        await eventually { light.connection == .connecting }
        store.setInUse(true)

        link.send(.connected(bulb))
        await eventually { light.reported?.isOn == false }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.disconnects == [bulb], "the check let go of a light the panel was showing")
        #expect(light.connection == .connected)
    }

    @Test func aCheckThatFindsTheBulbUnpairedStopsCheckingUntilReopened() async {
        await releaseAndSwitchOffElsewhere()
        await eventually { sleeper.isWaiting(for: LightStore.checkInterval) }
        link.readFailure = .notPaired
        sleeper.fire(LightStore.checkInterval)
        await eventually { light.connection == .connecting }
        link.send(.connected(bulb))
        await eventually { link.disconnects == [bulb, bulb] }
        link.send(.disconnected(bulb, nil))

        store.checkReleasedLights()
        await eventually { sleeper.isWaiting(for: LightStore.checkInterval) }
        sleeper.fire(LightStore.checkInterval)
        for _ in 0..<50 { await Task.yield() }
        #expect(link.connects == [bulb, bulb], "a background check could raise the pairing prompt again")
    }

    @Test func aCheckDoesNotSendAnIntentLeftQueuedByAFailedConnect() async {
        await releaseAndSwitchOffElsewhere()
        light.setPower(true)
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }

        await eventually { sleeper.isWaiting(for: LightStore.checkInterval) }
        sleeper.fire(LightStore.checkInterval)
        await eventually { light.connection == .connecting }
        link.send(.connected(bulb))
        await eventually { link.disconnects == [bulb, bulb] }
        #expect(link.writes.isEmpty, "a check replayed a command over a change made in the Hue app")
    }

    /// Releases the bulb, leaves an intent queued by a failed connect, and starts a check that has connected and
    /// is waiting for its read.
    func checkConnectedWithAnIntentQueued() async {
        await releaseAndSwitchOffElsewhere()
        light.setPower(true)
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        await eventually { sleeper.isWaiting(for: LightStore.checkInterval) }
        link.holdReads = true
        sleeper.fire(LightStore.checkInterval)
        await eventually { light.connection == .connecting }
        link.send(.connected(bulb))
        await eventually { link.readsWaiting == 1 }
    }

    @Test func aDropDuringACheckDoesNotReconnectToSendAQueuedIntent() async {
        await checkConnectedWithAnIntentQueued()
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .idle }
        link.answerReads()
        for _ in 0..<50 { await Task.yield() }
        #expect(link.connects.count == 3, "the drop reconnected the check as an ordinary connection")
        #expect(link.writes.isEmpty)
    }

    @Test func reopeningAfterACheckConnectedSendsTheQueuedIntent() async {
        await checkConnectedWithAnIntentQueued()
        store.setInUse(true)
        await eventually { !link.writes.isEmpty }
        #expect(link.writes == [hex("010101")], "the intent waited on a connection the app had taken over")
        link.answerReads()
    }

    @Test func aFailedCheckLeavesTheLightIdleAndItsStateUnconfirmed() async {
        await releaseAndSwitchOffElsewhere()
        await eventually { sleeper.isWaiting(for: LightStore.checkInterval) }
        sleeper.fire(LightStore.checkInterval)
        await eventually { light.connection == .connecting }
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection != .connecting }
        #expect(light.connection == .idle, "a reopened panel showed Can't reach before reconnecting")
        #expect(light.isUnconfirmed, "a reopened panel showed the old state in full color")
    }

    @Test func aCheckLetsGoOfABulbThatNeverAnswersTheRead() async {
        await releaseAndSwitchOffElsewhere()
        await eventually { sleeper.isWaiting(for: LightStore.checkInterval) }
        link.holdReads = true
        sleeper.fire(LightStore.checkInterval)
        await eventually { light.connection == .connecting }
        link.send(.connected(bulb))
        await eventually { link.readsWaiting == 1 }

        await eventually { sleeper.isWaiting(for: Light.checkDeadline) }
        sleeper.fire(Light.checkDeadline)
        await eventually { link.disconnects == [bulb, bulb] }
        #expect(light.connection == .idle, "the check held the bulb from the phone")
        link.answerReads()
    }

    @Test func aCheckDeadlineLeavesAConnectionTheAppTookOver() async {
        await releaseAndSwitchOffElsewhere()
        await eventually { sleeper.isWaiting(for: LightStore.checkInterval) }
        link.holdReads = true
        sleeper.fire(LightStore.checkInterval)
        await eventually { light.connection == .connecting }
        link.send(.connected(bulb))
        await eventually { link.readsWaiting == 1 }
        store.setInUse(true)

        await eventually { sleeper.isWaiting(for: Light.checkDeadline) }
        sleeper.fire(Light.checkDeadline)
        for _ in 0..<50 { await Task.yield() }
        #expect(link.disconnects == [bulb])
        #expect(light.connection == .connected)
        link.answerReads()
    }

    @Test func aReadCutOffByTheReleaseDoesNotEndTheCheckThatFollows() async {
        let link = FakeLink()
        let sleeper = sleeper
        let store = LightStore(link: link, defaults: nil, sleep: { await sleeper.sleep($0) })
        link.send(.bluetooth(.on))
        await eventually { store.bluetooth == .on }
        let light = store.add(bulb)
        link.holdReads = true
        link.send(.connected(bulb))
        await eventually { link.readsWaiting == 1 }

        // Closed before the bulb answered: the release fails that read and checks the light, which never reported.
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: LightStore.defaultIdleDisconnectDelay) }
        sleeper.fire(LightStore.defaultIdleDisconnectDelay)
        await eventually { link.connects == [bulb, bulb] }
        link.send(.disconnected(bulb, nil))
        for _ in 0..<50 { await Task.yield() }
        #expect(link.disconnects == [bulb], "the cut-off read ended the new check before it could read")
        #expect(light.connection == .connecting)
    }

    @Test func aReadScheduledBeforeTheReleaseDoesNotEndTheCheckThatFollows() async {
        let link = FakeLink()
        let sleeper = sleeper
        let store = LightStore(link: link, defaults: nil, sleep: { await sleeper.sleep($0) })
        link.send(.bluetooth(.on))
        await eventually { store.bluetooth == .on }
        let light = store.add(bulb)
        // The release and its check land on the main actor after the connect scheduled its read, before it runs.
        // The new session is not ready, so the link refuses the read, as CoreBluetoothLink does.
        link.readFailure = .unreachable
        light.linkConnected()
        light.release()
        light.check()
        for _ in 0..<50 { await Task.yield() }
        #expect(link.disconnects == [bulb], "the old connection's read ended the new check")
        #expect(light.connection == .connecting)
    }

    @Test func aCheckFooledByTheOldSessionsEventsStillLetsGoAfterReading() async {
        let link = FakeLink()
        let sleeper = sleeper
        let store = LightStore(link: link, defaults: nil, sleep: { await sleeper.sleep($0) })
        link.send(.bluetooth(.on))
        await eventually { store.bluetooth == .on }
        let light = store.add(bulb)
        light.setPower(true)
        link.readFailure = .unreachable
        // The release and its check run before the store handles the old session's queued ready and drop.
        light.release()
        light.check()
        light.linkConnected()
        light.linkDisconnected(nil)
        // The check's own session comes up. The stale drop did not end the check's hold on it, so its read lets go.
        light.linkConnected()
        await eventually { link.disconnects == [bulb, bulb] }
        #expect(light.connection == .idle, "the check held the bulb from the phone with the app closed")
        #expect(link.writes.isEmpty, "the check sent an intent queued before the app closed")
    }

    @Test func aCheckFooledByTheOldSessionsEventsIsCancelledAtItsDeadlineBeforeItConnects() async {
        let link = FakeLink()
        let sleeper = sleeper
        let store = LightStore(link: link, defaults: nil, sleep: { await sleeper.sleep($0) })
        link.send(.bluetooth(.on))
        await eventually { store.bluetooth == .on }
        let light = store.add(bulb)
        // The stale read waits, so only the deadline can let go.
        link.holdReads = true
        light.release()
        light.check()
        light.linkConnected()
        light.linkDisconnected(nil)
        #expect(light.connection == .idle)

        // The check's own session is still on its way when the deadline comes.
        await eventually { sleeper.isWaiting(for: Light.checkDeadline) }
        sleeper.fire(Light.checkDeadline)
        await eventually { link.disconnects.count == 2 }
        #expect(link.disconnects == [bulb, bulb], "the pending session could connect later and hold the bulb")
    }

    @Test func aWriteTheReleaseFailedDoesNotTakeTheCheckOver() async {
        let link = FakeLink()
        let sleeper = sleeper
        let store = LightStore(link: link, defaults: nil, sleep: { await sleeper.sleep($0) })
        link.send(.bluetooth(.on))
        await eventually { store.bluetooth == .on }
        let light = store.add(bulb)
        link.holdReads = true
        link.send(.connected(bulb))
        await eventually { link.readsWaiting == 1 }
        light.setBrightness(Brightness(raw: 10)!)
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 20)!)

        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: LightStore.defaultIdleDisconnectDelay) }
        sleeper.fire(LightStore.defaultIdleDisconnectDelay)
        await eventually { link.connects == [bulb, bulb] }
        link.holdReads = false
        // The release's disconnect fails the write in flight, as CoreBluetoothLink.end does.
        link.completeWrite(throwing: .unreachable)
        for _ in 0..<50 { await Task.yield() }

        link.send(.disconnected(bulb, nil))
        link.send(.connected(bulb))
        await eventually { link.disconnects.count == 2 }
        #expect(link.writes == [hex("02010a")], "the check sent a command queued before the app closed")
    }

    @Test func aWriteFailedAfterTheOldDropDoesNotReconnectOverTheCheck() async {
        let link = FakeLink()
        let sleeper = sleeper
        let store = LightStore(link: link, defaults: nil, sleep: { await sleeper.sleep($0) })
        link.send(.bluetooth(.on))
        await eventually { store.bluetooth == .on }
        let light = store.add(bulb)
        link.holdReads = true
        link.send(.connected(bulb))
        await eventually { link.readsWaiting == 1 }
        light.setBrightness(Brightness(raw: 10)!)
        await eventually { link.writesWaiting == 1 }
        light.setBrightness(Brightness(raw: 20)!)

        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: LightStore.defaultIdleDisconnectDelay) }
        sleeper.fire(LightStore.defaultIdleDisconnectDelay)
        await eventually { link.connects == [bulb, bulb] }
        // The old link's drop is handled before its failed write resumes.
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .idle }
        link.completeWrite(throwing: .unreachable)
        for _ in 0..<50 { await Task.yield() }
        #expect(link.connects == [bulb, bulb], "the failed write reconnected and voided the check's deadline")

        await eventually { sleeper.isWaiting(for: Light.checkDeadline) }
        sleeper.fire(Light.checkDeadline)
        await eventually { link.disconnects.count == 2 }
        #expect(link.writes == [hex("02010a")])
    }

    @Test func checkingNowReachesOnlyAReleasedStore() async {
        store.checkReleasedLights()
        #expect(link.connects == [bulb])

        await releaseAndSwitchOffElsewhere()
        store.checkReleasedLights()
        #expect(light.connection == .connecting)
        #expect(link.connects == [bulb, bulb])
    }

    @Test func aSecondPressBeforeTheBulbReportsUndoesTheFirst() async {
        await releaseAndSwitchOffElsewhere()
        light.togglePower()
        light.togglePower()
        #expect(light.displayed?.isOn == true)

        link.send(.connected(bulb))
        await eventually { light.reported?.isOn == false }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.writes.isEmpty)
    }

    @Test func aSceneChosenAfterAToggleIsNotUndoneByIt() async {
        await releaseAndSwitchOffElsewhere()
        light.togglePower()
        light.apply(LightScene(name: "Bright", patch: ScenePatch(brightness: Brightness(raw: 254)!)))

        link.send(.connected(bulb))
        await eventually { link.writesWaiting == 1 }
        link.completeWrite()
        await eventually { light.reported?.isOn == false }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.writes == [hex("0101010201fe")], "the earlier toggle switched the scene's light off")
    }

    @Test func aFailedReconnectForgetsAToggleThatWasWaiting() async {
        await releaseAndSwitchOffElsewhere()
        light.togglePower()
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        #expect(light.displayed?.isOn == true, "the press that went nowhere is no longer shown")

        light.retry()
        link.send(.connected(bulb))
        await eventually { light.reported?.isOn == false }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.writes.isEmpty, "a press from before the failed connect fired later")
    }

    @Test func aToggleIsDecidedOnTheLastStateSeenWhenTheFirstReadFails() async {
        await releaseAndSwitchOffElsewhere()
        link.readFailure = .other("read failed")
        light.togglePower()
        link.send(.connected(bulb))
        await eventually { !link.writes.isEmpty }
        #expect(link.writes == [hex("010100")])
    }

    @Test func aPowerToggleWhileConnectedIsSentAtOnce() async {
        light.togglePower()
        await eventually { link.writes == [hex("010100")] }
    }

    @Test func bluetoothSwitchedOffForgetsAToggleThatWasWaiting() async {
        await releaseAndSwitchOffElsewhere()
        light.togglePower()
        link.send(.bluetooth(.off))
        await eventually { store.bluetooth == .off }
        #expect(light.displayed?.isOn == true, "no report is coming, so the press is no longer shown")
    }

    @Test func scanningStopsWhileTheBulbIsConnected() async {
        #expect(!link.scanning, "kept scanning with the bulb connected")
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        #expect(link.scanning)
    }

    @Test func idleReleaseStopsScanningUntilTheAppReopens() async {
        // The bulb is out of reach, so the store is scanning for it when the app closes.
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        #expect(link.scanning)
        sleeper.fire(.seconds(30))
        await eventually { link.disconnects == [bulb] }
        #expect(!link.scanning, "an idle app kept scanning for bulbs")

        store.setInUse(true)
        #expect(link.scanning)
    }

    @Test func idleReleaseDuringAConnectLetsReopeningReconnect() async {
        // Hidden app: the bulb dropped, and a connect started (Bluetooth came back) just before the idle timer fired.
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        store.setInUse(false)
        light.retry()
        #expect(light.connection == .connecting)

        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        sleeper.fire(.seconds(30))
        await eventually { link.disconnects == [bulb] }
        link.send(.disconnected(bulb, nil))
        for _ in 0..<50 { await Task.yield() }
        #expect(light.connection == .idle, "stuck connecting after the idle release")

        store.setInUse(true)
        #expect(link.connects.count == 3)
    }

    @Test func bluetoothRestartKeepsAnIdleReleaseUntilTheAppReopens() async {
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        sleeper.fire(.seconds(30))
        await eventually { link.disconnects == [bulb] }
        link.send(.disconnected(bulb, nil))
        await eventually { light.connection == .idle }

        link.send(.bluetooth(.off))
        await eventually { store.bluetooth == .off }
        link.send(.bluetooth(.on))
        await eventually { store.bluetooth == .on }
        #expect(link.connects == [bulb], "reclaimed the bulb while the app was closed")
        #expect(light.connection == .idle)

        store.setInUse(true)
        #expect(link.connects == [bulb, bulb])
    }

    @Test func reopeningBeforeTheDelayKeepsTheConnection() async {
        store.setInUse(false)
        await eventually { sleeper.isWaiting(for: .seconds(30)) }
        store.setInUse(true)
        sleeper.fire(.seconds(30))
        for _ in 0..<50 { await Task.yield() }
        #expect(link.disconnects.isEmpty)
    }

    @Test func aFailedConnectKeepsTheQueuedIntentWithoutConnectingAgain() async {
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        light.setBrightness(Brightness(raw: 93)!)
        #expect(link.connects.count == 2)

        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        for _ in 0..<50 { await Task.yield() }
        #expect(link.connects.count == 2, "a bulb that is gone was retried without being asked")

        light.retry()
        link.send(.connected(bulb))
        await eventually { link.writes == [hex("02015d")] }
    }

    @Test func retryReconnectsAnUnreachableBulb() async {
        link.send(.disconnected(bulb, .unreachable))
        await eventually { light.connection == .unreachable }
        light.retry()
        #expect(light.connection == .connecting)
        link.send(.connected(bulb))
        await eventually { light.connection == .connected }
    }

    @Test func retryAfterPairingDropsTheRefusedLinkAndConnectsAgain() async {
        link.send(.disconnected(bulb, .notPaired))
        await eventually { light.connection == .needsPairing }
        light.retry()
        #expect(link.disconnects == [bulb])
        #expect(link.connects.count == 2)
        // The drop retry asked for arrives after its reconnect began, and must not end it.
        link.send(.disconnected(bulb, nil))
        for _ in 0..<50 { await Task.yield() }
        #expect(light.connection == .connecting)
        #expect(link.connects.count == 2)
        link.send(.connected(bulb))
        await eventually { light.connection == .connected }
    }

    @Test func retryDoesNothingWhileConnected() {
        light.retry()
        #expect(link.connects == [bulb])
        #expect(light.connection == .connected)
    }
}

@MainActor
struct BulbNameTests {
    @Test func addedBulbNameIsRememberedAcrossLaunches() async {
        let suite = "BulbNameTests-\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let bulb = BulbID(UUID())

        let link = FakeLink()
        let store = LightStore(link: link, defaults: defaults)
        #expect(store.lights.isEmpty)
        link.send(.discovered(bulb, name: "Desk lamp", rssi: -50))
        await eventually { !store.discovered.isEmpty }
        store.add(bulb)
        #expect(store.lights.first?.name == "Desk lamp")

        let relaunched = LightStore(link: FakeLink(), defaults: defaults)
        #expect(relaunched.lights.first?.name == "Desk lamp")
    }

    @Test func renamedBulbUpdatesTheName() async {
        let link = FakeLink()
        let store = LightStore(link: link, defaults: nil)
        let bulb = BulbID(UUID())
        store.add(bulb)
        link.send(.discovered(bulb, name: "Hue lamp", rssi: -60))
        await eventually { store.lights.first?.name == "Hue lamp" }
    }
}
