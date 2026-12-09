# The stock protocol

What the official app's commands are, as far as anyone outside Ollee knows.

**Source and standing.** Almost all of this comes from
[RepoRanger-wq/ollee-customizer](https://github.com/RepoRanger-wq/ollee-customizer),
a third-party firmware research project. They verified it by running archived
firmware in an emulator with mocked registers — byte layouts and arithmetic are
credible; some semantics are annotated, some are explicitly open. Their
snapshot is **HW 01.05.00, FW 00.01.10, September 2026**. Treat it as a strong
lead to confirm, not as vendor documentation.

The framing is the one Cobwebs already uses: `00 LEN AA 55 CRC16 02 TARGET …`,
replies on `target + 0x20`.

## Commands

| Target | Purpose | Payload / reply |
| --- | --- | --- |
| `0x23` | Set time reference: epoch, offset, milliseconds | reply `0x43` |
| `0x24` | Read local time and offset | reply `0x44`, 8 bytes LE: epoch seconds, signed offset |
| `0x25` | Write alarm | exactly 33 bytes; byte 8 set to `01` previews the sound |
| `0x2A` | Read version | reply `0x4A`, 36 bytes: 32 identification, then **battery millivolts** as u32 big-endian at offsets 32–35 |
| `0x2B` | Read alarm data | 32 bytes |
| `0x2E` / `0x2F` | Read / write name tag | six bytes, space padded |
| `0x32` | **Read configuration** | **15 bytes — the device settings block** |
| `0x33` | **Write configuration** | byte 3 bit `0x10` is audio mute |
| `0x36` | Write face list | exactly 108 bytes |
| `0x37` | **Read face list** | 108 bytes: 18 records of 6 — ID, canBeDisabled, isDisabled, canBeOrdered, isFavorite, order |
| `0x38` | Remote button press | 3 bytes. `00 03 00` goes to Clock, `00 00 01` is LIGHT, `00 00 03` is a long LIGHT |
| `0x3A` | Weather forecast | 41 bytes: five records of day, month, signed °C high, low, UV in the upper nibble and condition in the lower |

The dispatcher recognises **29 targets, `0x20`–`0x3C`**.

## Do not send these

| Target | Why |
| --- | --- |
| `0x20` | Reset and control behaviour, including a branch that **loops indefinitely** |
| `0x21` | **Enters the firmware updater**, changes device state and resets |
| `0x33` | Writes the settings block. Safe only after reading `0x32` and changing one bit |
| `0x36` | Rewrites the whole face list |

Their own warning: *"Unknown opcodes and control payloads should not be blindly
probed."* That is the specific reason not to sweep the target space.

## Settings are one packed block

`0x32` returns 15 bytes and `0x33` writes them. So writing any single setting
means **read, change one bit, write back** — and their note spells out the
hazard: *"Never write a stale saved settings snapshot."* Reconnecting and
pushing settings you cached an hour ago would silently revert everything the
user changed on the watch meanwhile.

One observed payload, with audio mute as byte 3 bit `0x10`:

```
00 06 71 90 00 00 00 05 FF 4A FF 00 00 00
```

That is 14 bytes in their note against a stated 15-byte block, which is
exactly the sort of thing to check against your own watch rather than trust.

## The faces

22 fixed runtime descriptors, IDs 0–21. The face list exposes **18 faces, IDs
4–21**. **Clock is ID 4. Weather is ID 20.** Sunrise/Sunset sits at 21.

Each 6-byte record is ID, canBeDisabled, isDisabled, canBeOrdered, isFavorite,
order — so reading `0x37` gives the full list of stock faces, which ones are
enabled, and their order. That is the authoritative answer to "what faces does
this watch have", and it can be read from the Steam Deck.

There is **no executable face-upload mechanism** in these commands. Reordering
and enabling stock faces is configuration; new on-watch behaviour is Forge.

## A conflict worth resolving

This research says the dispatcher stops at `0x3C`. Cobwebs' Forge install path,
recovered from Pulse, uses `0x39` and `0x3D`–`0x41` — and `0x40`/`0x41` are
past that limit. Their `0x3D` is also their own extension, not stock.

The likely explanation is simply **age**: this snapshot is FW 00.01.10 from
September 2026, and Forge is Beta 2. Newer firmware probably extends the
dispatcher for the Forge commands.

Running `ollee_probe.py slots` settles it. If the slot reads answer, the
install path exists on your firmware and the dispatcher has grown.

## The accelerometer

**ST LIS2DUX12 family**, identified from firmware reading register `0x0f` and
requiring identity `0x47`.

- Three axes, ±2/4/8/16 g, output rates 1.6–800 Hz. Firmware observed using
  1.6 Hz and 25 Hz ultra-low-power modes
- Hardware FIFO, a finite-state-machine engine and a machine-learning core —
  none exposed
- Internal events `0x1c` movement/wake and `0x1d` inactive, already computed in
  firmware. These are internal event ids, **not** BLE commands
- Double tap is decoded by the driver and **explicitly ignored** by the stock
  handler
- No gyroscope, and no established off-wrist signal
- *"We do not yet have an installed general motion telemetry command"* — the
  data exists in firmware with no route out over BLE

So the useful request to Ollee is not "add an accelerometer API" but **"expose
the movement and inactivity events the firmware already computes"**, which is a
much smaller ask.

Their own sleep work reached the same architecture we did independently:
record summaries on the watch, analyse on the host, do not claim sleep stages.
Their recorder stores 16-byte records at a 30-second cadence — elapsed seconds,
observation count, quality flags, mean and peak successive-axis difference in
mg, and mean X/Y/Z — which is a sound format to copy if the signal ever
becomes available.

---

# Confirmed on hardware, 1 December 2026

First run against a real watch: **`00:80:E1:27:C2:8B`, "Ollee Watch"**. The OUI
`00:80:E1` is STMicroelectronics, which fits the ST accelerometer and the STM32
flash layout in the research.

**All six stock commands answered.** The framing, CRC and reply convention are
confirmed on hardware — everything Cobwebs was built on top of is real.

## Where this firmware differs from the research

The research snapshot was HW 01.05.00 / FW 00.01.10. This watch reports
`02.02.0000.01.13`, and several structures have grown:

| | Research | This watch |
| --- | --- | --- |
| Settings block | 15 bytes | **17 bytes** |
| Face list | 18 records, 108 bytes | **21 records, 126 bytes** |
| Face IDs | 4–21 | **4–24** |
| Dispatcher | stops at `0x3C` | **`0x39`–`0x41` answer**, so it was extended for Forge |

So the face-ID labels taken from the research (Clock 4, Weather 20, Sunrise 21)
should be treated as unconfirmed on this firmware: three faces were added and
the numbering may have moved.

## The error reply

An unsupported request is answered on **target `0x01`**, not by silence:

```
request  02 3D 03          read slot 3's name
reply    02 01 3D 00 00 00 05
```

The payload carries the offending target and an error code. **Code 5** appears
to mean out of range. Worth knowing: a timeout means the watch never heard you,
while a `0x01` reply means it heard you and declined.

## There are three Forge slots, not four

A, B and C answer. **Slot 3 returns error 5**, so Forge D does not exist here
even though the reference app's code names four. That matches its UI, which
shows three.

Slot names come back as 20 bytes padded with spaces on the right. The name tag
from `0x2E` is padded on the **left** — `"  Eris"` — so the two fields align
differently.

## Observed payloads

**Version `0x2A`**, 36 bytes: a 32-byte identification string then battery
millivolts, big-endian.

```
DEADBEEF02.02.0000.01.13DEADBEEF   00 00 0b 37   = 2871 mV
```

The `DEADBEEF` either side is padding around the version string.

**Settings `0x32`**, 17 bytes — now mapped, see below:

```
00 36 fb 25 00 00 00 78 ff 00 ff 00 00 00 00 58 00
```

Byte 3 was `0x25`, with the audio-mute bit `0x10` clear, which matched the
watch. With the block two bytes longer than the research's, treat every other
offset as unmapped until a diff proves it.

**Alarms `0x2B`**, 33 bytes — the research said 32.

**Time `0x24`**, 8 bytes little-endian: local-equivalent epoch, then signed
offset in seconds.

**Probe `0x39`** answers `00 2d`, meaning not yet known.

## Mapping the settings without a packet capture

The `config` subcommand makes this a Steam Deck job:

```
ollee_probe.py config <ADDRESS> --save before
# change ONE setting in the Ollee app, then quit it
ollee_probe.py config <ADDRESS> --diff before
```

It prints which bytes moved and which bits within them. PacketLogger is no
longer needed for this.

One setting per read is 22 handovers. `ollee_probe.py plan` cuts that to
**five** by flipping a different group each round: each setting appears in a
unique combination of rounds, so one bit signature identifies it. Record each
round with `config --round N` and finish with `solve`.


# The settings block, mapped

Mapped on 1 December 2026 by flipping a different group of toggles in each of
five rounds and matching each bit's signature. **All 22 booleans resolved**,
and audio mute landed on byte 3 bit `0x10` — exactly where the research
predicted from 15-byte firmware, which is a good sign for the rest of it.

| Byte | Bit | Setting |
| --- | --- | --- |
| 0 | `0x01` | Night mode DND |
| 0 | `0x02` | EL Bluetooth Safe Mode |
| 0 | `0x08` | Screen saver |
| 1 | `0x01` | Backlight tilt |
| 1 | `0x02` | Bluetooth chime |
| 1 | `0x08` | Step count accuracy mode |
| 1 | `0x20` | Bluetooth triple tap |
| 1 | `0x40` | Favorite glance |
| 1 | `0x80` | Alarm flip snooze |
| 2 | `0x04` | Heart rate tilt |
| 2 | `0x08` | Animations |
| 2 | `0x10` | Hold for home |
| 2 | `0x20` | Bluetooth always on |
| 2 | `0x40` | Events — Counter enable |
| 2 | `0x80` | Events — Stopwatch enable |
| 3 | `0x01` | Motion |
| 3 | `0x02` | Face timeout disable |
| 3 | `0x04` | Temperature |
| 3 | `0x08` | Gestures |
| 3 | `0x10` | Audio mute |
| 3 | `0x20` | Step count chime |
| 3 | `0x40` | Auto sleep |

The grouping is tidy, which is reassuring: the booleans occupy the first four
bytes and nothing crosses into byte 4.

## Still unmapped

Nine bits in the first four bytes that no toggle claimed — `0`:`0x04`, `0x10`,
`0x20`, `0x40`, `0x80`; `1`:`0x04`, `0x10`; `2`:`0x01`, `0x02`. Some were set
in the observed block, so they mean something.

**Bytes 4 to 16** hold the non-booleans: nightly deep sleep time, auto sleep
period, time format, the LIGHT button, backlight brightness, the power
profile. The observed block had `0x78` at byte 7, `0xff` at 8 and 10, and
`0x58` at byte 15. Those are the next thing to diff, one at a time, since they
are not booleans and the grouped method does not apply.

## Polarity is not yet proven

The mapping says which bit, not which way round. Comparing the first read
against the Device Settings screenshots, four disagreed: EL Bluetooth Safe
Mode, Step count accuracy, Heart rate tilt and Gestures all read `0` where the
screenshots showed them on.

Two explanations, and they need telling apart before anything is written:
either those screenshots were simply out of date, or some bits are stored
inverted. One read with the app open beside it settles it.


# Beyond the settings block

`Docs/app-surface.md` inventories what else the official app controls —
alarms, the daily-alarm slots, timer presets, weekday names, world time,
location and tide, the steps goal and pulsometer. None of those commands are
mapped yet, and together they are what an all-in-one still has to cover.

Two findings from those screens are worth repeating here. The app's Forge
screen shows **three slots**, confirming the error-5 result from the other
direction. And the watch plays **RTTTL melodies with a selectable instrument**
for alarms, so the hardware has pitch even though Forge faces do not.

---

# Second hardware session, 3 December 2026

## Installing works — with the slot in the right byte

The first real install, Coin Flip to Forge C, transferred all eight chunks and
the face ran. But its **code landed in Forge A**, while the name "Coin" and
version 1.2 landed on Forge C.

The cause: the first byte of every `0x41` chunk is **the slot**, and Cobwebs
sent `0`. Name (`0x3E`) and version (`0x40`) carry the slot too, but the watch
files the script by the chunk's byte alone. Fixed in both the probe and the
Swift, with a regression test that every chunk names its slot.

Each chunk is acknowledged with `[done, next index hi, next index lo]`; the last
one answers `01 00 00`. Cobwebs now requires that final `01`, and the probe reads
every slot's name before and after an install and shows what changed.

## Settings writes work

`0x33` is acknowledged and takes effect — the watch went silent with audio mute
on and beeped again with it off. But **a read straight after the write returns
the old block**. A fresh connection a few seconds later showed the new value.
Verification now waits a second and re-reads, up to five times.

## The error codes

| Code | Meaning |
| --- | --- |
| 5 | Out of range — slot 3 |
| 10 | No such command |
| 11 | **The command exists, but needs a payload** |

Code 11 is the useful one: it marks a real command we have not yet learned to
call. And since everything from `0x44` up returns 10, the dispatcher on this
firmware ends at `0x43`.

## What the survey found

Asked with an empty payload, `0x22`–`0x4F`:

| Target | Reply | What it is |
| --- | --- | --- |
| `0x27` | 4 bytes, `40` | History record count |
| `0x28` | 16 bytes | **A history record** — see below |
| `0x2C` | `01 00 00 00`, later `00 0f 00 00` | Unknown read; it changes |
| `0x2D` | acknowledged, no data | **An action** — likely the beep heard during the survey |
| `0x30` | `00 00 13 88 14` | **Steps goal 5000 and pulsometer beats 20**, matching the app |
| `0x35` | 18 bytes | **World time offset −8 h and the weekday names `MOTUWETHFRSASU`**, matching the app |
| `0x3C` | 220 bytes | **The databank**: 10 entries of 22 bytes; entry 1 is type `00` (note), text `KICK ASS` |
| `0x22` `0x29` `0x31` `0x34` `0x3B` `0x42` `0x43` | code 11 | Real commands that need a payload |
| `0x26` | error naming `0x23` | Answers as the time command. Leave alone |

Reads and writes come in pairs, as `0x32`/`0x33` and `0x2E`/`0x2F` already did:
`0x30`/`0x31` activity settings, `0x35`/`0x34` time display, `0x3C`/`0x3B`
databank.

### History

**`0x28` is a queue, and reading it is destructive.** Each request returns the
oldest record and removes it, whatever index is sent; `0x27` counted 22, then
0 after they were read, and an empty queue answers with error code 7. Records
read by anything but the Ollee app never reach Apple Health, so the probe's
`history` command warns, asks first, and saves every record to
`~/ollee-history.csv`. A Cobwebs app that reads history takes over the Apple
Health sync and must write every record it pops.

```
00 00 00 01 | 6b 16 3d 50 | 6b 16 4b 60 | 00 00 0d 51
kind 1        Mon 05:00     -> 06:00      3409
```

The first field is the **kind**, not an index. Each hour has two records:

| Kind | Overnight | Morning walk | Reading |
| --- | --- | --- | --- |
| 0 | 30, 32, 43 | 645 | **Steps** |
| 1 | 3058, 3130, 3409 | 1968 | Never above 3600: **seconds of something per hour** — stillness, wear or sleep |

Kind 1 is the more interesting one for sleep: it was highest in the small
hours and dropped when walking. It is still hourly. A partial bucket
(23:41 → 00:00) appears where the watch's hour was interrupted.

`0x29` needs a payload and may acknowledge or clear history after a sync, so
nothing sends it.

### Databank

`0x3C` returns the app's **Databank** tab: 10 entries of 22 bytes each. Byte 0
is the entry type (`00` = note), then up to 20 ASCII characters, then zero
padding. The one entry in use is the note "KICK ASS", matching the app.

`0x3B` is the write. It needs a payload; whether it takes the whole 220-byte
bank or one indexed entry is what `databank-test` finds out, writing
`COBWEBS` into the last empty entry and restoring the bank afterwards.

**The custom chime command is still unfound.** Candidates are `0x22`, `0x42`
and `0x43` (all need a payload); a PacketLogger capture of the app's Custom
Alarm Chime screen settles it if guessing does not.

### Alarms, decoded

The 33-byte `0x2B` reply lines up with the app's Alarms screen:

```
01 00 00 | 06 32 | 36 | 00 | 05 | 01 00 00 ff | 07 00 00 0c  0b 12 00 06  ...  | 02
           06:50   days  snooze period              daily 1: 07:00 off, chime 12
```

- Main alarm at **06:50**, snooze **off**, period **5** minutes, which matches.
- Repeat days as a bitmask with bit 0 Sunday. The first session read `0x3E`,
  Monday to Friday as the app showed; this one read `0x36`, which drops
  Wednesday. Worth checking whether that changed in the app.
- Five daily slots of four bytes — hour, minute, enabled, chime: 07:00 then
  four at 11:18, all off, chimes 12, 6, 8, 7, 5. That is exactly the app's
  Blocks, Indy, Dinosaur, Galactic, Plumber list.
- Four bytes after the period, and the final `02`, are still unknown.

## Timing

**Watchdog: 200 seconds**, not 180. The 120-second keep-alive sits comfortably
inside it.

**Reconnect: 24 to 44 seconds**, mean 32, with one attempt not finding the
watch at all. On Linux that includes BlueZ rediscovering the device, so it
overstates what iOS would see. The advertising interval separates the watch's
share from the scanner's.

If it held on iOS, letting the link drop in the background would make
notifications arrive half a minute late. Hence the most important open
question: **does data sent by the watch reset the watchdog?** If it does, a
face sending a heartbeat every two minutes keeps the link up indefinitely, and
iOS never has to reconnect. `Faces/Heartbeat.js` and the `heartbeat`
subcommand test exactly that.

## Third hardware session (7 Dec)

- **Slot fix confirmed.** Heartbeat to A, then Coin Flip to C: both ran and A
  was untouched. Every chunk now carries its slot byte.
- **`0x31` writes activity settings**: steps goal 5000 → 5001 → 5000, each
  acknowledged and read back.
- **`0x2D`** acknowledges with no payload and made no visible or audible change.
- **History is a destructive queue** (above).
- **No empty-payload read holds the custom chime** after one was sent from the
  app: neither its text nor a note pattern showed in any reply.
- Advertising: only two advertisements seen in 60 s on Linux, 4 s apart, so
  inconclusive.

### Session 3 (7 Dec, afternoon)

- **`0x3B` writes the whole 220-byte databank.** `COBWEBS` went into entry 9
  and showed on the watch. The restore write got no reply the first time,
  probably because the Databank was open on the watch; writes now retry and
  the prompt says to leave the Databank first.
- **Alarm byte 6 is the main Alarm Chime**: `02` Westminster → `00` Classic,
  matching the app's list order (Classic, Breeze, Westminster, Retro, Wire…).
  It was wrongly labelled snooze.
- Alarm bytes 9–11 went from `00 00 ff` to `f0 ff ff` after the hourly chime
  was changed in the app. Plausibly one bit per hour; the next rounds test it.
- Backlight tilt (settings byte 1, `0x01`) went off in the same window; that was
  done by hand for testing, so it says nothing about the app. Cobwebs still
  reads, modifies and writes the whole block.
- The history count went 1 → 0 when the app connected: the Ollee app pops the
  queue too.

## Write map

`session4` (and `write-tests`) exercise every write not yet proven on
hardware. Each reads first, writes, reads back, and asks what the watch
showed. The wearer's own settings are put back; the databank is not, since
write, overwrite and clear-to-blank are the features.

| Target | Test | Restored |
| --- | --- | --- |
| `0x23` set time | a minute ahead, then right; three candidate layouts | set right |
| `0x2F` name tag | `COBWEB`, then the original | yes |
| `0x25` alarms | unchanged; byte 8 cleared; Westminster preview; daily 5 minute +1 | yes |
| `0x34` time display | world time +1 h | yes |
| `0x36` face list | unchanged, then one stock face hidden | yes |
| `0x38` remote button | LIGHT, then go to Clock | n/a |
| `0x3A` weather | a five-day forecast, layout guessed | n/a |
| `0x42`, `0x43` | slot byte `03`: code 5 would mean they take a Forge slot | n/a |
| `0x3B` databank | write, overwrite, types 1–3, clear | no, by design |

Backlight tilt was turned off by hand for testing, not by the app.

## Session 4 results (7 Dec, evening)

**Alarms: the read and write layouts differ.** `0x25` takes the first 8 bytes
of the `0x2B` read, then a **play-now byte**, then read bytes 8–31; the read's
last byte (custom chime instrument) is not part of the write. Writing a read
back verbatim shifted everything after byte 8 by one and scrambled the daily
alarms (two of them ended up ON at 18:00). `repair` puts them back; the probe
now encodes writes with `alarm_write_payload()`.

The `0x2B` read, mapped from the Ollee app:

| Byte | Meaning |
| --- | --- |
| 0 | main alarm on |
| 1 | hourly chime on |
| 2 | snooze on |
| 3, 4 | main alarm hour, minute |
| 5 | days: bit 1 Mon … bit 6 Sat, bit 7 Sun |
| 6 | alarm chime, ring number (table below) |
| 7 | snooze period, minutes |
| 8–10 | hourly chime hours, bit *n* = hour *n*, little-endian (`ff 1f 00` = 12 AM–12 PM) |
| 11 | `ff` so far |
| 12–31 | five daily alarms: hour, minute, on, chime |
| 32 | custom chime instrument (2 → 7 when set to E. guitar) |

**Ring numbers** (byte 6 and each daily alarm's chime byte) follow the app's
Alarm Chime list top to bottom, with Custom, which the app lists first, stored
as 15. The nine numbers seen on the watch before the list was read (0, 2, 4,
5–8, 12, 15) all match it.

| # | Ring | # | Ring | # | Ring | # | Ring |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 0 | Classic | 4 | Wire | 8 | Dinosaur | 12 | Blocks |
| 1 | Breeze | 5 | Plumber | 9 | Superman | 13 | Ghosts |
| 2 | Westminster | 6 | Indy | 10 | Tequila | 14 | Sand |
| 3 | Retro | 7 | Galactic | 11 | Beethoven | 15 | Custom |

**Play-now works:** byte 8 = 1 with chime 2 played Westminster. Any ring can be
previewed, which is how the app's "Try chime" works.

**Writes are sometimes dropped,** usually the first after the link has sat
idle while the wearer looks at the watch. Every write is now verified by
reading back and retried.

| Write | Result |
| --- | --- |
| `0x34` time display | stores and reads back; the wearer saw no change on the watch |
| `0x36` face list | stores and reads back; hiding face 5 worked, the restore was dropped (fixed by retry, `repair`) |
| `0x38` remote button | go-to-Clock works; LIGHT did nothing (likely EL Bluetooth Safe Mode) |
| `0x3A` weather | acknowledged, the Weather face shows **SYNC**: the guessed layout is wrong |
| `0x42` | `[03]` → code 5: **takes a Forge slot** |
| `0x43` | `[03]` → code 11: wants a longer payload |
| `0x3B` databank | write and overwrite work |

**Databank types change the first character.** Type 0 shows the text;
type 1 showed `PEYPE 1`, type 2 `LEYPE 2`, type 3 `NEYPE 3` — the first
letter is replaced by a type marker (P, L, N). The display shows six
characters (`SPIDERS` → `SPIDER`).

The app's type menu is **none, phone, list, note, reminder, password**, and
the type-1 test entry showed as *phone* in the app, so the byte is the menu
index:

| Byte 0 | App type | Watch marker |
| --- | --- | --- |
| 0 | none | (text only) |
| 1 | phone | P |
| 2 | list | L |
| 3 | note | N |
| 4 | reminder | session 6 checks |
| 5 | password | session 6 checks |

Alarm on/off states as read on 7 Dec are the wearer's own choices.

### The app's settings menus (9 Dec)

Option lists exactly as the app shows them, top to bottom. Values in bold
were set on the watch when the screenshots were taken.

| Setting | Options |
| --- | --- |
| Time format | **Toggle**, AM/PM, 24H (Toggle: ALARM on the Clock face switches) |
| Weekday display | **Weekday**, Month name, Month number, Toggle |
| Weekday format | two letters per day, Monday first (`0x35` bytes 4–17) |
| Nightly deep sleep | **Off**, 0:00, 1:00 … 23:00 |
| Auto sleep period | **5**, 10, 30, 60, 120 seconds |
| Favorite shortcut | **Hold L**, Double Press L |
| LIGHT button | Hold only, 1, 2, 3, 5, 10 seconds, **Toggle** |
| Backlight brightness | **Max**, Level 3, Level 2, Level 1, Off |
| Alarm volume | **Max**, Level 6 … Level 1, Off |
| Hourly chime and timer volume | Max, Level 6, Level 5, **Level 4** … Level 1, Off |
| System sounds volume | Max, Level 2, **Level 1**, Off |
| Snooze period (alarm byte 7, minutes) | 3, 5, **10**, 15, 30 |
| Name tag | six characters; hold ALARM on the Clock face to see it |
| Pulsometer target beats (`0x30` byte 4, the count itself) | 5, 10, **20**, 30 |
| Steps goal (`0x30` bytes 0–3, u32 big-endian) | free number, **5,000** |
| Temperature units | Fahrenheit / Celsius; shown in the app, not yet seen in a read |

Leads from the 7 Dec read `02 1f 3b 0d | 00 00 00 05 ff 00 ff 00 00 00 00 98 00`:

- Byte 0 `0x02`: **EL Bluetooth Safe Mode is on**, which explains why the
  remote LIGHT (`0x38 00 00 01`) did nothing.
- Byte 7 `05` = Auto sleep period 5 seconds, so likely seconds as-is.
- Bytes 8 and 10 `ff`: Nightly deep sleep "Off" and LIGHT "Toggle" are the
  likely owners.
- Byte 15 `98` may pack the volumes.

Session 6's settings rounds change two pickers per app visit, to targets whose
old → new values cannot be confused under either encoding (menu index or the
value itself), and the probe names the byte for each.

Other app-side settings not yet located: Location & Tide (a location and a
lunitidal interval the app sends), World time (the World Time face, `0x34`),
Sync clock now (`0x23`).

### Session 6 results (9 Dec)

**Settings block `0x32`, picker bytes** — decoded from the app's menus:

| Byte | Setting | Encoding |
| --- | --- | --- |
| 7 | Auto sleep period | seconds (`05` → `3c` for 5 → 60 s) |
| 12 | Backlight brightness | menu index, Max = 0 (`00` → `01` for Max → Level 3) |
| 14 | Nightly deep sleep | 0 = off, else hour + 1 (`0e` = 13:00) |
| 15 | Volumes | bits 0–2 alarm, 3–5 hourly/timer, 6–7 system; menu index, Max = 0 |
| 16 | Weekday display | menu index (`02` = Month number) |

Byte 15 went `98` → `9c` → `8c` → `4c` as alarm Max → Level 3, hourly
Level 4 → Level 6, system Level 1 → Level 2: every step matches.

Tentative bits: byte 0 `0x10` set when Favorite shortcut went to Double
Press L; byte 2 `0x01` cleared when LIGHT went Toggle → 5 seconds (the
duration itself was not found). Changing the auto sleep period also turned
the Auto sleep switch on (byte 3 `0x40`). **Time format did not move any
byte**: the next run repeats it from the Time Settings page.

**Power profile is a preset, not a setting:** choosing another one flipped
Night mode DND on, Motion off, Auto sleep off and deep sleep off, and stored
nothing of its own.

**`0x2C` is the timer:** `00 0a 00 00` with the app showing 00 h 10 min
00 s, so hours, minutes, seconds, then one byte still unknown (perhaps
Interval timer mode). Earlier reads `01 00 00 00` (1 hour) and `00 0f 00 00`
(15 minutes) fit. The Timer tab also has "Start timer from app", "Interval
timer mode" and five interval presets (1, 3, 1, 3 and 1 minutes, the last
called "Interval Stop"); where those live is not yet known.

**`0x38` remote buttons** are three bytes, one per button, A, M, LIGHT;
1 = short press, 3 = long press. `00 01 00` pressed M (next face),
`03 00 00` held A (the wearer saw Bluetooth come on), `00 03 00` holds M
(home). `01 00 00` and `00 02 00` showed nothing. LIGHT stays dark while EL
Bluetooth Safe Mode is on.

**Confirmed on the watch:** the name tag write (hold ALARM on the Clock
face), the weekday names (`C3` on a Wednesday from `A1B2C3…`), and the world
time offset (the World Time face moved an hour).

**Databank types 4 and 5:** the app showed the texts with the first letter
replaced, `Reype 4` and `Seype 5`, and listed both under a password subtype.
Screenshots to follow; the per-entry clear worked for all three entries.

**`0x23` set time:** 8, 10 and 12 bytes all return code 11. The probe now
tries 8–24 bytes with the correct time, so nothing it sends can set a wrong
clock, and checks UTC against local.

**Snapshots:** just after connecting, the watch can ignore 20+ requests in a
row. Snapshots now wait 1.5 s and re-ask anything silent; a silent read is
never reported as a change.

**Faces:** face 21, a favourite, was hidden by the Deck and was showing
again before the settings visits; either the app or the firmware refuses to
hide a favourite. To check against the faces video.

**Custom chime:** sending a new melody changed no readable byte; changing the
instrument changed alarm byte 32. The melody upload command is still unknown,
with `0x43` the best candidate; a capture of the app settles it, as it does
the weather layout.
