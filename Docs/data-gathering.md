# Data gathering plan

What we still need to learn, which machine answers it, and in what order.

Goal: Cobwebs does everything the Ollee app and the Forge emulator do, plus
notifications. That means three bodies of knowledge — timing, the stock
command set, and the Forge back end — and only the first two need hardware.

## Before any session

On the **watch**: turn Bluetooth on, and enable **Bluetooth always on** and
**Bluetooth triple tap** in the Ollee app. Without advertising, nothing
reconnects and every tool just times out.

On the **phone**: quit the Ollee app rather than backgrounding it, except for
the capture sessions, which need it running. The watch talks to one app at a
time.

Don't press LIGHT during a transfer: the EL backlight can interrupt Bluetooth,
which is why **EL Bluetooth Safe Mode** exists.

---

# Part 1 — Steam Deck: timing and protocol

```
cd ~/Cobwebs && git pull
python3 -m venv venv && ./venv/bin/pip install bleak
python3 Tools/ollee_probe.py selftest
```

## 1.1 Does the hardware match our assumptions

```
./venv/bin/python Tools/ollee_probe.py scan
./venv/bin/python Tools/ollee_probe.py gatt <ADDRESS>
./venv/bin/python Tools/ollee_probe.py slots <ADDRESS>
```

Answers: are both services present; does RX take write-with-response; what is
the MTU; does the framing work on hardware; **are there three Forge slots or
four** (the firmware names four, the reference app shows three with one
locked); and whether the watch solicits **ANCS**, which would give iOS
notifications with no app at all.

## 1.2 The watchdog — measure it, don't assume it

The vendor says 3 minutes of silence. Check it:

```
./venv/bin/python Tools/ollee_probe.py watchdog <ADDRESS> idle
```

Connects, probes once, then stays silent and times the drop. Takes a few
minutes. Expect roughly 180 s.

```
./venv/bin/python Tools/ollee_probe.py watchdog <ADDRESS> reset --at 90
```

Probes 90 s into the silence, then waits again. If the drop comes ~180 s after
*the probe* rather than after connecting, a write really does reset the timer.

```
./venv/bin/python Tools/ollee_probe.py watchdog <ADDRESS> hold --interval 120 --minutes 10
```

Confirms our 120 s default actually holds the link. If it drops, lower it and
try again.

## 1.3 Recovery — the number that decides iOS behaviour

```
./venv/bin/python Tools/ollee_probe.py watchdog <ADDRESS> advertising
./venv/bin/python Tools/ollee_probe.py watchdog <ADDRESS> reconnect --count 5
```

On iOS we deliberately let the link drop in the background, so **every
background notification costs one reconnect**. These two measure that cost:
how soon the watch advertises again, and how long connect-to-first-reply takes.

A second or two means the design works. Fifteen means notifications will feel
broken and we should reconsider.

## 1.4 Writing

```
./venv/bin/python Tools/ollee_probe.py install <ADDRESS> Faces/CoinFlip.js --slot B --name Coin
./venv/bin/python Tools/ollee_probe.py notify <ADDRESS> "X Joe Rogan"
```

First writes. Confirms the install sequence and that the Forge channel reaches
a running face.

---

# Part 2 — Mac: what the stock app knows

PacketLogger (Additional Tools for Xcode) plus the iOS Bluetooth logging
profile; reboot the phone after installing it. Decoding is mechanical: find
`00 LEN AA 55`, skip the CRC, byte 6 is `0x02`, byte 7 is the target.

Capture **one thing at a time**, pausing a few seconds between, and keep a
written log of the order.

## 2.1 The idle pattern — do this first, it is free

Connect the stock app and **leave it completely alone for 5 minutes**.

Answers: does the stock app send keep-alives, how often, and what command does
it use? That is the authoritative keep-alive, better than our probe guess. If
it sends nothing and survives, the watchdog works differently than described.

## 2.2 Device settings

In the order from `device-settings.md`, flipping each twice:

1. Bluetooth always on
2. Audio mute
3. Time format
4. Auto sleep period
5. Nightly deep sleep
6. Name tag — the control, since we believe it is `0x2F`

The first two settle the structural question: **same target with different
payloads means it is one packed settings block**, and writing any single
setting then means read, modify, write back.

## 2.3 The commands we have no other route to

7. **Databank** — set an entry. The highest-value unknown: it would let
   Cobwebs feed any face, including stock ones, with no custom face.
8. **Activity history** — open the steps screen and let it sync. The Android
   app writes to Health Connect, so a read-history command exists.
9. **Time sync** — should show `0x23`; another control.
10. **Alarms** — set one.
11. **Face order / favourite face** — if the app exposes it.

## 2.4 Leave alone

**Firmware update.** Capturing it is safe; replicating it is not. Cobwebs
should send people to the stock app for that, which also gives the one-app-at-
a-time constraint a clean answer.

---

# Part 3 — No hardware needed

The Forge back end is already documented in the emulator's own source, so this
needs no capture at all:

- Firebase project `ollee-watch-beta`, Firestore
- `users/{uid}/forgeApps/{name}` — your uploaded faces
- `storeApps/{slug}` with the script at `release/current` — the App Store
  catalogue
- `storeSubmissions/{uid}_{slug}_{major}_{minor}` — review workflow

So browsing and installing App Store faces, and uploading your own, can be
built against the Firebase REST API with the public config in
`forgeUpload.js`. Minifying in-app is plausible via JavaScriptCore running
Terser, which is what the emulator uses.

---

# What each part unlocks

| Part | Unlocks |
| --- | --- |
| 1.1–1.2 | Confidence the protocol and keep-alive are right |
| 1.3 | Whether background notifications are viable on iOS at all |
| 1.4 | Face install and notifications working end to end |
| 2.1 | The real keep-alive, replacing our guess |
| 2.2 | The 29 device settings |
| 2.3 | Databank, activity history, alarms — the stock app's own features |
| 3 | The Forge store and upload, without reverse engineering anything |

---

# The app's three looks

All monochrome — no hue anywhere, so contrast and weight do the work. Switch
between them in Settings and judge them on the device.

| | Feel | Field | Type | Edges |
| --- | --- | --- | --- | --- |
| **LCD** | Like the watch | Pale grey-green | Rounded, heavy | Boxy, 3 pt, visible borders |
| **Paper** | Like a printed page | White | System, light weights | Square, hairline rules only |
| **Terminal** | Like a console | Near-black | Monospaced throughout | Thin, `[ BRACKETED ]` headings |

Each has a light and dark variant and follows the system setting. The tokens
live in `App/Sources/Theme.swift`: background, surface, ink, inkDim, line,
emphasis, corner radius, border width and three fonts. Adding a fourth is a
single case in `Theme.Kind` plus one entry in `Theme.of`.

`emphasis` is deliberately pure black or pure white rather than a colour, so
the one thing that matters on a screen stands out without breaking the scheme.
