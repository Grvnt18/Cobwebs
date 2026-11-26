# Device settings

The settings the stock app's **Device Settings** screen controls, which Cobwebs
aims to control too. Modelled in `DeviceSettings.swift`.

**Status: 1 of 29 has a known command.** The name tag is `0x2F`, from an
independent implementation. Every other target byte is undiscovered, so none of
these can be written yet. The model exists so the UI can be built against a
stable shape, and so a capture session has a checklist.

## What is known about the command space

| Target | Function | Confidence |
| --- | --- | --- |
| `0x23` | Set clock | Observed from the stock app |
| `0x25` / `0x2B` | Beep write / read | Independent implementation |
| `0x2F` | Name tag | Independent implementation |
| `0x39`, `0x3D`–`0x41` | Forge slots and install | Decompiled, unverified |

Replies come back at `target + 0x20`. The settings commands are most likely in
the gaps: `0x24`, `0x26`–`0x2A`, `0x2C`–`0x2E`, `0x30`–`0x38`, and `0x42` up.

## The one structural question

With 29 settings and a byte of target space, there are two plausible designs:

1. **One target per setting.** Simple; a capture of each toggle gives you each
   command directly.
2. **A settings block.** One command writes a packed structure. More likely
   than it sounds for a device like this.

This matters a great deal for implementation. If it is a block, Cobwebs must
**read the current settings, change one field, and write the whole thing
back** — otherwise toggling one setting silently resets the other 28. The first
capture will settle it: if flipping two different toggles produces the same
target with different payloads, it is a block.

## Capture plan

Framing is known, so decoding is mechanical: find `00 LEN AA 55`, skip the
2-byte CRC, byte 6 is `0x02`, byte 7 is the target, the rest is payload.

Capture with PacketLogger on a Mac (Additional Tools for Xcode, plus the iOS
Bluetooth logging profile), or an nRF52840 dongle with Wireshark on Linux.

Flip **one setting at a time**, pausing a few seconds between, so each frame is
unambiguous. Suggested order, most useful first:

1. **Bluetooth always on** — the one that decides whether Cobwebs can reach the
   watch unattended. Everything else is less useful without it.
2. **Audio mute** — a clean boolean, good for identifying the toggle shape.
3. **Time format** — a three-way choice, so it shows how non-booleans encode.
4. **Auto sleep period** — a duration.
5. **Nightly deep sleep** — a time of day.
6. **Name tag** — change it and confirm the frame really is `0x2F`. This is the
   control: a known answer to check the method against.
7. Then the rest, in whatever order you care about.

Toggle each one twice, on and off, so you can see which byte carries the value.

## Practical notes from the stock app

- **The watch's Bluetooth is off** in these screenshots — hence the "Timed out"
  banner, and with **Bluetooth always on** disabled, every connection needs the
  radio switched on at the watch by hand first. **Bluetooth triple tap** is off
  too, so that shortcut is unavailable. Worth enabling both before any probing
  session, or `ollee_probe.py` will simply time out and look broken.
- **EL Bluetooth Safe Mode** exists because the EL backlight can interrupt
  Bluetooth. Leave it on, and do not press LIGHT during a face install.
- **Face timeout disable** is worth turning on while testing a face, or the
  watch walks back to the Clock face after three minutes.
- **Gestures** and **Motion** can both be turned off by the user, which is
  exactly why a face must never make a gesture the only route to a feature.
- **Audio mute** silences `Ollee.beep()`, so it silences notification alerts too.
- **Night mode DND** runs sunset to sunrise, so the watch knows a location from
  somewhere — which may mean there is a location-push command to find as well.

## Testing a discovered command

```
./venv/bin/python Tools/ollee_probe.py raw AA:BB:CC:DD:EE:FF 2f "00 45 72 69 73"
```

`raw` sends any target with any payload and prints the reply as hex, text and
decimal. It asks for confirmation first unless you pass `--yes`.

## A warning about sweeping

Since replies arrive at `target + 0x20`, sweeping all 256 targets would
enumerate the command surface in minutes. Don't do it blind. Somewhere in that
space are plausibly a factory reset and a firmware-update entry, and both would
likely accept an empty payload — which is exactly what a sweep sends. Sweep
only after a capture has shown the table's shape.
