# Architecture

Achroma controls one Philips Hue Bluetooth bulb from macOS. This document fixes the module boundaries and core types before the UI is built.

## Build

A Swift package, no Xcode project.

```
Package.swift                 swift-tools 6.0, platform macOS 14
Sources/BulbKit/              library: protocol, Bluetooth link, state store
  LightState.swift            Brightness, Mireds, LightColor, Effect, LightState, LightPatch
  HueCodec.swift              pure encode/decode of the bulb's bytes
  BulbLink.swift              the link protocol, LinkEvent, LinkError, BulbID
  CoreBluetoothLink.swift     CoreBluetooth adapter behind the protocol
  LightStore.swift            @Observable state owner, the only thing views talk to
  Scenes.swift                LightScene and its UserDefaults storage
  ColorMath.swift             wheel hue/saturation <-> CIE xy clamped to gamut C, xy and kelvin -> display RGB
Sources/Achroma/              executable: SwiftUI app, window, menu bar panel, and Settings
Sources/achroma-cli/          executable: drives a real bulb through LightStore, for testing without the UI
Tests/BulbKitTests/           codec tests on captured bytes, store tests on a fake link
Tests/AchromaTests/           where the temperature disc's knob may sit and what temperature each spot means
scripts/bundle.sh             swift build -c release, wrap into dist/Achroma.app, ad-hoc codesign
```

`bundle.sh` writes an `Info.plist` with `NSBluetoothAlwaysUsageDescription` and `LSUIElement` unset, so the app has a Dock icon and a window. macOS refuses Bluetooth to an unbundled binary that lacks this key, so the app is always run from the bundle.

`achroma-cli` has no `Info.plist`. Run from a terminal, macOS attributes its Bluetooth use to the terminal app, which already holds the permission. Usage: `achroma-cli [--id <uuid>] scan | status | on | off | brightness <1-100> | white <kelvin> | color <x> <y> | effect <name> [speed] | effect stop`.

## Shapes considered

| | One controller | Codec, link, store |
|---|---|---|
| Owner of light state | the controller, mixed with CoreBluetooth delegate code | `LightStore` only |
| Testable without a bulb | no | codec on captured bytes, store on a fake link |
| What views must know | CoreBluetooth error cases leak into views | `LightStore` intents and `DisplayedLight` |

Chosen: codec, link, store. Each piece of state has one owner and views know only the store.

## Core types (BulbKit)

```swift
public struct Brightness  // 1...254, the bulb's raw scale. Percent conversion lives here only.
public struct Mireds      // 153...500. Kelvin conversion lives here only.

public enum LightColor: Equatable, Codable {
    case white(Mireds)
    case xy(x: Double, y: Double)        // CIE 1931, 0...1
}

public enum Effect: UInt8, CaseIterable, Codable {
    case candle = 1, fireplace = 2, prism = 3, sunrise = 9, sparkle = 10, opal = 11,
         glisten = 12, sunset = 13, underwater = 14, cosmos = 15, sunbeam = 16, enchant = 17
}

public struct LightState: Equatable, Codable {
    public var isOn: Bool
    public var brightness: Brightness
    public var color: LightColor
    public var effect: RunningEffect?            // nil means no effect running
}

public struct RunningEffect: Equatable, Codable {
    public var effect: Effect
    public var speed: UInt8
}

/// A partial change. Every field optional; merging two patches keeps the later value per field.
public struct LightPatch: Equatable {
    public var isOn: Bool?
    public var brightness: Brightness?
    public var color: LightColor?
    public var effect: EffectChange?             // .start(Effect, speed) or .stop
    public var transition: Duration?
    public func merged(with later: LightPatch) -> LightPatch
}
```

## HueCodec (pure)

Everything goes through characteristic `932c32bd-0007-…`, a list of TLV records `[tag, length, value…]`:

| tag | field | value |
|---|---|---|
| 1 | on | 1 byte bool |
| 2 | brightness | 1 byte |
| 3 | color temperature | uint16 LE mireds |
| 4 | color xy | uint16 LE x, uint16 LE y, each scaled by 0xFFFF |
| 5 | transition | uint16 LE, units of 100 ms |
| 6 | effect | 1 byte effect id, 0 stops |
| 8 | effect speed | 1 byte |

```swift
enum HueCodec {
    static func decodeState(_ bytes: Data) throws -> LightState
    static func encode(_ patch: LightPatch) -> Data
}
```

Unknown tags are skipped, never fatal. Notifications on 0007 are full snapshots, so every notification decodes with `decodeState`.

`encode` leaves out an effect stop when the patch also carries a color. Measured on the bulb with candle running: a color alone ends the effect and applies the color. A stop record in the same write, before or after the color, reverts to the effect's base color. A stop with a brightness change keeps the brightness. `LightStore.setColor` therefore sends `effect: .stop` in its patch, so `displayed` drops the effect at once, and the codec drops it from the bytes.

Fixtures captured from the real LCA012 bulb:

| bytes | meaning |
|---|---|
| `01010102017d03022001` | on, brightness 125, white 288 mireds (3472K) |
| `01010102017d0404a3ac3852` | on, brightness 125, xy (0.6744, 0.3212) |
| `0101010201440404427e3d6a060101080180` | on, brightness 68, xy, candle at speed 128 |
| `02013005020a00` | encode: brightness 48 over 1 s |

## BulbLink (CoreBluetooth adapter)

```swift
struct BulbID: Hashable, Codable { let uuid: UUID }  // CoreBluetooth peripheral identifier

@MainActor protocol BulbLink: AnyObject {         // main actor: the store calls it, CoreBluetooth delivers on the main queue
    var events: AsyncStream<LinkEvent> { get }
    func start()                                  // power-on, scan for FE0F
    func connect(_ bulb: BulbID)                  // discovered or retrieved by identifier; waits for power-on
    func disconnect()
    func setScanning(_ wanted: Bool)              // scans while wanted and no bulb is connected; starts out wanted
    func write(_ data: Data) async throws         // to 0007, with response
    func readState() async throws -> Data         // from 0007
}

enum LinkEvent {
    case bluetooth(BluetoothAvailability)         // .on, .off, .unauthorized, .pending(awaitingPermission:)
    case discovered(BulbID, name: String, rssi: Int)
    case connected(BulbID)                        // after 0007 is found and notifying
    case state(Data)                              // 0007 notification, a full snapshot
    case disconnected(BulbID, LinkError?)         // nil when the disconnect was requested
}

enum LinkError: Error { case notPaired, unreachable, other(String) }
```

Two facts the adapter owns, both found on the real bulb:

- Service discovery must be limited to `932c32bd-0000-…`. Unfiltered discovery fails because macOS blocks one unrelated characteristic.
- A read or write that fails with "insufficient authentication" or "insufficient encryption" maps to `LinkError.notPaired`. The UI answers it with the Make Discoverable steps.

Scanning matches advertisements carrying service `FE0F`. It runs while it is wanted and no bulb is connected. The store turns it off at the idle release and back on when the app is in use again, so an app that sits in the menu bar does not scan. Measured on the bulb: after an idle release with scanning off, reopening reconnects in about 1 s.

The chosen bulb's CoreBluetooth identifier is remembered in `UserDefaults` by `LightStore.choose` and retrieved directly on later launches. The store owns the memory, so the link holds no preferences.

## LightStore (the only state owner)

```swift
@MainActor @Observable final class LightStore {
    private(set) var connection: Connection
    private(set) var reported: LightState?        // last state the bulb sent
    var displayed: LightState? { get }            // reported with the target overlay applied
    private(set) var discovered: [DiscoveredBulb]
    private(set) var lastWriteError: LinkError?   // why the most recent write failed, nil once one succeeds
    private(set) var bulbName: String?            // chosen bulb's advertised name, remembered in UserDefaults
    var isSettled: Bool { get }                   // nothing pending, in flight, or awaiting confirmation

    init(link: any BulbLink, defaults: UserDefaults? = .standard,
         idleDisconnectDelay: Duration = .seconds(30), sleep: ... = Task.sleep)

    func setPower(_ on: Bool)
    func togglePower()                            // held until the bulb reports, when `reported` is not current
    func setBrightness(_ value: Brightness)
    func setColor(_ color: LightColor)
    func startEffect(_ effect: Effect, speed: UInt8)
    func stopEffect()
    func apply(_ scene: LightScene)
    func choose(_ bulb: BulbID)
    func retry()                                  // reconnect from unreachable, needsPairing, or idle
    func setInUse(_ inUse: Bool)                  // the idle disconnect hook
}

enum Connection: Equatable {
    case bluetoothStarting(awaitingPermission: Bool)   // initial; nothing connects until Bluetooth is on
    case bluetoothOff, unauthorized
    case searching
    case connecting(BulbID)
    case connected(BulbID)
    case needsPairing(BulbID)
    case unreachable(BulbID)
    case idle(BulbID)                             // released after the idle delay; the next intent reconnects
}
```

The store owns waiting for Bluetooth. It asks the link to connect only after `.bluetooth(.on)`. Before that, `connection` is `.bluetoothStarting`, which the window shows as "Starting Bluetooth…" or, while macOS's permission check is undetermined, "Waiting for Bluetooth access". A rebuilt app gets a new ad-hoc signature, and macOS re-checks Bluetooth permission on its next launch; that check can stay pending until the user answers. The link used to park the connect silently in that state while the store showed "Connecting…", with no timeout running, so the window could say "Connecting…" forever.

The link reports `.pending` at start and when Bluetooth resets, refuses `connect` while not powered on by reporting the bulb unreachable, and sends `cancelPeripheralConnection` only while powered on (CoreBluetooth rejects it otherwise with "API MISUSE"). A connect can race the power-off, because the store hears about it one event later. The store therefore ignores a drop reported while Bluetooth is not on, so the refusal cannot replace "Bluetooth is off" with "unreachable". Connection steps are logged under subsystem `app.achroma`, category `link`: `log show --predicate 'subsystem == "app.achroma"' --last 5m`.

`retry` after `needsPairing` disconnects first, because a link the bulb refused can stay up and `connect` ignores a bulb it already holds. CoreBluetooth answers that cancel later with `didDisconnectPeripheral`, which would end the new session on the same peripheral, so the link records the cancel and holds the new connect until the answer arrives (measured on the bulb: without this, the immediate reconnect failed 3 of 3 times). The requested drop reaches the store while it is `.connecting`, and the store stays connecting.

The link records a cancel only when the peripheral is not already `.disconnected`, because a link the bulb dropped gets no answer. That check cannot see a drop whose callback is still on its way. Traced on macOS 27: `-[CBCentralManager handlePeripheralDisconnectionCompleted:]` sets `peripheral.state` and calls `didDisconnectPeripheral` in the same main-queue block, and it is the only disconnect handler the class has. No main-actor code runs between the two.

`sleep` is injected so tests fire the 2 s target timeout and the idle delay by hand. `defaults: nil` remembers no bulb, which the CLI uses.

Write path, a small state machine:

- `pending: LightPatch?` collects intents while a write is in flight. Each new intent merges into it.
- `inFlight: LightPatch?` holds the write the bulb has not acknowledged yet. When it finishes and `pending` is non-empty, the store sends `pending` as one write. A slider drag therefore costs one write per round trip, not one per mouse event.
- When the link dies under a write, the link fails the write with `.unreachable`, whatever ended the session, and reports `.disconnected` with the reason after it. The store does not flush `pending` onto the dead link. It keeps the queued intents, and the `.disconnected` event reconnects for them. The write that was in flight is dropped. A failed connect does not reconnect by itself, so a bulb that is gone ends at `.unreachable` with the intents still queued for the next connection.

Target overlay: the bulb notifies intermediate values during fades (measured: a 1 s fade sent `5d`, `3e`, `30`, about every 400 ms). `displayed` applies the latest requested value per field over `reported`, and a field's target clears when `reported` matches it or 2 s after its write completed, whichever comes first. A match counts only once the bulb has acknowledged the write carrying that value: while the field is still in `pending` or `inFlight`, a fade passing through the same value confirms nothing. This keeps sliders from jumping back mid-drag.

Measured on the bulb with no transition in the write: the acknowledgement arrives 34 to 60 ms after the write, the first notification 120 to 400 ms after it, and the final value 510 to 790 ms after it. In 10 of 10 writes that changed the light, the acknowledgement came before every notification. So at the moment a write is acknowledged, `reported` is always older than the write, and it must not confirm the target. A brightness of 42 followed at once by the old 102 was reported as 93, 96, or 98 and then 102, so confirming from the old report would show that dip. A write that changes nothing gets no notification, and its target clears at the 2 s timeout.

A power change moves the brightness too. Measured on the bulb resting at 102, in 4 of 4 toggles: switched on, it reported 63 or 66 and then 102, and switched off, 84 or 88 and then 102, with the passing value about 400 ms before the final one. The write carries only the power, so nothing overlaid that brightness and the percentage and slider jumped. A power intent therefore also holds the brightness the bulb last reported as a target, without writing it. It clears like any other target: when the bulb reports it again after the acknowledgement, or 2 s after the write completed. A failed write clears only the values it carried, so a failed power write leaves the brightness to that timeout. The hold is taken only while the store counts `reported` as current, by the rule the power toggle uses: the bulb has reported on the present connection, or its first read failed and the last state seen stands in.

Connection lifetime: stay connected while the window or the menu bar panel is visible. Disconnect 30 s after both are closed, so the phone's Hue app can reach the bulb. Scanning stops at the same moment. The app calls `setInUse(false)` when both close and `setInUse(true)` when either opens. The store then sits in `.idle(bulb)`, and an intent or `setInUse(true)` reconnects.

State from before a release: `reported` survives an idle release or a drop, so the controls stay on screen, but the phone or a Hue automation may have changed the bulb since. A power toggle decided on that state would send the bulb the state it is already in, and the press would seem to do nothing (measured on the bulb once fixed: with the app released and the lamp switched on from elsewhere, a press on an orb that still read "turn on" switched the lamp off). `togglePower` therefore holds a toggle made before the bulb has reported on the present connection. The toggle shows at once in `displayed`, a second press undoes it, an intent that sets the power outright (a scene, a power change) replaces it, and a failed connect forgets it. The first report decides it: the bulb is switched to the opposite of what it reported. If the first read fails, the toggle falls back to the last state seen. Only the power toggle is treated this way. An effect toggle and "turn on if off" still decide on the state on screen, which the report corrects about a second after the app reopens.

## Scenes

```swift
struct LightScene: Codable, Identifiable {
    var id: UUID
    var name: String
    var patch: ScenePatch     // isOn, brightness, look: .color(LightColor) or .effect(RunningEffect)
}

struct SceneStorage { func load() -> [LightScene]; func save(_ scenes: [LightScene]) }
```

Named `LightScene` rather than `Scene` because the app target imports SwiftUI, whose `Scene` protocol appears in `var body: some Scene`. A color look also stops any running effect.

Stored as JSON in `UserDefaults`. First launch seeds Reading, Wind down, Focus, Night light, and Candlelight.

## App (Achroma target)

```swift
@main struct AchromaApp: App {
    @State var store = LightStore(link: CoreBluetoothLink())
    var body: some Scene {
        Window("Achroma", id: "main") { MainWindow() }
        MenuBarExtra { Panel() } label: { BulbIcon() }
            .menuBarExtraStyle(.window)
        Settings { SettingsView() }               // Cmd+,: the "Open at login" toggle
    }
}
```

Views read `store.displayed` and `store.connection`, and call store intents. No view imports CoreBluetooth.

## Open at login

`LoginItem` wraps `SMAppService.mainApp`. The Settings window shows what macOS reports and stores nothing, because the user can also remove the entry under System Settings > General > Login Items. The app first asks when the Settings window opens, and from then on each time the app becomes active, which covers coming back from System Settings. It never asks at launch (measured: no query reaches `backgroundtaskmanagementd` until Settings opens).

### Starting without the window

macOS launches a login item with an `oapp` Apple event whose `keyAEPropData` is `keyAELaunchedAsLogInItem`. The event is current in `applicationDidFinishLaunching` and not earlier: in `applicationWillFinishLaunching` there is no current event yet. When it carries that mark, `AppDelegate` closes the main window and the app stays in the menu bar. `Presence` starts as not in use, so the store goes to `.idle` when Bluetooth comes up and does not connect until the panel or the window opens.

The app has to do this itself because of how it is built. `swift build` stamps the binary with its deployment target as the SDK version (`otool -l` shows `sdk 14.0`), although the macOS 27.2 SDK compiled it. SwiftUI skips the window on a login launch only for a binary stamped with a newer SDK. Measured with one source file built twice: stamped `sdk 27.2` it opened no window on a login launch, stamped `sdk 14.0` it opened one.

By `applicationDidFinishLaunching` SwiftUI has already ordered the window in, but nothing has been drawn. How the window is closed decides whether the user sees it. Each row was measured by polling the window server about every 7 ms:

| Close | Time on screen |
|---|---|
| `close()` | about 250 ms, the close animation |
| `orderOut(nil)`, then `close()` | about 250 ms |
| `animationBehavior = .none`, then `close()` | never listed |
| close from `NSWindow.didBecomeKeyNotification` | stays open, SwiftUI shows it again |

The same SDK stamp has a second effect. Opening the app again while it runs with its window closed (a Dock click, or a launcher such as Raycast) sends a reopen event, and SwiftUI does not bring a closed `Window` back for it. After a login start that would make the launcher do nothing, so `applicationShouldHandleReopen` shows the main window when it is closed. It does not go by AppKit's `hasVisibleWindows`, because an open Settings window counts as one. The panel's "Open Achroma" uses `openWindow` and works either way.

`scripts/launch-as-login-item.swift` launches a bundle with the login item's Apple event, so this can be checked without logging out: `swift scripts/launch-as-login-item.swift dist/Achroma.app`. Everything above was measured with that script. A real logout and login has not been run yet, so it is not yet measured that macOS sends this event for an `SMAppService.mainApp` item. If it did not, a login start would open the window as a normal launch does.

### The login item

Measured on macOS 27.2 with an ad-hoc signed bundle:

- `register()` works with an ad-hoc signature, and the status becomes `.enabled`.
- An app that has never registered reports `.notFound`, not `.notRegistered`. Both mean off.
- macOS keeps one entry per bundle identifier, not per path. A second copy of the app at another path reads `.enabled` and can unregister the entry.
- Each status read or registration repoints the entry at the copy that asked. `backgroundtaskmanagementd` logs it as `_bundleURLForAuditToken: updating item … URL to: …`. This is why the app never asks before Settings is opened: a development build in `dist/` that never opens Settings leaves the installed copy's entry alone, and opening Settings in the installed copy points the entry back at it.
- Replacing the bundle at the same path, as `scripts/install.sh` does, keeps the status `.enabled` although the new build has a different signature.

To read the system's side: `log show --predicate 'subsystem == "com.apple.backgroundtaskmanagement"' --last 5m`. The app logs each change under subsystem `app.achroma`, category `login`. `sfltool dumpbtm` prints the stored entry, but it asks for an administrator password.
