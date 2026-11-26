# Faces

Cobwebs can install seven faces, listed in `Catalogue.swift` with their
settings. Five live here; two are fetched from their own repositories because
they state no licence (see `thirdparty/NOTICE.md`).

| Face | Author | Licence | Here? |
| --- | --- | --- | --- |
| Notifications | Cobwebs | — | yes |
| Metronome | Cobwebs | — | yes |
| Coin Flip | Cobwebs | — | yes |
| Simple Notifications | cbnathanael | CC0-1.0 | yes |
| Little Battery | cbnathanael | CC0-1.0 | yes |
| Magic Eight Ball | cross3y3d | none stated | fetched |
| Metronome Supreme | Elementarsatz | none stated | fetched |

## How settings work

None of these faces except `Notifications` and `Simple Notifications` has a
runtime settings channel — a Forge face only receives bytes if it was written
to listen for them. So Cobwebs applies settings by **rewriting named constants
in the script before installing it**: `FaceParameter.patch` holds the exact
text to find and a template to put in its place.

Each anchor must match exactly once. If a face changes upstream and an anchor
stops matching, `FaceCustomizer` throws rather than installing a script with
settings silently ignored. `FaceCustomizer.validate` checks a source without
rewriting it, and the test suite runs it against every bundled face.

Settings with no patch are pushed over BLE while the face runs, so they change
without reinstalling.

Forge watchfaces that pair with the Cobwebs app. Load one in the
[Forge emulator](https://github.com/olleewatch/forge_emulator) with **Load
file**, then install it to Forge A or B.

## Notifications.js

Shows short `<APP> <Who>` labels pushed from the phone, holds the 3 most
recent, and scrolls back through them with the buttons.

| Input | Does |
| --- | --- |
| **A** | Next (older) notification |
| **A** hold | Replay the alert and scroll the one on screen |
| **L** | Previous (newer) notification |
| **L** hold | Clear the list |

The day digits show which of the three you're looking at — `1` is newest. The
index sits in the right-hand day digit because the left one lacks segments for
most characters. The weekday digits always show the slot name (`FA`/`FB`), so
they aren't available.

Background alerts need `Ollee.subscribe(E_BLE_RX)`, which `init()` does, and
the watch's Bluetooth left on. Then it beeps and flashes from any face, not
just this one.

### Wire protocol

Write to the Forge RX characteristic `C6FB0002`, **20 bytes maximum per
write**, one message per write, all ASCII. This channel is unframed — no length
prefix, no CRC — so don't reuse `Frame` from `OlleeProtocol` here.

| Message | Meaning |
| --- | --- |
| `CN<tone><urgent><label>` | New notification. tone `0`-`4`, urgent `0`/`1`, label ≤ 16 chars |
| `CSt<slot><pattern>` | Store a beep pattern in slot `0`-`4` |
| `CSr<n>` | Alert cycles per notification, `0`-`9` |
| `CSl<n><len>` | LED flashes per cycle `0`-`9`, flash length `0`-`9` in 50 ms units |
| `CSa<n>` | Cycles before returning to the idle view. `0` keeps the label up |
| `CSs<n>` | Scroll step, `1`-`9` in 50 ms units |
| `CSo<n>` | `0` sounds, flashes and shows together; `1` finishes the beeps first |
| `CT<slot>` | Play a tone slot now, store nothing |
| `CX` | Clear the list |

Example: `CN00X Joe Rogan`

Settings live in RAM, so push them again on reconnect — `Notifier.applySettings()`
does this.

### Beep patterns

One character per beep. Lowercase is `Ollee.beep()` (long), uppercase is
`Ollee.beepShort()`. The letter's position in the alphabet is the gap after it
in 50 ms steps, so `a` is no gap and `z` is 1250 ms.

`ggA` is two long beeps 300 ms apart, then a short one. Build these with
`TonePattern` rather than by hand.

**There is no pitch control.** The Ollee API offers `beep()` and `beepShort()`
and nothing else, so patterns vary rhythm and length, never note or tone.
Likewise the only light is `Ollee.led_on()`/`led_off()`; there's no separate EL
backlight call.

### Credit

The idea of encoding a beep pattern as one letter per beep, with the letter
giving the gap, is taken from `SimpleNotifications.js` in
[cbnathanael/OlleeTasker](https://github.com/cbnathanael/OlleeTasker). The code
here is independent.


## Metronome.js

Tempo, bar accent and subdivision, from the two buttons alone.

| Input | Does |
| --- | --- |
| **A** | Start / stop |
| **A** hold | Next field: tempo, beats per bar, subdivision |
| **L** | Step the selected field up one, wrapping at the top |
| **L** hold | Keep stepping, accelerating after a moment |
| **Tilt** | Tap tempo — tilt in time three or more times |

Main digits show the tempo and the beat within the bar (`120  3`); the day
digit shows the selected field (1 tempo, 2 beats, 3 subdivision); LAP is lit
while running and the colon marks the first subdivision of each beat.

The accent on beat one is `Ollee.beep()` and the other clicks are
`Ollee.beepShort()`, because the watch has two beep lengths and no pitch
control.

It opens **silent** — press A to start. Tap tempo is timed from the clock
rather than `button()`'s `millis`, which stops while the watch sleeps. Tilt is
a shortcut only: every setting is reachable with the buttons, since a user can
turn gestures off.

A running metronome needs a fast timer, which is the one case where that is the
feature rather than a mistake. It stops on `exit()` and never runs in the
background.

## CoinFlip.js

Heads or tails. Nothing to configure.

| Input | Does |
| --- | --- |
| **A** | Flip |
| **L** | Flip |
| **Tap** | Flip |

A short spin plays before the result, then a beep. The outcome comes from
`Ollee.hwRand()`. The result stays on screen when you leave and come back.

`HEAdS` and `tAILS` are spelled for a segment LCD — H, E, A, d, S, t, I and L
all read cleanly. Check the emulator's **Character set** panel before changing
them, since digit positions 4 and 6 remap some characters.
