# Cobwebs

An iOS companion for the [Ollee Watch](https://www.olleewatch.com) that installs
Forge watchfaces over Bluetooth LE, without going through the Ollee app.

`OlleeProtocol` is a platform-agnostic Swift package: the wire format, the
request/reply session, and the slot read and install sequences. It has no
CoreBluetooth dependency, so it builds and tests on Linux as well as Apple
platforms. The app layer supplies a CoreBluetooth transport.

## The app

```
brew install xcodegen
xcodegen generate
open Cobwebs.xcodeproj
```

`project.yml` is the source of truth; the `.xcodeproj` is generated, not
committed, so it never conflicts and CI builds what you build. Four screens —
Watch, Faces, Alerts, Settings — in three switchable monochrome themes.
Deployment target is iOS 16, which App Intents requires.

## Shipping

```
git tag v0.1.0 && git push origin v0.1.0
```

Tagging runs the **release** workflow: XcodeGen, archive with automatic signing
against an App Store Connect API key, then export straight to TestFlight. The
build number comes from the run number, so it always rises. Four repository
secrets and the details are in `Docs/shipping.md`.

## Status

Protocol layer and notification pipeline written. **141 tests passing on Swift
5.10.1 / Linux.**

**The protocol is confirmed on hardware.** On 1 December 2026 a real watch
answered the probe and all six stock commands: framing, CRC and the reply
convention all work. Three Forge slots exist, not four. See the hardware
section of `Docs/stock-protocol.md`.

Still unverified: the CoreBluetooth layer has never been compiled, and no
install or notification has been written to the watch yet.

Two independent channels:

| Channel | Service | Use |
| --- | --- | --- |
| Nordic UART | `6E400001-…` | Framed command channel. Installing faces, reading slots |
| Forge | `C6FB0001-…` | Unframed byte pipe to a running face. Notifications |

## The protocol

The watch exposes two BLE services:

| Service | Purpose |
| --- | --- |
| `6E400001-…` (Nordic UART) | System command channel. The only install path |
| `C6FB0001-…` (Forge) | Data channel to a face that is already running. Not an install path |

Frames on the command channel:

```
[0..1] length (big endian) = payload.count + 6
[2]    0xAA
[3]    0x55
[4..5] CRC-16/CCITT-FALSE over bytes[6...]
[6]    0x02        command
[7]    target
[8...] payload
```

The watch answers each request on `target + 0x20`. Notifications arrive in
MTU-sized pieces that do not respect frame boundaries, so the receive path
buffers until a complete length-prefixed frame is available.

| Target | Payload | Reply | Purpose |
| --- | --- | --- | --- |
| `0x39` | *(empty)* | `0x59` | Probe. No answer means something else holds the link |
| `0x3D` | `[slot]` | `0x5D` | Read slot's face name |
| `0x3E` | `[slot, name × 20]` | `0x5E` | Set face name, ASCII, space padded to exactly 20 |
| `0x3F` | `[slot]` | `0x5F` `[major, minor]` | Read installed version |
| `0x40` | `[slot, major, minor]` | `0x60` | Set version |
| `0x41` | `[0, idxHi, idxLo, totalHi, totalLo, data…]` | `0x61` | Script chunk, 200 data bytes max |

Slots are `0…3` = Forge A/B/C/D. Scripts cap at 8158 bytes, which is 41 chunks.

Install order: probe, read version, bump the minor, set name, set version, then
stream chunks.

## Notifications

iOS gives no third-party app access to other apps' notifications, so Cobwebs
can't mirror them the way an Android companion does. What works instead is the
iOS **Message** personal automation trigger (Shortcuts, Automation, Create
Personal Automation, Message), set to Run Immediately with running-when-locked
allowed. It calls the `SendToOllee` App Intent, which pushes a label to
`Faces/Notifications.js` over the Forge channel.

```
Message arrives -> Shortcuts automation -> SendToOllee intent
               -> Forge write C6FB0002 -> Notifications.js -> beep, flash, label
```

App names are abbreviated on the phone (`Gmail` -> `GML`, `Messenger` -> `TXT`,
`Snapchat` -> `SNAP`) so more of the sender fits the 16-character label budget.
The table is toggleable and overridable per app; unknown apps fall back to their
first four letters. See `AppAbbreviations`.

Alert behaviour is configurable through `AlertSettings`: five beep-pattern
slots, repeat cycles, LED flash count and length, scroll speed, how many cycles
before the display returns to idle, and whether the beeps finish before the LED
and label appear. See `Faces/README.md` for the wire protocol.

The link drops often — when the watch sleeps, when the Ollee app takes it, and
whenever the watch's radio is off. `ResilientForgeChannel` and `DeliveryQueue`
mean a notification arriving during any of that is queued and delivered later
rather than lost: persisted across app termination, expiring, bounded, and
capped per flush so a long disconnection does not produce twenty buzzes. See
`Docs/connection-reliability.md`.

The trigger fires on iMessage and SMS only — iOS ships no general notification
trigger, so WhatsApp, Slack and email can't drive it.

## Faces and settings

`Catalogue` lists eight installable faces with typed, range-checked settings.
Cobwebs' own Notifications, Sonnerie, Metronome and Coin Flip, plus Simple Notifications and Little Battery (CC0,
shipped in `Faces/thirdparty/`) and Magic Eight Ball and Metronome Supreme
(no licence stated, so fetched from their own repositories rather than
redistributed).

Most of these faces have no runtime settings channel, so `FaceCustomizer`
applies settings by rewriting named constants in the script before install.
Anchors must match exactly once or it throws, which keeps an upstream change
from silently producing a face whose settings do nothing. See
`Faces/README.md`.

## The stock protocol

`Docs/stock-protocol.md` collects what is known of the official app's command
set — configuration block, face list, name tag, alarms, time, battery — mostly
from third-party firmware research rather than vendor documentation. Most of it
is readable from a Steam Deck with `ollee_probe.py stock`, no capture needed.

## Device settings

`DeviceSettings` models the 29 settings the stock app's Device Settings screen
controls, grouped as it groups them, with their types and value domains.

Settings are **one packed 17-byte block**: `0x32` reads it, `0x33` writes it
whole. So changing one setting is read, change a bit, write back — and writing
a block cached earlier would silently revert anything changed on the watch
since. `ConfigBlock` carries the time it was read and `ConfigWriter` refuses
one older than 30 seconds, so that mistake cannot be made by accident.

**All 22 boolean settings are mapped**, confirmed on hardware. The pickers and
times in bytes 4 onwards are not. `ConfigWriter` refuses to write any bit that
has not been confirmed, so the unmapped ones cannot be touched by accident.

## Usage

```swift
let session = WatchSession(transport: myCoreBluetoothTransport)
let installer = FaceInstaller(session: session)

for slot in try await installer.readAllSlots() {
    print(slot.slot.label, slot.name, slot.version?.description ?? "-")
}

try await installer.install(script: minifiedJS, name: "Dice", to: .b) { step in
    print(step)
}
```

To talk to the watch, conform to `WatchTransport`: write to the NUS RX
characteristic, and forward TX notifications to the handler. Splitting writes
across several GATT operations is fine — the watch reassembles the stream.

## Testing

```
swift test
```

141 tests, green on Swift 5.10.1. CI runs them on Linux and macOS, type-checks
the iOS-only targets with xcodebuild, and checks the watchface still parses and
fits the watch's script limit.

`MockWatch` in the test suite simulates the watch: it parses requests, answers
on `target + 0x20`, splits replies into 20-byte notifications to exercise
reassembly, and can be told to stay silent on chosen targets to exercise
timeouts.

## Caveats

- **Nothing here has touched real hardware.** The protocol was recovered by
  decompiling a third-party Android companion app, and the framing and CRC were
  then cross-checked byte-for-byte against an independent implementation. The
  install sequence itself is unverified against a watch.
- **`OlleeBluetooth` has never been compiled.** It sits behind
  `#if canImport(CoreBluetooth)`, so a Linux build skips it entirely — the
  passing test count says nothing about it. The macOS CI job is what will first
  type-check it.
- **Running the tests found three bugs that reasoning had missed**, all in
  `WatchSession` and `FaceVersion`: a version bump wrapping 255 to 0 through
  `&+`, a reply dropped when it arrived before the write call returned, and
  notifications processed on unordered Tasks so one frame's pieces could reach
  the reassembler backwards. The last would have shown up on real hardware as
  intermittent timeouts. All three now have regression tests.
- The reference implementation reserves slot C for its own companion face. This
  package does not reserve anything, so decide in the UI which slots a user may
  overwrite.
- Installing while the Ollee app is connected will fail at the probe: the watch
  holds one link at a time.
- `Faces/Notifications.js` **has** been exercised, against a mock watch in
  JavaScript: alerts, scrolling, the 3-slot ring buffer, button navigation,
  settings parsing, malformed writes, off-screen delivery and timer cleanup.
  The Swift encoders were then driven through that same face parser to confirm
  both halves agree on the wire format. Neither has met real hardware.

## Requirements

Swift 5.5, iOS 15, macOS 12. The protocol layer needs only Foundation.
