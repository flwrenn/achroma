# Achroma

A native macOS app for controlling Philips Hue Bluetooth bulbs directly from a Mac, with no Hue Bridge.

Achroma talks to the bulb over Bluetooth Low Energy with CoreBluetooth. It covers power, brightness, white color temperature, full color, and the bulb's built-in effects, from a main window and a menu bar panel.

## Status

Early development. Tested against one LCA012 (Hue White and Color Ambiance) bulb on firmware 1.164.2.

## Pairing a bulb

The bulb accepts a new Bluetooth pairing only while it is discoverable:

1. In the Philips Hue app, open **Settings → Voice Assistants → Amazon Alexa** (or **Google Home**) and tap **Make Discoverable**.
2. Close the Hue app so the phone releases the bulb.
3. Connect from Achroma and accept the macOS pairing prompt.

The phone stays paired. A factory reset also opens pairing, but it removes the bulb from the phone.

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
