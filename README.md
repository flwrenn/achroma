# Achroma

A native macOS app for controlling Philips Hue Bluetooth bulbs directly from a Mac, with no Hue Bridge.

Achroma talks to the bulb over Bluetooth Low Energy with CoreBluetooth. It covers power, brightness, white color temperature, full color, and the bulb's built-in effects, from a main window and a menu bar panel. It can hold several bulbs at once and control each on its own or all of them together.

![Achroma's window: a glowing orb in the light's color, the white temperature disc, the brightness slider, and the scenes and effects sidebar](docs/screenshot.png)

## Status

Early development. Tested against one LCA012 (Hue White and Color Ambiance) bulb on firmware 1.164.2. Controlling several bulbs is covered by tests on a simulated link and has not been run on more than one real bulb.

## Build and run

Build from source on macOS 27 with the Xcode version in [.xcode-version](.xcode-version). The package uses Swift tools 6.4.

```sh
scripts/install.sh   # builds the app and installs it to ~/Applications (Spotlight, Raycast, Launchpad)
scripts/run.sh       # builds dist/Achroma.app and opens it
scripts/bundle.sh    # builds dist/Achroma.app only, icon included
```

To see which commit your installed app was built from, run `plutil -extract AchromaCommit raw ~/Applications/Achroma.app/Contents/Info.plist`.

To try the interface without bulbs, run `swift run Achroma --simulate 3`. For development, run `scripts/setup.sh` once per clone and `scripts/check.sh` before pushing. [AGENTS.md](AGENTS.md) describes the checks and review workflow.

Run the app from a bundle, either `~/Applications/Achroma.app` or `dist/Achroma.app`. macOS grants Bluetooth only to a bundle whose `Info.plist` says why it needs it, so `swift run Achroma` cannot reach the bulb. The bundle is signed ad hoc. Each rebuild changes that signature, so macOS re-checks Bluetooth access on the next launch, and the window shows "Waiting for Bluetooth access" until it does. On first launch macOS asks for Bluetooth access. If you decline, allow it later in **System Settings → Privacy & Security → Bluetooth**.

Closing Achroma's last window removes it from the app switcher. The menu bar item stays available. Its icon looks the same whether the lights are on or off. Choose **Open Achroma** in its panel to bring the window back. About 30 seconds after both the main window and panel are closed, Achroma lets go of every bulb so the phone's Hue app can reach them. Opening either one reconnects. While one is open, a lamp that was switched off at the wall or went out of range reconnects by itself once it is back. Once it has let go, Achroma does not check on the bulbs in the background. It connects again when you open the panel or the window.

After reopening, each light shows no state until its bulb reports again, usually about a second, because the phone may have changed the light in the meantime. Its orb is a turning ring and its other controls are empty. They do nothing until the bulb reports. If the bulb connects but sends no usable state within five seconds, the ring stops turning and Achroma shows **No response**. Choose **Try again** to reconnect.

If you press a light's power button as Achroma reconnects, a delayed update from the previous connection cannot change or cancel that press.

As each bulb reports, its state comes in from the orb down, in about half a second. With **Reduce motion** on, the ring stays still and the state fades in. A hidden window or panel skips this and updates immediately.

To start Achroma when you log in, turn on **Open at login** in Settings (Cmd+,). Started that way, Achroma sits in the menu bar without opening its window. It does not connect to any bulb until you open the panel or the window. Opening Achroma again from Finder or a launcher brings the window up.

`achroma-cli` drives the bulb from a terminal without the UI. See [docs/architecture.md](docs/architecture.md).

## Pairing a bulb

The bulb accepts a new Bluetooth pairing only while it is discoverable:

1. In the Philips Hue app, open **Settings → Voice Assistants → Amazon Alexa** (or **Google Home**) and tap **Make Discoverable**.
2. Close the Hue app so the phone releases the bulb.
3. Connect from Achroma and accept the macOS pairing prompt.

The phone stays paired. A factory reset also opens pairing, but it removes the bulb from the phone.

## More than one light

Open the lights sidebar with the button at the left of the title bar and choose **Add a light**. Each bulb needs its own pairing, as above. With two or more lights, the sidebar lists them and the window shows the one you select. The menu bar panel gives each light a switch. **All lights** controls them together: brightness, color, and effects reach the lights that are on, and power and scenes reach all of them.

While the window or the panel is open, Achroma holds every light you added, so the phone's Hue app cannot reach them until Achroma has let go.

While the window or panel is open, Achroma uses one Bluetooth scan to look for all missing bulbs. It tries to reconnect as soon as it sees each bulb again. Automatic retries on sight are at least 20 seconds apart for each bulb.

## Protocol notes

The bulb exposes its controls under GATT service `932c32bd-0000-47a2-835a-a8d455b859dd`. Characteristic UUIDs follow the pattern `932c32bd-XXXX-47a2-835a-a8d455b859dd`:

| XXXX | Meaning | Format |
|---|---|---|
| 0002 | Power | 1 byte, `00` off, `01` on |
| 0003 | Brightness | 1 byte, 1 to 254 |
| 0004 | Color temperature | uint16 LE mireds, `ffff` while in color mode |
| 0005 | Color | two uint16 LE, x and y scaled by 0xFFFF, `ffffffff` while in white mode |
| 0007 | Combined state and effects | TLV list, readable and notifying |

All reads and writes require an encrypted, bonded connection. macOS rejects discovery of one unrelated characteristic, so discovery must be limited to the service above.

Protocol details come from [HueBLE](https://github.com/flip-dots/HueBLE) (MIT) and were confirmed against a real bulb.

## License

[MIT](LICENSE).

Achroma is an independent project, not affiliated with or endorsed by Philips or Signify. Philips Hue and Hue are trademarks of Signify.
