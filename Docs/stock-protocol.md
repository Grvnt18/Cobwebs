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
