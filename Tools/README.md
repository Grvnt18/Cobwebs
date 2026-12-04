# Tools

## The quick way

```
./venv/bin/python ollee_probe.py session <ADDRESS>
```

Runs everything below in order — services, stock reads, slots, a command
survey, the first settings write, an optional face install and the timing
tests — asking you only when it needs your eyes or ears. Everything, including
your answers, goes into one file, `~/ollee-report-<date>.txt`. If the watch's
radio drops mid-run it offers a retry rather than failing every later stage.

## facetests/

Runs every face against a simulated watch — the two beep lengths, the LED, the
digits, the 4 timer slots and a clock the tests drive. Needs only Node:

```
node Tools/facetests/run.js
```

62 checks over Notifications, Metronome and Coin Flip, plus a pass that builds
labels exactly as the Swift encoders do and feeds them through the real face
parser, to confirm both halves agree on the wire format.

`watch.js` is the simulator; `run.js` is the suite. CI runs it on every push.

## ollee_probe.py

Validates the protocol against real hardware with no Swift, Xcode or Apple
device involved. Every frame is printed in hex, so when the watch disagrees you
can see exactly where.

Doing this first means a later failure in `OlleeLink` is a CoreBluetooth
problem, not a protocol problem.

### Setup

```
python3 -m venv venv && ./venv/bin/pip install bleak
```

Then use `./venv/bin/python` in place of `python3`. On SteamOS don't use
`pacman` — the root filesystem is read-only and a venv in your home directory
avoids the whole problem.

### Before you start

The watch holds **one** BLE link. Turn Bluetooth **off** on your phone, and
**quit** the Ollee app rather than backgrounding it. If the probe gets no
answer, that is almost always why.

### The four steps

```
python3 ollee_probe.py selftest
```
Checks the framing against the same vectors the Swift suite asserts. Needs no
watch and no bleak. Run it first: if this fails, nothing else is worth trying.

```
./venv/bin/python ollee_probe.py scan
```
Lists nearby devices strongest-first, flagging any that advertise the command
channel, the Forge channel, or solicit ANCS. Read-only.

```
./venv/bin/python ollee_probe.py gatt AA:BB:CC:DD:EE:FF
```
Dumps every service and characteristic with its properties, reports the ATT
MTU, and says whether the install and notification paths exist. Read-only.

Watch for whether RX offers `write` (with response) or only
`write-without-response` — `OlleeLink` assumes the former.

```
./venv/bin/python ollee_probe.py slots AA:BB:CC:DD:EE:FF
```
Probes `0x39`, then reads the name and version of Forge A–D. Read-only: the
watch is not changed. If all four answer, the framing, CRC and reply
convention are confirmed on hardware.

```
./venv/bin/python ollee_probe.py stock AA:BB:CC:DD:EE:FF
```
Reads the stock protocol: version and battery voltage, the watch clock and its
offset, the name tag, the 15-byte settings block, the full face list and the
alarm data. Read-only, and the most informative single command in the tool —
the face list alone answers what faces the watch has, which are enabled and in
what order. See `Docs/stock-protocol.md`.

### Mapping the settings block

Flipping one setting per read is 22 handovers. Flipping a different group each
round identifies them all in five, because each setting appears in a unique
combination of rounds:

```
./venv/bin/python ollee_probe.py plan
```

It prints exactly which settings to flip in each round. Then, per round: flip
those, quit the Ollee app, and record it:

```
./venv/bin/python ollee_probe.py config <ADDRESS> --round 1
```

```
./venv/bin/python ollee_probe.py solve
```

`solve` matches each moved bit to the setting whose round signature matches.
Pickers and times are not booleans, so do those few with `--save` / `--diff`.

All 22 toggles are already mapped, so `config` now prints them by name:

```
./venv/bin/python ollee_probe.py config <ADDRESS>
```

And one can be changed, with the block read, one bit moved, written and read
back to verify:

```
./venv/bin/python ollee_probe.py set <ADDRESS> gestures on
```

It refuses if the read-back does not match what it sent.

```
./venv/bin/python ollee_probe.py install AA:BB:CC:DD:EE:FF Faces/CoinFlip.js --slot B --name Coin
```
The first operation that **writes**. Runs the whole sequence: probe, read the
version, bump it, set the name, set the version, stream 200-byte chunks.
Refuses slots beyond A and B unless you pass `--force`, since the reference
implementation only ever writes those two. `--strip` drops comments to fit the
8158-byte limit (the emulator's Terser is authoritative; this is just enough
for testing).

```
./venv/bin/python ollee_probe.py notify AA:BB:CC:DD:EE:FF "X Joe Rogan"
```
Writes a `CN` notification to the Forge channel and listens for anything the
face sends back. The face must be loaded and listening for `E_BLE_RX`.
`--raw` sends the text with no header, for faces with their own protocol.

```
./venv/bin/python ollee_probe.py raw AA:BB:CC:DD:EE:FF 2e
```
Sends any target and payload and prints the reply as hex, text and decimal.
Four targets are refused without `--force`: `0x20` (loops forever), `0x21`
(enters the firmware updater), `0x33` and `0x36` (overwrite settings and the
face list wholesale).

### What each step settles

| Step | Answers |
| --- | --- |
| selftest | the framing here matches the Swift |
| scan | whether the channels are advertised; ANCS solicitation |
| gatt | both services exist; characteristic properties; MTU |
| slots | framing, CRC and replies work on hardware; how many slots are real; whether the link is free |
| install | the install targets are right, and chunk reassembly works |
| notify | the notification path reaches a running face |
