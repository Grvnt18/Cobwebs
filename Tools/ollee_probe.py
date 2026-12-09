#!/usr/bin/env python3
"""Ollee Watch protocol prober.

Validates the Cobwebs protocol against real hardware without Swift, Xcode or
an Apple device in the way. Every frame is printed in hex, so when something
disagrees you can see exactly what.

    python3 ollee_probe.py scan
    python3 ollee_probe.py gatt    AA:BB:CC:DD:EE:FF
    python3 ollee_probe.py slots   AA:BB:CC:DD:EE:FF
    python3 ollee_probe.py install AA:BB:CC:DD:EE:FF Faces/CoinFlip.js --slot B --name Coin
    python3 ollee_probe.py notify  AA:BB:CC:DD:EE:FF "X Joe Rogan"

scan, gatt and slots only read. install and notify write.

The watch holds one link at a time: turn Bluetooth off on your phone first,
and quit the Ollee app rather than backgrounding it.

Needs bleak:  python3 -m venv venv && ./venv/bin/pip install bleak
"""

import argparse
import asyncio
import os
import sys


def _bleak():
    """Imported on demand, so the framing and selftest work without bleak."""
    try:
        from bleak import BleakClient, BleakScanner
    except ImportError:
        sys.exit("bleak is not installed. Run:\n"
                 "  python3 -m venv venv && ./venv/bin/pip install bleak\n"
                 "then use ./venv/bin/python instead of python3.")
    return BleakClient, BleakScanner

# ---------------------------------------------------------------- constants

NUS_SERVICE = "6e400001-b5a3-f393-e0a9-e50e24dcca9e"
NUS_RX      = "6e400002-b5a3-f393-e0a9-e50e24dcca9e"   # phone -> watch
NUS_TX      = "6e400003-b5a3-f393-e0a9-e50e24dcca9e"   # watch -> phone
FORGE_SERVICE = "c6fb0001-a37d-40ac-89be-887d25e1f5b3"
FORGE_RX      = "c6fb0002-a37d-40ac-89be-887d25e1f5b3"
FORGE_TX      = "c6fb0003-a37d-40ac-89be-887d25e1f5b3"
ANCS_SERVICE  = "7905f431-b5ce-4e99-a40f-4b1e122d00d0"

T_PROBE        = 0x39
T_READ_NAME    = 0x3D
T_SET_NAME     = 0x3E
T_READ_VERSION = 0x3F
T_SET_VERSION  = 0x40
T_CHUNK        = 0x41

# Stock commands. See Docs/stock-protocol.md; community research, not vendor
# documentation, so everything here is a hypothesis until the watch answers.
T_VERSION   = 0x2A   # -> 0x4A, 36 bytes, battery millivolts at 32..35 BE
T_ALARMS    = 0x2B   # -> 0x4B, 32 bytes
T_NAME_READ = 0x2E   # -> 0x4E, six bytes space padded
T_CONFIG    = 0x32   # -> 0x52, the 15-byte settings block
T_FACES     = 0x37   # -> 0x57, 108 bytes, 18 records of six
T_TIME      = 0x24   # -> 0x44, 8 bytes LE: epoch seconds, signed offset
T_ERROR     = 0x01   # the watch's error reply: [target, 00 00 00, code]

ERROR_CODES = {
    5: "out of range",
    10: "no such command",
    11: "command exists but needs a payload",
}

# Never send these. 0x20 has a branch that loops forever; 0x21 enters the
# firmware updater and resets the watch; the rest overwrite state wholesale.
FORBIDDEN = {
    0x20: "reset/control, including a branch that loops indefinitely",
    0x21: "enters the firmware updater and resets the watch",
    0x33: "writes the whole settings block; read 0x32 first",
    0x36: "rewrites the whole face list",
    0x29: "needs a payload and may acknowledge or clear activity history",
}

# Face ids 4-21 exist; only a few are named with any confidence.
FACE_NAMES = {4: "Clock", 20: "Weather", 21: "Sunrise/Sunset"}

SLOTS = ["A", "B", "C", "D"]
MAX_SCRIPT = 8158
CHUNK_BYTES = 200
NAME_BYTES = 20
FORGE_MAX_WRITE = 20

# ------------------------------------------------------------------ framing

def crc16(data: bytes) -> int:
    """CRC-16/CCITT-FALSE: poly 0x1021, init 0xFFFF, no reflection, no xor-out."""
    crc = 0xFFFF
    for byte in data:
        crc ^= (byte & 0xFF) << 8
        for _ in range(8):
            crc = ((crc << 1) ^ 0x1021) & 0xFFFF if crc & 0x8000 else (crc << 1) & 0xFFFF
    return crc


def frame(target: int, payload: bytes = b"") -> bytes:
    """[len:2][AA][55][crc:2][0x02][target][payload], len = payload + 6."""
    inner = bytes([0x02, target]) + payload
    length = len(payload) + 6
    check = crc16(inner)
    return bytes([length >> 8 & 0xFF, length & 0xFF, 0xAA, 0x55,
                  check >> 8 & 0xFF, check & 0xFF]) + inner


def parse(buf: bytes):
    """Return (target, payload, consumed) or (None, None, 0) if incomplete."""
    if len(buf) < 8:
        return None, None, 0
    length = buf[0] << 8 | buf[1]
    if not (6 <= length <= 600):
        return None, None, -1          # implausible: resync
    total = length + 2
    if len(buf) < total:
        return None, None, 0
    if buf[2] != 0xAA or buf[3] != 0x55:
        return None, None, -1
    if crc16(buf[6:total]) != (buf[4] << 8 | buf[5]):
        return None, None, -1
    return buf[7], buf[8:total], total


def hx(data: bytes) -> str:
    return " ".join(f"{b:02x}" for b in data)


def printable(data: bytes) -> str:
    return "".join(chr(b) if 32 <= b < 127 else "." for b in data)

# ------------------------------------------------------------------ session

class Link:
    """Request/reply on the command channel, with the reply buffered in order."""

    def __init__(self, client, verbose=True):
        self.client = client
        self.verbose = verbose
        self.buffer = bytearray()
        self.frames = asyncio.Queue()
        self.write_limit = FORGE_MAX_WRITE
        self.last_error = None

    def _on_notify(self, _sender, data: bytearray):
        if self.verbose:
            print(f"    <- notify {len(data):3d}B  {hx(bytes(data))}")
        self.buffer += data
        while True:
            target, payload, used = parse(bytes(self.buffer))
            if used == 0:
                return
            if used < 0:
                # Bad length or CRC: drop a byte and try to resynchronise.
                del self.buffer[0]
                continue
            del self.buffer[:used]
            self.frames.put_nowait((target, bytes(payload)))

    async def start(self):
        await self.client.start_notify(NUS_TX, self._on_notify)
        try:
            # bleak reports the 23-byte default until the MTU is acquired, so
            # ask first or every write looks capped at 20 bytes.
            acquire = getattr(self.client, "_acquire_mtu", None)
            if acquire is not None and self.client.mtu_size <= 23:
                try:
                    await acquire()
                except Exception:
                    pass
            self.write_limit = max(20, self.client.mtu_size - 3)
        except Exception:
            pass
        print(f"  write limit {self.write_limit} bytes per GATT write")

    async def request(self, target: int, payload: bytes = b"", timeout: float = 5.0):
        out = frame(target, payload)
        want = (target + 0x20) & 0xFF
        if self.verbose:
            print(f"  -> 0x{target:02X} {len(payload):3d}B payload  {hx(out)}")

        self.last_error = None
        while not self.frames.empty():
            self.frames.get_nowait()

        for start in range(0, len(out), self.write_limit):
            await self.client.write_gatt_char(NUS_RX, out[start:start + self.write_limit],
                                              response=True)
        try:
            while True:
                got_target, got_payload = await asyncio.wait_for(self.frames.get(), timeout)
                if got_target == T_ERROR and got_payload:
                    bad = got_payload[0]
                    code = got_payload[-1] if len(got_payload) > 1 else None
                    meaning = ERROR_CODES.get(code, "unknown code")
                    print(f"  <- ERROR for 0x{bad:02X}: code {code} ({meaning})")
                    self.last_error = code
                    return None
                if got_target == want:
                    print(f"  <- 0x{got_target:02X} ok  payload {hx(got_payload) or '(empty)'}"
                          f"  {printable(got_payload)!r}" if got_payload else
                          f"  <- 0x{got_target:02X} ok  (no payload)")
                    return got_payload
                print(f"  <- 0x{got_target:02X} (not the 0x{want:02X} expected, ignoring)")
        except asyncio.TimeoutError:
            print(f"  <- no reply to 0x{target:02X} within {timeout}s")
            return None


# ------------------------------------------------------------ chime hunt
#
# The app picks preset rings, sets an instrument and uploads a custom melody.
# Whatever it stores, a read somewhere should change. Snapshot every safe read,
# let the person change one thing in the app, snapshot again, and diff.

SNAPSHOT_READS = [0x2B, 0x32, 0x2C, 0x30, 0x35, 0x2E, 0x37, 0x3C, 0x27]
# Commands that need a payload: an empty request is refused with code 11, so
# asking is inert, but a different refusal afterwards would be a clue.
SNAPSHOT_REFUSED = [0x22, 0x42, 0x43]


def _alarm_label(offset):
    names = {0: "main alarm on", 1: "hourly chime on", 2: "snooze on",
             3: "main alarm hour", 4: "main alarm minute", 5: "main alarm days",
             6: "alarm chime", 7: "snooze period", 8: "hourly hours 0-7",
             9: "hourly hours 8-15", 10: "hourly hours 16-23", 11: "unknown (ff)",
             32: "custom chime instrument"}
    if offset in names:
        return names[offset]
    if 12 <= offset < 32:
        slot, field = divmod(offset - 12, 4)
        return f"daily {slot + 1} " + ("hour", "minute", "on", "chime")[field]
    return "unknown"


SNAPSHOT_LABELS = {
    0x2B: _alarm_label,
    0x32: lambda o: SETTINGS_BYTES.get(o, f"settings bit byte {o}" if o < 4
                                       else f"settings picker byte {o}"),
    0x2C: lambda o: ("timer hours", "timer minutes", "timer seconds",
                     "timer byte 3 (interval mode?)")[o] if o < 4 else "",
}

# Settings picker bytes, mapped 9 Dec from the app's menus. Menu index means
# the position in the app's list, top = 0.
SETTINGS_BYTES = {
    7: "auto sleep period, seconds",
    12: "backlight brightness, menu index (Max = 0)",
    14: "nightly deep sleep: 0 = off, else hour + 1",
    15: "volumes: bits 0-2 alarm, 3-5 hourly/timer, 6-7 system (menu index, Max = 0)",
    16: "weekday display, menu index",
}


def decode_volumes(b):
    alarm = ["Max", "Level 6", "Level 5", "Level 4", "Level 3", "Level 2", "Level 1", "Off"]
    system = ["Max", "Level 2", "Level 1", "Off"]
    return (f"alarm {alarm[b & 7]}, hourly/timer {alarm[(b >> 3) & 7]}, "
            f"system {system[b >> 6]}")


def _setting_names(byte, mask):
    """Mapped settings whose bit is in `mask` of settings byte `byte`."""
    return [name for name, (b, m) in CONFIG_MAP.items() if b == byte and m & mask]


def snapshot_targets():
    unknown = [t for t in range(0x22, 0x50)
               if t not in KNOWN_TARGETS and t not in NEVER_SURVEY]
    return SNAPSHOT_READS + SNAPSHOT_REFUSED + unknown


async def take_snapshot(address, targets=None):
    """Every safe read, with an empty payload. Nothing here writes."""
    BleakClient, _ = _bleak()
    shot = {}
    print(f"Connecting to {address} ... (up to 30 s; if it waits longer, the "
          "phone still holds the watch: turn phone Bluetooth off)")
    async with BleakClient(address, timeout=30.0) as client:
        link = Link(client, verbose=False)
        await link.start()
        # Just after connecting the watch can ignore requests for a while
        # (9 Dec: 23 silent replies in a row), so wait a moment, then go
        # round again for anything that stayed silent.
        await asyncio.sleep(1.5)
        pending = list(targets or snapshot_targets())
        for attempt in range(3):
            for target in pending:
                reply = await link.request(target, b"", 2.5)
                if reply is not None:
                    shot[target] = ("data", bytes(reply))
                elif link.last_error is not None:
                    shot[target] = ("error", link.last_error)
                else:
                    shot[target] = ("silent", None)
                await asyncio.sleep(0.2)
            pending = [t for t in pending if shot[t][0] == "silent"]
            if not pending:
                break
            print(f"  {len(pending)} read(s) silent; asking again ...")
            await asyncio.sleep(2.0)
    return shot


def diff_snapshots(before, after):
    """Lines describing what moved; empty if nothing did."""
    lines = []
    for target in sorted(set(before) | set(after)):
        old, new = before.get(target), after.get(target)
        if old == new:
            continue
        if (old and old[0] == "silent") or (new and new[0] == "silent"):
            lines.append(f"0x{target:02X}: no answer on one side, not compared")
            continue
        name = KNOWN_TARGETS.get(target, "unknown")
        if old and new and old[0] == new[0] == "data":
            a, b = old[1], new[1]
            if len(a) != len(b):
                lines.append(f"0x{target:02X} {name}: length {len(a)} -> {len(b)}")
            label = SNAPSHOT_LABELS.get(target, lambda o: "")
            for i in range(max(len(a), len(b))):
                x = a[i] if i < len(a) else None
                y = b[i] if i < len(b) else None
                if x != y:
                    fx = "--" if x is None else f"{x:02x}"
                    fy = "--" if y is None else f"{y:02x}"
                    extra = f"  ({label(i)})" if label(i) else ""
                    if target == 0x32 and i < 4 and x is not None and y is not None:
                        names = _setting_names(i, x ^ y)
                        if names:
                            extra += "  = " + ", ".join(
                                f"{n} {'on' if y & CONFIG_MAP[n][1] else 'off'}"
                                for n in names)
                    bits = ""
                    if x is not None and y is not None:
                        bits = f"  bits {x:08b} -> {y:08b}"
                    lines.append(f"0x{target:02X} {name}: byte {i:3d}  {fx} -> {fy}{bits}{extra}")
            if printable(a) != printable(b):
                lines.append(f"0x{target:02X} as text: {printable(b)!r}")
        else:
            lines.append(f"0x{target:02X} {name}: {old} -> {new}")
    return lines


# The test tone: an octave up, a rest, the octave down. Unusual header values
# (d=8, o=6, b=123 = 0x7B) and notes that strictly climb then fall, so it shows
# up whether the watch keeps the text or a compiled form.
TEST_TONE = "cobwebs:d=8,o=6,b=123:c,d,e,f,g,a,b,c7,p,c7,b,a,g,f,e,d,c"
# The replacement: down first, slower, lower, longer notes. Every header value
# and every note differs, so a round that swaps one for the other moves
# exactly the bytes that hold the melody.
TEST_TONE_2 = "spiders:d=4,o=5,b=88:c6,b,a,g,f,e,d,c,p,c,d,e,f,g,a,b,c6"


def _runs(values, rising):
    """(start, end) of strictly monotonic runs, end exclusive."""
    runs, start = [], 0
    for i in range(1, len(values) + 1):
        if i == len(values) or not (values[i] > values[i - 1] if rising
                                    else values[i] < values[i - 1]):
            runs.append((start, i))
            start = i
    return runs


def scale_signature(data, length=7):
    """Where a climb of `length`+ values meets a fall of `length`+, either way.

    Tries bytes and 16-bit values in both byte orders, at record strides of
    one to six values, because the compiled layout is unknown.
    """
    found = []
    for width in (1, 2):
        for order in ("big", "little")[: 1 if width == 1 else 2]:
            for stride in range(width, 7 * width):
                for phase in range(stride):
                    picks = range(phase, len(data) - width + 1, stride)
                    values = [int.from_bytes(data[i:i + width], order) for i in picks]
                    offsets = list(picks)
                    ups = [r for r in _runs(values, True) if r[1] - r[0] >= length]
                    downs = [r for r in _runs(values, False) if r[1] - r[0] >= length]
                    # Up then down is test tone 1; down then up is test tone 2.
                    for first, second in ((ups, downs), (downs, ups)):
                        for a in first:
                            for b in second:
                                if 0 <= b[0] - (a[1] - 1) <= 3:
                                    found.append((offsets[a[0]], width, order, stride))
    return sorted(set(found))


def melody_hits(shot, markers=(b"cobwebs", b"spiders")):
    hits = []
    for target, (kind, value) in shot.items():
        if kind == "data" and any(mk in value.lower() for mk in markers):
            hits.append(target)
    return hits


def report_tone(shot, title):
    """Look for a test tone already present in one snapshot."""
    hits = melody_hits(shot)
    if hits:
        print(f"  {title}: MELODY TEXT FOUND in "
              + ", ".join(f"0x{t:02X}" for t in hits))
    for target, (kind, value) in sorted(shot.items()):
        if kind != "data":
            continue
        for offset, width, order, stride in scale_signature(value)[:3]:
            print(f"  {title}: SCALE PATTERN in 0x{target:02X} at byte {offset} "
                  f"({width * 8}-bit {order}, every {stride} bytes)")
    for target, (kind, value) in sorted(shot.items()):
        if kind == "data":
            print(f"  {title}: 0x{target:02X} {len(value)}B  {hx(value)}")


CHIME_ROUNDS = [
    "Alarms > Alarm > Sound > Alarm Chime ...: Classic -> Westminster",
    "Alarms > Alarm > Sound > Hourly Chime: flip the switch (on/off)",
    "Hourly Chime dial: move the START handle ONE hour later",
    "Hourly Chime dial: move the END handle ONE hour earlier",
    "Settings (gear) > Custom Alarm Chime: replace it with test tone 2 below, Send",
    "Settings (gear) > Custom Alarm Chime: change only the instrument (not Pluck)",
    "Alarm Chime ...: pick the custom chime, if the list has one",
    "Alarms > Daily Alarm 1: pick a different ring",
]


async def _snapshot_with_retry(address, targets=None):
    while True:
        try:
            return await take_snapshot(address, targets)
        except Exception as exc:
            print(f"\n[snapshot failed: {type(exc).__name__}: {exc}]")
            again = _ask("Close the Ollee app, turn phone Bluetooth off, wake the "
                         "watch, then Enter to retry, or s to skip:")
            if again == "s":
                return None


SETTINGS_ROUNDS = [
    "Device Settings > Time format: change to another choice",
    "Device Settings > Time format: change to the remaining choice",
    "Device Settings > Auto sleep period: change it",
    "Device Settings > Nightly deep sleep: change the time",
    "Device Settings > LIGHT button: change what it does",
    "Device Settings > Backlight brightness: change it",
    "Device Settings > Power profile: change it",
    "Timer tab: change the timer length",
    "Settings > Activity and Health: change pulsometer beats",
    "Settings > Time: change any one setting there",
    "Device Settings: any other setting with a list or a number",
]


async def chime_hunt(address, rounds=None, title="CHIME HUNT", start=1,
                     first=None, targets=None, explain=None, during=None):
    """Guided rounds: change one thing in the app, see which bytes moved.
    `first` reuses a snapshot just taken; `targets` limits the reads."""
    rounds = list(rounds or CHIME_ROUNDS)[start - 1:]
    found = []
    if first is not None:
        previous = first
        print("Starting from the snapshot just taken.")
    else:
        print("Taking the starting snapshot (reads only).")
        previous = await _snapshot_with_retry(address, targets)
        if previous is None:
            return found
        report_tone(previous, "start")
    number = start - 1
    while True:
        number += 1
        if not rounds:
            extra = _ask("Planned rounds done. Type something else to change for one "
                         "more round, or Enter to finish:")
            if not extra:
                break
            rounds.append(extra)
        suggestion = rounds.pop(0)
        print("\n" + "-" * 60)
        if "  AND  " in suggestion:
            print(f"Round {number}. Make ALL of these changes in one visit:")
            for part in suggestion.split("  AND  "):
                print(f"    - {part}")
        else:
            print(f"Round {number}. Suggested change: {suggestion}")
        if "test tone 2" in suggestion:
            print(f"  Test tone 2: {TEST_TONE_2}")
        print("  1. Open the Ollee app and let it connect.")
        print("  2. Make every change listed and let the app send them to the watch.")
        print("  3. Swipe the Ollee app away. If the Deck then cannot connect,")
        print("     turn phone Bluetooth off too (and keep doing that).")
        print("  Note the old and new value as the app shows them, e.g. 12h -> 24h.")
        print("  Changed something else by mistake? Type what you really changed:")
        print("  every change is useful.")
        if "Timer tab" in suggestion:
            _media("SCREENSHOT: the Timer tab before AND after the change, "
                   "including the Presets / Intervals list")
        if during is not None:
            during(number)
        what = _ask("Type what you changed, old -> new (Enter = the suggestion, "
                    "s = skip this one, d = done):")
        if what == "d":
            break
        if what == "s":
            continue
        what = what or suggestion
        current = await _snapshot_with_retry(address, targets)
        if current is None:
            break
        changes = diff_snapshots(previous, current)
        print(f"\nRound {number}: {what}")
        if changes:
            for line in changes:
                print("  " + line)
        else:
            print("  nothing changed in any read")
        if explain is not None:
            explain(what, previous, current)
        hits = [t for t in melody_hits(current) if t not in melody_hits(previous)]
        if hits:
            print("  MELODY TEXT FOUND in " + ", ".join(f"0x{t:02X}" for t in hits))
        for target, (kind, value) in sorted(current.items()):
            old = previous.get(target)
            if kind != "data" or (old and old[0] == "data" and old[1] == value):
                continue
            for offset, width, order, stride in scale_signature(value)[:3]:
                print(f"  SCALE PATTERN in 0x{target:02X} at byte {offset} "
                      f"({width * 8}-bit {order}, every {stride} bytes): "
                      "probably the test tone, compiled")
        found.append((what, changes, hits))
        previous = current
        if _ask("Enter = next round, r = do this round again:") == "r":
            rounds.insert(0, suggestion)
            number -= 1
    print("\n" + "=" * 60)
    print(f"{title} SUMMARY")
    for what, changes, hits in found:
        print(f"  {what}")
        print(f"    {len(changes)} change(s)" + (", melody appeared in " + ", ".join(f"0x{t:02X}" for t in hits)
                if hits else ""))
    return found


async def cmd_settings_hunt(args):
    import datetime
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M")
    path = os.path.expanduser(f"~/ollee-settings-{stamp}.txt")
    screen = sys.stdout
    with open(path, "w") as report:
        sys.stdout = _Tee(screen, report)
        try:
            print(f"Ollee settings hunt {stamp}, watch {args.address}")
            await chime_hunt(args.address, SETTINGS_ROUNDS, "SETTINGS HUNT")
        finally:
            sys.stdout = screen
    print(f"\nReport saved: {path}")
    print("Send that file back.")


async def cmd_chime_hunt(args):
    import datetime
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M")
    path = os.path.expanduser(f"~/ollee-chimes-{stamp}.txt")
    screen = sys.stdout
    with open(path, "w") as report:
        sys.stdout = _Tee(screen, report)
        try:
            print(f"Ollee chime hunt {stamp}, watch {args.address}")
            await chime_hunt(args.address)
        finally:
            sys.stdout = screen
    print(f"\nReport saved: {path}")
    print("Send that file back.")



# ------------------------------------------------------------- write map
#
# One test per write command not yet proven on hardware. Each reads first,
# writes, reads back, and asks what the watch showed. Settings that belong to
# the wearer (name tag, alarms, time display, face list) are put back after.
# The databank is not restored: write, overwrite and clear are the features.

T_SET_TIME = 0x23
T_NAME_WRITE = 0x2F
T_ALARM_WRITE = 0x25
T_TIMEDISPLAY_READ = 0x35
T_TIMEDISPLAY_WRITE = 0x34
T_FACES_WRITE = 0x36
T_REMOTE = 0x38
T_WEATHER = 0x3A


async def _open(address):
    BleakClient, _ = _bleak()
    client = BleakClient(address, timeout=30.0)
    await client.__aenter__()
    link = Link(client, verbose=False)
    await link.start()
    return client, link


async def _read_until(link, target, want, tries=5):
    """Re-read until it equals `want`; the watch can lag a write by a moment."""
    got = None
    for _ in range(tries):
        await asyncio.sleep(1.0)
        got = await link.request(target, b"", 4.0)
        if got is not None and bytes(got) == want:
            return bytes(got), True
    return (bytes(got) if got is not None else None), False


def _verdict(ok):
    return "OK" if ok else "MISMATCH"


async def test_time(address):
    """0x23: set the clock one minute ahead, check, then set it right."""
    import time as _time
    client, link = await _open(address)
    try:
        now = await link.request(T_TIME, b"", 4.0)
        if now is None or len(now) < 8:
            sys.exit("0x24 did not answer, so the clock is not touched.")
        local = int.from_bytes(now[0:4], "little")
        offset = int.from_bytes(now[4:8], "little", signed=True)
        utc = _time.time()
        drift = local - (utc + offset)
        print(f"Watch clock vs this Deck: {drift:+.1f} s (offset {offset / 3600:+.2f} h)")

        mode = {"local": False}

        def payload(when, length):
            # The right time and offset first, so an accepted length can only
            # set the correct time; anything after is zero. 0x24 reports local
            # wall time, so 0x23 may want UTC or local: try UTC, check, switch.
            epoch = int(when + (offset if mode["local"] else 0))
            body = epoch.to_bytes(4, "little") + offset.to_bytes(4, "little", signed=True)
            return body + bytes(max(0, length - 8))

        async def drift_now():
            back = await link.request(T_TIME, b"", 4.0)
            if back is None or len(back) < 8:
                return None
            return int.from_bytes(back[0:4], "little") - (_time.time() + offset)

        # 8, 10 and 12 bytes all came back code 11 on 9 Dec. Find the length
        # it takes with the correct time, then prove it with a minute ahead.
        found = None
        for length in list(range(9, 25)) + [8]:
            ack = await link.request(T_SET_TIME, payload(_time.time(), length), 3.0)
            code = link.last_error
            print(f"  {length:2d} bytes: " + ("accepted" if ack is not None else
                                            f"code {code}" if code is not None else "silent"))
            if ack is not None or (code is not None and code != 11):
                found = length
                break
        if found is None:
            print("\nNo length from 8 to 24 was taken. The set-time command needs a "
                  "capture of the app's 'Sync clock now'.")
            return
        await asyncio.sleep(1.0)
        drift = await drift_now()
        print(f"\n{found} bytes taken; clock now {drift:+.0f} s from this Deck"
              if drift is not None else f"\n{found} bytes taken; no read back")
        if drift is not None and abs(drift) > 30:
            mode["local"] = True
            await link.request(T_SET_TIME, payload(_time.time(), found), 4.0)
            await asyncio.sleep(1.0)
            drift = await drift_now()
            print(f"  as local time instead: {drift:+.0f} s" if drift is not None else "")
        kind = "local" if mode["local"] else "UTC"
        print(f"Now one minute ahead ({kind} epoch + offset + zeros) ...")
        await link.request(T_SET_TIME, payload(_time.time() + 60, found), 4.0)
        await asyncio.sleep(1.0)
        ahead = await drift_now()
        print(f"  watch now {ahead:+.0f} s" + ("  -> 0x23 layout confirmed"
              if ahead is not None and 50 <= ahead <= 70 else "  -> not confirmed")
              if ahead is not None else "  no read back")
        print("Setting it right ...")
        await link.request(T_SET_TIME, payload(_time.time(), found), 4.0)
        await asyncio.sleep(1.0)
        error = await drift_now()
        print(f"Clock now {error:+.1f} s from this Deck." if error is not None else "")
        if error is None or abs(error) > 5:
            print("!! The clock is off. Open the Ollee app: Time Settings > Sync clock now.")
            _undo("Clock", "right", "OFF: use Sync clock now in the app")
    finally:
        await client.__aexit__(None, None, None)


async def test_name(address):
    """0x2F: write COBWEB to the name tag, look, put the old one back."""
    client, link = await _open(address)
    try:
        original = await link.request(T_NAME_READ, b"", 4.0)
        if original is None or len(original) != 6:
            sys.exit("0x2E did not give 6 bytes, so the name tag is not touched.")
        original = bytes(original)
        print(f"Name tag now {original.decode('ascii', 'replace')!r}")
        await link.request(T_NAME_WRITE, b"COBWEB", 4.0)
        got, ok = await _read_until(link, T_NAME_READ, b"COBWEB")
        print(f"Wrote 'COBWEB', read back {got!r}: {_verdict(ok)}")
        _ask("Find the name tag on the watch: does it say COBWEB? Then press "
             "Enter to put yours back:")
        await link.request(T_NAME_WRITE, original, 4.0)
        got, ok = await _read_until(link, T_NAME_READ, original)
        print(f"Put back {original!r}: {_verdict(ok)}")
    finally:
        await client.__aexit__(None, None, None)


# The 0x2B read and the 0x25 write are NOT the same layout. The write has a
# "play now" byte at offset 8 and stops before the read's last byte (the
# custom chime instrument, which 0x25 does not set):
#
#   read  (33): R[0:8] | R[8:32]           | R[32] instrument
#   write (33): R[0:8] | preview | R[8:32]
#
# Writing a read record back verbatim shifts everything after byte 8 by one.
# Proven on hardware, 7 Dec: it scrambled the daily alarms.
#
# Read layout, mapped from the Ollee app the same day:
#   0 main alarm on        1 hourly chime on      2 snooze on
#   3 hour  4 minute       5 days: bit1 Mon .. bit6 Sat, bit7 Sun
#   6 alarm chime (0 Classic, 2 Westminster, 4 Wire, 15 Custom)
#   7 snooze period, minutes
#   8-10 hourly chime hours, bit n = hour n (bytes little-endian); 11 is ff
#   12-31 five daily alarms of hour, minute, on, chime
#   32 custom chime instrument
ALARM_PREVIEW_AT = 8
# The daily alarms as first read on 3 Dec, before any test touched them.
DAILY_AS_FIRST_READ = bytes.fromhex("0700000c" "0b120006" "0b120008" "0b120007" "0b120005")
DAYS = ["", "Mo", "Tu", "We", "Th", "Fr", "Sa", "Su"]
# The app's snooze period menu; byte 7 holds the minutes themselves.
SNOOZE_OPTIONS = [3, 5, 10, 15, 30]
# Ring numbers (alarm byte 6, daily alarm chime bytes): the app's Alarm Chime
# list in order, Custom last. Confirmed 9 Dec against nine numbers heard or
# picked on the watch.
RING_NAMES = ["Classic", "Breeze", "Westminster", "Retro", "Wire", "Plumber",
              "Indy", "Galactic", "Dinosaur", "Superman", "Tequila", "Beethoven",
              "Blocks", "Ghosts", "Sand", "Custom"]


def ring_name(n):
    return RING_NAMES[n] if 0 <= n < len(RING_NAMES) else f"ring {n}"


def alarm_write_payload(read_record, preview=False):
    """Turn a 33-byte 0x2B read into the 33-byte 0x25 write."""
    r = bytes(read_record)
    return r[0:8] + bytes([1 if preview else 0]) + r[8:32]


def decode_alarms(r):
    if len(r) < 33:
        return [f"{len(r)} bytes: {hx(r)}"]
    days = "".join(DAYS[b] for b in range(1, 8) if r[5] >> b & 1) or "none"
    hours = int.from_bytes(r[8:11], "little")
    on_hours = [h for h in range(24) if hours >> h & 1]
    lines = [f"main alarm {r[3]:02d}:{r[4]:02d} {'ON' if r[0] else 'off'}, days {days}, "
             f"chime {r[6]} {ring_name(r[6])}, snooze {'on' if r[2] else 'off'} {r[7]} min",
             f"hourly chime {'ON' if r[1] else 'off'}, hours {on_hours}",
             f"custom chime instrument {r[32]}"]
    for n in range(5):
        h, m, on, chime = r[12 + 4 * n:16 + 4 * n]
        lines.append(f"daily {n + 1}: {h:02d}:{m:02d} {'ON' if on else 'off'} chime {chime} {ring_name(chime)}")
    return lines


async def _write_verified(link, write_target, payload, read_target, check, attempts=3):
    """Write, then re-read until check(reply) holds. The watch drops a write
    now and then, most often the first one after the link has sat idle."""
    got = None
    for attempt in range(1, attempts + 1):
        if attempt > 1:
            print(f"  write attempt {attempt} ...")
        await link.request(write_target, payload, 6.0)
        for _ in range(5):
            await asyncio.sleep(1.0)
            got = await link.request(read_target, b"", 4.0)
            if got is not None and check(bytes(got)):
                return bytes(got), True
    return (bytes(got) if got is not None else None), False


async def test_alarm(address):
    """0x25 with the right layout: plain write, preview, daily 5 nudge."""
    client, link = await _open(address)
    try:
        original = await link.request(T_ALARMS, b"", 4.0)
        if original is None or len(original) != 33:
            sys.exit("0x2B did not give 33 bytes, so no alarm is touched.")
        original = bytes(original)
        for line in decode_alarms(original):
            print("  " + line)

        print("\na) Write the alarms back unchanged, no preview ...")
        got, ok = await _write_verified(link, T_ALARM_WRITE, alarm_write_payload(original),
                                        T_ALARMS, lambda r: r[:32] == original[:32])
        print(f"  unchanged: {_verdict(ok)}")
        _ask("Did the watch make a sound? (expected: no) Type what, or Enter:")

        print("\nb) Same, with preview on ...")
        await link.request(T_ALARM_WRITE, alarm_write_payload(original, preview=True), 6.0)
        _ask(f"Did the watch play its alarm chime ({original[6]})? Type yes / no / what:")

        print("\nc) Daily alarm 5 (off): minute +1, then back ...")
        nudged = bytearray(original)
        nudged[29] = (nudged[29] + 1) % 60
        got, ok = await _write_verified(link, T_ALARM_WRITE, alarm_write_payload(nudged),
                                        T_ALARMS, lambda r: r[:32] == bytes(nudged[:32]))
        print(f"  daily 5 now {got[28]:02d}:{got[29]:02d}: {_verdict(ok)}" if got
              else "  no read back")
        got, ok = await _write_verified(link, T_ALARM_WRITE, alarm_write_payload(original),
                                        T_ALARMS, lambda r: r[:32] == original[:32])
        print(f"  put back: {_verdict(ok)}")
    finally:
        await client.__aexit__(None, None, None)


async def test_rings(address):
    """Play every ring number once, so each number gets its name."""
    client, link = await _open(address)
    try:
        original = await link.request(T_ALARMS, b"", 4.0)
        if original is None or len(original) != 33:
            sys.exit("0x2B did not give 33 bytes, so no alarm is touched.")
        original = bytes(original)
        print("Each ring plays once. Type its name as the app lists it, or "
              "'nothing', or 'same' if it repeats the previous one.")
        for ring in range(16):
            trial = bytearray(original)
            trial[6] = ring
            await link.request(T_ALARM_WRITE, alarm_write_payload(trial, preview=True), 6.0)
            await asyncio.sleep(0.5)
            _ask(f"Ring {ring}: which one played?")
        got, ok = await _write_verified(link, T_ALARM_WRITE, alarm_write_payload(original),
                                        T_ALARMS, lambda r: r[:32] == original[:32])
        print(f"Alarm chime put back to {original[6]}: {_verdict(ok)}")
    finally:
        await client.__aexit__(None, None, None)


async def cmd_repair(args):
    """Undo what the 7 Dec write tests left: daily alarms, face 5, entry 9."""
    client, link = await _open(args.address)
    try:
        print("\n1. Daily alarms")
        now = await link.request(T_ALARMS, b"", 4.0)
        if now is None or len(now) != 33:
            print("  0x2B did not give 33 bytes; skipped.")
        else:
            now = bytes(now)
            for line in decode_alarms(now):
                print("  now   " + line)
            fixed = now[:12] + DAILY_AS_FIRST_READ + now[32:]
            if now[12:32] == DAILY_AS_FIRST_READ:
                print("  Daily alarms already as first read. Nothing to do.")
            else:
                for line in decode_alarms(fixed)[3:]:
                    print("  fixed " + line)
                if _ask("Overwrite the daily alarms above with these 3 Dec "
                        "values? Only if you have NOT fixed them in the app. [y/N]") == "y":
                    got, ok = await _write_verified(
                        link, T_ALARM_WRITE, alarm_write_payload(fixed), T_ALARMS,
                        lambda r: r[:32] == fixed[:32])
                    print(f"  daily alarms: {_verdict(ok)}")

        print("\n2. Hidden face")
        faces = await link.request(T_FACES, b"", 4.0)
        if faces is None or len(faces) % 6:
            print("  0x37 did not answer cleanly; skipped.")
        else:
            faces = bytes(faces)
            fixed = bytearray(faces)
            for i in range(0, len(faces), 6):
                if faces[i] == 5:
                    fixed[i + 2] = 0
            if bytes(fixed) == faces:
                print("  Face ID 5 is showing. Nothing to do.")
            else:
                got, ok = await _write_verified(link, T_FACES_WRITE, bytes(fixed), T_FACES,
                                                lambda r: r == bytes(fixed))
                print(f"  face ID 5 shown again: {_verdict(ok)}")

        print("\n3. Databank entry 9")
        bank = await _read_databank(link)
        if bank is None or len(bank) != DATABANK_COUNT * DATABANK_ENTRY:
            print("  0x3C did not give 220 bytes; skipped.")
        else:
            text = databank_entries(bank)[8][1]
            if text in ("TYPE 1", "TYPE 2", "TYPE 3", "COBWEBS", "SPIDERS"):
                lo, hi = 8 * DATABANK_ENTRY, 9 * DATABANK_ENTRY
                cleared = bank[:lo] + bytes(DATABANK_ENTRY) + bank[hi:]
                ok = await _write_bank_until(link, cleared, cleared)
                print(f"  entry 9 ({text!r}) cleared: {_verdict(ok)}")
            else:
                print(f"  entry 9 holds {text!r}, not a test entry. Left alone.")
    finally:
        await client.__aexit__(None, None, None)


async def test_time_display(address):
    """0x34: world time offset +1 h, look, put it back."""
    client, link = await _open(address)
    try:
        original = await link.request(T_TIMEDISPLAY_READ, b"", 4.0)
        if original is None or len(original) != 18:
            sys.exit("0x35 did not give 18 bytes, so nothing is touched.")
        original = bytes(original)
        offset = int.from_bytes(original[0:4], "big", signed=True)
        print(f"World time offset now {offset / 3600:+.1f} h, weekdays "
              f"{original[4:].decode('ascii', 'replace')!r}")

        ack = await link.request(T_TIMEDISPLAY_WRITE, original, 4.0)
        got, ok = await _read_until(link, T_TIMEDISPLAY_READ, original)
        print(f"Wrote it back unchanged: ack {'yes' if ack is not None else 'no'}, "
              f"{_verdict(ok)}")

        moved = (offset + 3600).to_bytes(4, "big", signed=True) + original[4:]
        await link.request(T_TIMEDISPLAY_WRITE, moved, 4.0)
        got, ok = await _read_until(link, T_TIMEDISPLAY_READ, moved)
        print(f"World time {offset / 3600:+.1f} h -> {(offset + 3600) / 3600:+.1f} h: "
              f"{_verdict(ok)}")
        _ask("Open the World Time / dual time face: is it one hour later than "
             "before? Then press Enter to put it back:")
        await link.request(T_TIMEDISPLAY_WRITE, original, 4.0)
        got, ok = await _read_until(link, T_TIMEDISPLAY_READ, original)
        print(f"Put back: {_verdict(ok)}")
    finally:
        await client.__aexit__(None, None, None)


async def test_faces(address):
    """0x36: hide one stock face, you name it, show it again."""
    client, link = await _open(address)
    try:
        original = await link.request(T_FACES, b"", 4.0)
        if original is None or len(original) % 6:
            sys.exit("0x37 did not give whole 6-byte records, so nothing is touched.")
        original = bytes(original)
        target = None
        for i in range(0, len(original), 6):
            ident, can_disable, disabled = original[i], original[i + 1], original[i + 2]
            if can_disable and not disabled and ident not in (4, 20, 21):
                target = i
                break
        if target is None:
            print("No face that can be hidden is showing, so the toggle is skipped.")
            return
        ident = original[target]
        _ask("First press M through ALL the faces once and remember the order. "
             "Then press Enter:")
        hidden = bytearray(original)
        hidden[target + 2] = 1
        got, ok = await _write_verified(link, T_FACES_WRITE, bytes(hidden), T_FACES,
                                        lambda r: r == bytes(hidden))
        print(f"Face ID {ident} hidden: {_verdict(ok)}")
        _ask(f"Press M through the faces again: which one is missing? (that is "
             f"face ID {ident}) Type its name, then Enter to show it again:")
        got, ok = await _write_verified(link, T_FACES_WRITE, original, T_FACES,
                                        lambda r: r == original)
        print(f"Face list put back: {_verdict(ok)}")
    finally:
        await client.__aexit__(None, None, None)


async def test_buttons(address):
    """0x38: remote LIGHT, and remote 'go to Clock'."""
    client, link = await _open(address)
    try:
        for label, payload, question in (
                ("LIGHT", b"\x00\x00\x01", "Did the light come on?"),
                ("go to Clock", b"\x00\x03\x00",
                 "First press M to leave the Clock face. Ready? Press Enter."),
        ):
            if label == "go to Clock":
                _ask(question)
                question = "Did the watch jump back to the Clock face?"
            ack = await link.request(T_REMOTE, payload, 4.0)
            print(f"{label}: ack {'yes' if ack is not None else 'no'}")
            _ask(f"{question} [y/n]")
    finally:
        await client.__aexit__(None, None, None)


async def test_weather(address):
    """0x3A: send an unmistakable five-day forecast. Display data only."""
    import datetime
    client, link = await _open(address)
    try:
        today = datetime.date.today()
        records = b""
        for n in range(5):
            day = today + datetime.timedelta(days=n)
            high, low, uv, condition = 12 + n, 3 - n, 5, 1 + n
            records += bytes([day.day, day.month, high & 0xFF, low & 0xFF,
                              (uv << 4) | condition, 0, 0, 0])
        payload = bytes([5]) + records
        print(f"Forecast: highs 12..16 C, lows 3..-1 C, UV 5, {len(payload)} bytes "
              "(layout is a guess from the research)")
        ack = await link.request(T_WEATHER, payload, 4.0)
        print(f"ack {'yes' if ack is not None else 'no'}")
        _ask("Open the Weather face: what does it show? (e.g. 12 / 3, or "
             "garbage, or no change):")
    finally:
        await client.__aexit__(None, None, None)


async def test_unknown(address):
    """0x42, 0x43: one invalid slot number. Code 5 means they take a slot."""
    client, link = await _open(address)
    try:
        for target in (0x42, 0x43):
            reply = await link.request(target, b"\x03", 4.0)
            if reply is not None:
                print(f"0x{target:02X} [03]: accepted, reply {hx(reply) or '(empty)'}")
            else:
                code = link.last_error
                meaning = {5: "out of range: it takes a Forge slot",
                           11: "still wants a different payload"}.get(code, "")
                print(f"0x{target:02X} [03]: code {code} {meaning}")
        _ask("Did anything change on the watch? Describe, or Enter for no:")
    finally:
        await client.__aexit__(None, None, None)


async def _databank_write(link, bank, index, kind, text):
    lo, hi = index * DATABANK_ENTRY, (index + 1) * DATABANK_ENTRY
    entry = databank_entry_bytes(kind, text) if text else bytes(DATABANK_ENTRY)
    new = bank[:lo] + entry + bank[hi:]
    ok = await _write_bank_until(link, new, new)
    return new, ok


async def test_databank(address, index=None):
    """0x3B: write, overwrite, other entry types, then clear. No restore."""
    client, link = await _open(address)
    try:
        bank = await _read_databank(link)
        if bank is None or len(bank) != DATABANK_COUNT * DATABANK_ENTRY:
            sys.exit("Could not read a 220-byte databank, so nothing is written.")
        entries = databank_entries(bank)
        if index is None:
            free = [i for i in range(DATABANK_COUNT) if not entries[i][1]]
            if not free:
                sys.exit("Every entry is in use. Clear one in the app first.")
            index = free[-1]
        n = index + 1
        print(f"Using entry {n} (empty). Make sure the Databank is NOT open on "
              "the watch while writing.")
        steps = [(0, "COBWEBS", "write"), (0, "SPIDERS", "overwrite"),
                 (1, "TYPE 1", "type 1"), (2, "TYPE 2", "type 2"),
                 (3, "TYPE 3", "type 3")]
        for kind, text, label in steps:
            bank, ok = await _databank_write(link, bank, index, kind, text)
            print(f"{label:<10} entry {n} = type {kind} {text!r}: {_verdict(ok)}")
            _ask(f"Open the Databank, look at entry {n}, press M to leave it. "
                 "What does it show? (Enter if exactly the text):")
        bank, ok = await _databank_write(link, bank, index, 0, "")
        print(f"clear      entry {n} back to blank: {_verdict(ok)}")
        _ask(f"Is entry {n} blank / gone on the watch? [y/n]")
    finally:
        await client.__aexit__(None, None, None)


WRITE_TESTS = [
    ("Clock (0x23)", "sets the time a minute ahead, then right", test_time),
    ("Name tag (0x2F)", "shows COBWEB, then yours again", test_name),
    ("Alarms (0x25)", "write, preview, daily 5 nudge; put back", test_alarm),
    ("Ring names (0x25)", "plays rings 0-15 one by one", test_rings),
    ("Time display (0x34)", "world time +1 h, then back", test_time_display),
    ("Face list (0x36)", "hides one stock face, then shows it", test_faces),
    ("Remote buttons (0x38)", "light on, jump to Clock", test_buttons),
    ("Weather (0x3A)", "sends a made-up forecast", test_weather),
    ("Unknown 0x42 / 0x43", "one invalid slot number", test_unknown),
    ("Databank (0x3B)", "write, overwrite, types, clear", lambda a: test_databank(a)),
]


async def cmd_write_tests(args):
    for title, note, test in WRITE_TESTS:
        if _ask(f"{title}: {note}. Run it? [Y/n]") == "n":
            continue
        await _stage(title, lambda t=test: t(args.address), [])


# ------------------------------------------------------------- subcommands

def _marks(adv):
    out = []
    uuids = [u.lower() for u in (adv.service_uuids or [])]
    if NUS_SERVICE in uuids:
        out.append("NUS")
    if FORGE_SERVICE in uuids:
        out.append("FORGE")
    if ANCS_SERVICE in uuids:
        out.append("ANCS-solicited")
    return out


def _print_rows(found, detail=False):
    rows = sorted(found.values(), key=lambda t: -t[1].rssi)
    print(f"{'ADDRESS':<20} {'RSSI':>5}  NAME")
    print("-" * 60)
    for device, adv in rows:
        name = adv.local_name or device.name or "(no name)"
        marks = _marks(adv)
        # A watch on your wrist beside the Deck reads about -45. Anything
        # weaker than about -65 is further away than your own arm.
        if adv.rssi > -60:
            marks.append("VERY CLOSE")
        suffix = ("  [" + ", ".join(marks) + "]") if marks else ""
        print(f"{device.address:<20} {adv.rssi:>5}  {name}{suffix}")
        if detail:
            if adv.service_uuids:
                print(f"{'':<20} {'':>5}    services: {', '.join(adv.service_uuids)}")
            for company, data in (adv.manufacturer_data or {}).items():
                print(f"{'':<20} {'':>5}    manufacturer 0x{company:04x}: {hx(bytes(data))}")


async def cmd_scan(args):
    _, BleakScanner = _bleak()

    if args.compare:
        print("Finding the watch by what changes.\n")
        print(f"Step 1: leave the watch's Bluetooth OFF. Scanning {args.seconds:.0f}s ...")
        before = await BleakScanner.discover(timeout=args.seconds, return_adv=True)
        print(f"  {len(before)} devices around you.\n")
        input("Step 2: turn Bluetooth ON at the watch, then press Enter ... ")
        print(f"\nScanning {args.seconds:.0f}s again ...")
        after = await BleakScanner.discover(timeout=args.seconds, return_adv=True)

        new = {a: v for a, v in after.items() if a not in before}
        print(f"  {len(after)} devices, {len(new)} of them new.\n")
        if not new:
            print("Nothing new appeared. Either Bluetooth did not come on at the "
                  "watch, or it stopped advertising before the second scan "
                  "finished — try again and scan straight after switching it on.")
            return
        print("New since you switched it on:\n")
        _print_rows(new, detail=True)
        best = max(new.values(), key=lambda t: t[1].rssi)
        print(f"\nMost likely your watch: {best[0].address}  ({best[1].rssi} dBm)")
        print(f"\nNext: ollee_probe.py gatt {best[0].address}")
        return

    print(f"Scanning {args.seconds:.0f}s ...\n")
    found = await BleakScanner.discover(timeout=args.seconds, return_adv=True)
    if not found:
        print("Nothing seen. Bluetooth on? Watch awake?")
        return
    _print_rows(found, detail=args.detail)
    close = [t for t in found.values() if t[1].rssi > -60]
    print()
    if not close:
        print("Nothing closer than about -60 dBm. A watch on your wrist beside")
        print("the Deck reads around -45, so yours is probably not advertising.")
        print("Turn Bluetooth on at the watch, then run:")
        print("  ollee_probe.py scan --compare")
    else:
        print("Then: ollee_probe.py gatt <ADDRESS>")


async def cmd_gatt(args):
    BleakClient, _ = _bleak()
    print(f"Connecting to {args.address} ...")
    async with BleakClient(args.address, timeout=30.0) as client:
        print("Connected.\n")
        seen = {}
        for service in client.services:
            print(f"SERVICE {service.uuid}  {service.description or ''}")
            for char in service.characteristics:
                props = ",".join(char.properties)
                print(f"  CHAR  {char.uuid}  [{props}]")
                seen[char.uuid.lower()] = char.properties
            print()

        try:
            acquire = getattr(client, "_acquire_mtu", None)
            if acquire is not None and client.mtu_size <= 23:
                try:
                    await acquire()
                except Exception:
                    pass
            mtu = client.mtu_size
            print(f"ATT MTU: {mtu} (so {mtu - 3} bytes usable per write)")
            if mtu <= 23:
                print("  That is the BLE default, never negotiated. iOS normally "
                      "negotiates far higher, so do not treat 20 as the watch's limit.")
            print()
        except Exception:
            print("ATT MTU: not reported by this backend\n")

        print("=" * 56)
        print("VERDICT")
        print("=" * 56)
        checks = [
            ("Command channel (install)", NUS_SERVICE, [NUS_RX, NUS_TX]),
            ("Forge channel (notifications)", FORGE_SERVICE, [FORGE_RX, FORGE_TX]),
        ]
        services = {s.uuid.lower() for s in client.services}
        for label, service, chars in checks:
            present = service in services
            print(f"{label}: {'PRESENT' if present else 'ABSENT'}")
            for char in chars:
                props = seen.get(char)
                if props is None:
                    print(f"  {char}  missing")
                else:
                    print(f"  {char}  [{','.join(props)}]")
                    if char in (NUS_RX, FORGE_RX) and "write" not in props:
                        print("    note: no write-with-response; the Swift "
                              "transport needs .withoutResponse here")
        print()
        if NUS_SERVICE in services:
            print("=> Install path is available. Next: ollee_probe.py slots <ADDRESS>")
        else:
            print("=> No command channel. Face installs are not possible on this "
                  "firmware, and nothing else in Cobwebs' install path can work.")


async def cmd_slots(args):
    BleakClient, _ = _bleak()
    print(f"Connecting to {args.address} ...")
    async with BleakClient(args.address, timeout=30.0) as client:
        print("Connected. Read-only: nothing on the watch is changed.\n")
        link = Link(client, verbose=not args.quiet)
        await link.start()

        print("\n-- probe 0x39 --")
        if await link.request(T_PROBE, b"", 5.0) is None:
            print("\nNo answer. Something else holds the link: quit the Ollee app "
                  "(do not just background it) and turn Bluetooth off on your phone.")
            return

        print("\n-- slots --")
        for index, letter in enumerate(SLOTS):
            print(f"\nForge {letter} (slot {index})")
            name = await link.request(T_READ_NAME, bytes([index]), 3.0)
            version = await link.request(T_READ_VERSION, bytes([index]), 4.0)
            text = name.decode("ascii", "replace").strip() if name else "?"
            if version and len(version) >= 2:
                print(f"  => name {text!r}  version {version[0]}.{version[1]}")
            else:
                print(f"  => name {text!r}  version unknown")

        print("\nIf all four answered, the framing, CRC and reply convention are "
              "confirmed on hardware.")


def strip_comments(source: str) -> str:
    """Remove // comments and blank lines, leaving strings alone.

    Not a real minifier. The emulator's Terser is authoritative; this only
    gets a commented source under the watch's limit for testing.
    """
    out = []
    for line in source.splitlines():
        result, quote, index = [], None, 0
        while index < len(line):
            ch = line[index]
            if quote:
                result.append(ch)
                if ch == "\\" and index + 1 < len(line):
                    result.append(line[index + 1])
                    index += 2
                    continue
                if ch == quote:
                    quote = None
            elif ch in "\"'":
                quote = ch
                result.append(ch)
            elif ch == "/" and index + 1 < len(line) and line[index + 1] == "/":
                break
            else:
                result.append(ch)
            index += 1
        text = "".join(result).rstrip()
        if text.strip():
            out.append(text)
    return "\n".join(out) + "\n"


async def cmd_install(args):
    with open(args.file, "r", encoding="utf-8") as handle:
        source = handle.read()

    script = strip_comments(source) if args.strip else source
    data = script.encode("utf-8")
    print(f"{args.file}: {len(source.encode())} bytes source"
          + (f", {len(data)} after stripping comments" if args.strip else ""))
    if len(data) > MAX_SCRIPT:
        sys.exit(f"Script is {len(data)} bytes, over the watch's {MAX_SCRIPT}. "
                 "Try --strip, or minify it in the emulator.")

    slot = SLOTS.index(args.slot.upper())
    name = (args.name or args.file.split("/")[-1].rsplit(".", 1)[0])[:NAME_BYTES]
    if not name.isascii():
        sys.exit("Face names must be plain ASCII.")
    chunks = (len(data) + CHUNK_BYTES - 1) // CHUNK_BYTES
    print(f"Installing {name!r} to Forge {SLOTS[slot]} as {chunks} chunks\n")

    if slot >= 3 and not args.force:
        sys.exit("Forge D does not exist on this firmware: slot 3 answers with "
                 "error 5. Use A, B or C.")

    BleakClient, _ = _bleak()
    print(f"Connecting to {args.address} ...")
    async with BleakClient(args.address, timeout=30.0) as client:
        print("Connected.\n")
        link = Link(client, verbose=not args.quiet)
        await link.start()

        print("\n-- probe --")
        if await link.request(T_PROBE, b"", 5.0) is None:
            sys.exit("No answer: something else holds the link.")

        print("\n-- current version --")
        current = await link.request(T_READ_VERSION, bytes([slot]), 4.0)
        major, minor = (current[0], current[1]) if current and len(current) >= 2 else (1, 0)
        if minor == 255:
            major, minor = (255 if major == 255 else major + 1), 0
        else:
            minor += 1
        print(f"  => installing as {major}.{minor}")

        print("\n-- set name --")
        padded = name.encode("ascii").ljust(NAME_BYTES, b" ")
        if await link.request(T_SET_NAME, bytes([slot]) + padded, 5.0) is None:
            sys.exit("The watch did not take the name.")

        print("\n-- set version --")
        if await link.request(T_SET_VERSION, bytes([slot, major, minor]), 5.0) is None:
            sys.exit("The watch did not take the version.")

        print(f"\n-- {chunks} chunks --")
        before_names = await read_slot_names(link)

        last = None
        for index in range(chunks):
            piece = data[index * CHUNK_BYTES:(index + 1) * CHUNK_BYTES]
            # Byte 0 is the slot. It was 0 here until 3 Dec 2026, which put a
            # Forge C install's code into Forge A on a real watch.
            payload = bytes([slot, index >> 8 & 0xFF, index & 0xFF,
                             len(data) >> 8 & 0xFF, len(data) & 0xFF]) + piece
            print(f"  chunk {index + 1}/{chunks} ({len(piece)}B)")
            last = await link.request(T_CHUNK, payload, 6.0)
            if last is None:
                sys.exit(f"Chunk {index} was not acknowledged. "
                         "Stopping: the slot now holds a partial face.")

        # The watch answers [done, next hi, next lo]; the last must say done.
        if not last or last[0] != 1:
            print("\nThe watch did not report the face complete. Treat this "
                  "slot as holding a partial face.")
        after_names = await read_slot_names(link)
        print("\nSlots before and after:")
        for i, letter in enumerate(SLOTS[:3]):
            mark = "  <- written" if before_names[i] != after_names[i] else ""
            print(f"  Forge {letter}: {before_names[i]!r:24} -> {after_names[i]!r}{mark}")
        print(f"\nDone. Press M on the watch to reach Forge {SLOTS[slot]}.")


async def read_slot_names(link):
    names = []
    for index in range(3):
        reply = await link.request(T_READ_NAME, bytes([index]), 3.0)
        names.append(reply.decode("ascii", "replace").strip() if reply else "?")
    return names


async def cmd_notify(args):
    message = args.message.encode("ascii", "ignore")
    if args.raw:
        payload = message
    else:
        head = f"CN{min(4, max(0, args.tone))}{'1' if args.urgent else '0'}".encode("ascii")
        payload = head + message[:FORGE_MAX_WRITE - len(head)]

    print(f"Forge write: {hx(payload)}  {printable(payload)!r}  ({len(payload)} bytes)")
    if len(payload) > FORGE_MAX_WRITE:
        sys.exit(f"Over the {FORGE_MAX_WRITE}-byte limit for one Forge write.")

    print(f"Connecting to {args.address} ...")
    async with BleakClient(args.address, timeout=30.0) as client:
        print("Connected.")

        received = []

        def on_tx(_sender, data: bytearray):
            print(f"  <- face sent {hx(bytes(data))}  {printable(bytes(data))!r}")
            received.append(bytes(data))

        try:
            await client.start_notify(FORGE_TX, on_tx)
        except Exception as exc:
            print(f"  (could not subscribe to the face's replies: {exc})")

        await client.write_gatt_char(FORGE_RX, payload, response=True)
        print("Written.")
        await asyncio.sleep(args.wait)

        print("\nThe face must be loaded and listening for E_BLE_RX. If nothing "
              "happened, check it is on screen, or that init() calls "
              "Ollee.subscribe(E_BLE_RX) for background delivery.")

async def _wait_for_drop(client, link, report_every=15.0, limit=600.0):
    """Sit silent and time how long the watch takes to hang up."""
    start = asyncio.get_event_loop().time()
    announced = 0.0
    while client.is_connected:
        await asyncio.sleep(0.25)
        elapsed = asyncio.get_event_loop().time() - start
        if elapsed - announced >= report_every:
            announced = elapsed
            print(f"    still connected after {elapsed:6.1f}s")
        if elapsed > limit:
            print(f"    gave up waiting at {limit:.0f}s: no watchdog seen")
            return None
    return asyncio.get_event_loop().time() - start


async def cmd_watchdog(args):
    """Measure the watch's inactivity watchdog and how it recovers."""
    BleakClient, BleakScanner = _bleak()
    loop = asyncio.get_event_loop()

    if args.mode == "idle":
        print("Measuring the idle watchdog. Connect, say nothing, time the drop.")
        print("The vendor says 3 minutes; this checks it.\n")
        async with BleakClient(args.address, timeout=30.0) as client:
            link = Link(client, verbose=False)
            await link.start()
            print("  one probe to mark the start of the silence")
            await link.request(T_PROBE, b"", 5.0)
            print("  now silent ...\n")
            dropped = await _wait_for_drop(client, link, limit=args.limit)
        if dropped is not None:
            print(f"\n=> the watch dropped the link after {dropped:.1f}s "
                  f"({dropped / 60:.2f} min) of silence")
            print(f"   a keep-alive interval of {dropped * 0.66:.0f}s would sit "
                  "comfortably inside that")

    elif args.mode == "reset":
        print("Checking that a write resets the timer.")
        print(f"Probing once at {args.at:.0f}s into the silence, then staying quiet.\n")
        async with BleakClient(args.address, timeout=30.0) as client:
            link = Link(client, verbose=False)
            await link.start()
            await link.request(T_PROBE, b"", 5.0)
            start = loop.time()
            print(f"  silent until {args.at:.0f}s ...")
            while loop.time() - start < args.at and client.is_connected:
                await asyncio.sleep(0.25)
            if not client.is_connected:
                print("  dropped before the probe: lower --at and try again")
                return
            print(f"  probing at {loop.time() - start:.1f}s")
            await link.request(T_PROBE, b"", 5.0)
            mark = loop.time()
            print("  silent again ...\n")
            dropped = await _wait_for_drop(client, link, limit=args.limit)
        if dropped is not None:
            since_probe = loop.time() - mark
            print(f"\n=> dropped {since_probe:.1f}s after the probe, "
                  f"{since_probe + args.at:.1f}s after connecting")
            print("   if that matches the idle figure, the write did reset the timer")

    elif args.mode == "hold":
        print(f"Holding the link with a keep-alive every {args.interval:.0f}s "
              f"for {args.minutes:.0f} min.\n")
        drops = 0
        async with BleakClient(args.address, timeout=30.0) as client:
            link = Link(client, verbose=False)
            await link.start()
            start = loop.time()
            sent = 0
            while loop.time() - start < args.minutes * 60:
                if not client.is_connected:
                    drops += 1
                    print(f"  DROPPED at {loop.time() - start:6.1f}s "
                          f"after {sent} keep-alives")
                    break
                reply = await link.request(T_PROBE, b"", 5.0)
                sent += 1
                print(f"  {loop.time() - start:6.1f}s  keep-alive {sent} "
                      f"{'ok' if reply is not None else 'NO REPLY'}")
                await asyncio.sleep(args.interval)
        print(f"\n=> {sent} keep-alives over {args.minutes:.0f} min, {drops} drop(s)")
        if drops == 0:
            print(f"   a {args.interval:.0f}s interval holds the link")

    elif args.mode == "reconnect":
        print(f"Measuring reconnect time over {args.count} attempts.\n")
        times = []
        for attempt in range(1, args.count + 1):
            begin = loop.time()
            try:
                async with BleakClient(args.address, timeout=args.limit) as client:
                    took = loop.time() - begin
                    link = Link(client, verbose=False)
                    await link.start()
                    ready = loop.time() - begin
                    reply = await link.request(T_PROBE, b"", 5.0)
                    usable = loop.time() - begin
                    times.append(usable)
                    print(f"  {attempt}: connected {took:5.2f}s, "
                          f"notify {ready:5.2f}s, first reply {usable:5.2f}s "
                          f"{'' if reply is not None else '(no reply)'}")
            except Exception as exc:
                print(f"  {attempt}: failed: {type(exc).__name__}: {exc}")
            await asyncio.sleep(args.gap)
        if times:
            print(f"\n=> connect-to-usable: best {min(times):.2f}s, "
                  f"worst {max(times):.2f}s, mean {sum(times) / len(times):.2f}s")
            print("   on iOS every background notification costs one of these")

    elif args.mode == "advertising":
        print("Timing how soon the watch advertises again after a drop.\n")
        async with BleakClient(args.address, timeout=30.0) as client:
            link = Link(client, verbose=False)
            await link.start()
            await link.request(T_PROBE, b"", 5.0)
            print("  connected; now silent until it hangs up ...")
            dropped = await _wait_for_drop(client, link, limit=args.limit)
        if dropped is None:
            return
        print(f"  dropped after {dropped:.1f}s; scanning for it to reappear ...")
        seen = loop.time()
        found = asyncio.Event()
        when = {}

        def on_seen(device, adv):
            if device.address.lower() == args.address.lower() and not found.is_set():
                when["at"] = loop.time() - seen
                found.set()

        scanner = BleakScanner(detection_callback=on_seen)
        await scanner.start()
        try:
            await asyncio.wait_for(found.wait(), timeout=args.limit)
            print(f"\n=> advertising again {when['at']:.1f}s after the drop")
            print("   that is the floor on background notification latency")
        except asyncio.TimeoutError:
            print(f"\n=> no advertisement within {args.limit:.0f}s")
            print("   check whether 'Bluetooth always on' is enabled: without it "
                  "the radio stops and nothing can reconnect")
        finally:
            await scanner.stop()


def decode_version(payload):
    out = []
    if len(payload) >= 36:
        mv = int.from_bytes(payload[32:36], "big")
        out.append(f"battery {mv} mV ({mv / 1000:.2f} V)")
        ident = payload[:32]
        out.append(f"identification {printable(ident).strip()!r}")
    else:
        out.append(f"expected 36 bytes, got {len(payload)}")
    return out


def decode_time(payload):
    if len(payload) < 8:
        return [f"expected 8 bytes, got {len(payload)}"]
    epoch = int.from_bytes(payload[0:4], "little")
    offset = int.from_bytes(payload[4:8], "little", signed=True)
    import datetime
    when = datetime.datetime.fromtimestamp(
        epoch, datetime.timezone.utc).strftime("%Y-%m-%d %H:%M:%S")
    return [f"watch clock {when} (local-equivalent epoch {epoch})",
            f"stored offset {offset} s ({offset / 3600:+.2f} h)"]


def decode_config(payload):
    out = [f"{len(payload)} bytes: {hx(payload)}", ""]
    for name, (byte, mask) in sorted(CONFIG_MAP.items(), key=lambda kv: kv[1]):
        if byte >= len(payload):
            continue
        state = "on " if payload[byte] & mask else "off"
        out.append(f"  {state}  {name}")
    out.append("")
    unclaimed = []
    for byte in range(min(4, len(payload))):
        for bit in range(8):
            mask = 1 << bit
            if payload[byte] & mask and name_for(byte, mask) is None:
                unclaimed.append(f"byte {byte} bit 0x{mask:02x}")
    if unclaimed:
        out.append("set but unmapped: " + ", ".join(unclaimed))
    if len(payload) > 4:
        out.append(f"bytes 4+: {hx(payload[4:])}  (pickers and times, unmapped)")
    return out


def decode_faces(payload):
    if len(payload) % 6:
        return [f"expected a multiple of 6 bytes, got {len(payload)}"]
    out = [f"{len(payload) // 6} faces"]
    out.append(f"  {'ID':>3}  {'NAME':<16} {'DIS?':<5} {'OFF':<4} {'ORD?':<5} {'FAV':<4} ORDER")
    records = []
    for i in range(0, len(payload), 6):
        ident, can_disable, disabled, can_order, favourite, order = payload[i:i + 6]
        records.append((order, ident, can_disable, disabled, can_order, favourite))
    for order, ident, can_disable, disabled, can_order, favourite in sorted(records):
        name = FACE_NAMES.get(ident, "")
        out.append(f"  {ident:>3}  {name:<16} {can_disable:<5} "
                   f"{'yes' if disabled else 'no':<4} {can_order:<5} "
                   f"{'yes' if favourite else 'no':<4} {order}")
    out.append("  raw bytes per record: id, canBeDisabled, isDisabled, "
               "canBeOrdered, isFavorite, order")
    return out


async def cmd_stock(args):
    """Read everything the stock protocol will tell us. Reads only."""
    BleakClient, _ = _bleak()
    queries = [
        ("Version and battery", T_VERSION, b"", decode_version, 5.0),
        ("Watch clock", T_TIME, b"", decode_time, 4.0),
        ("Name tag", T_NAME_READ, b"", lambda p: [repr(printable(p))], 4.0),
        ("Configuration block", T_CONFIG, b"", decode_config, 5.0),
        ("Face list", T_FACES, b"", decode_faces, 6.0),
        ("Alarms", T_ALARMS, b"", lambda p: [f"{len(p)} bytes: {hx(p)}"], 5.0),
    ]

    print(f"Connecting to {args.address} ...")
    async with BleakClient(args.address, timeout=30.0) as client:
        print("Connected. Every query below only reads.\n")
        link = Link(client, verbose=not args.quiet)
        await link.start()

        print("\n-- probe --")
        if await link.request(T_PROBE, b"", 5.0) is None:
            print("\nThe Forge probe got no answer. Carrying on: the stock "
                  "commands are separate and may still work.")

        answered = 0
        for label, target, payload, decode, timeout in queries:
            print(f"\n-- {label}  (0x{target:02X}) --")
            reply = await link.request(target, payload, timeout)
            if reply is None:
                print("  no answer: this firmware may not have that command")
                continue
            answered += 1
            for line in decode(reply):
                print(f"  {line}")

        print(f"\n{answered} of {len(queries)} stock commands answered.")
        if answered == 0:
            print("None answered. Either the framing differs on this firmware, "
                  "or something else holds the link.")


# Mapped on hardware, 1 Dec 2026, firmware 02.02.0000.01.13. Polarity is
# plain: the bit is set when the setting is on.
CONFIG_MAP = {
    "Night mode DND":           (0, 0x01),
    # 9 Dec, tentative: set when Favorite shortcut went Hold L -> Double Press L.
    "Favorite shortcut double press (?)": (0, 0x10),
    # 9 Dec, tentative: cleared when LIGHT went Toggle -> 5 seconds.
    "LIGHT toggle (?)":         (2, 0x01),
    "EL Bluetooth Safe Mode":   (0, 0x02),
    "Screen saver":             (0, 0x08),
    "Backlight tilt":           (1, 0x01),
    "Bluetooth chime":          (1, 0x02),
    "Step count accuracy mode": (1, 0x08),
    "Bluetooth triple tap":     (1, 0x20),
    "Favorite glance":          (1, 0x40),
    "Alarm flip snooze":        (1, 0x80),
    "Heart rate tilt":          (2, 0x04),
    "Animations":               (2, 0x08),
    "Hold for home":            (2, 0x10),
    "Bluetooth always on":      (2, 0x20),
    "Events - Counter enable":  (2, 0x40),
    "Events - Stopwatch enable": (2, 0x80),
    "Motion":                   (3, 0x01),
    "Face timeout disable":     (3, 0x02),
    "Temperature":              (3, 0x04),
    "Gestures":                 (3, 0x08),
    "Audio mute":               (3, 0x10),
    "Step count chime":         (3, 0x20),
    "Auto sleep":               (3, 0x40),
}

T_CONFIG_WRITE = 0x33


def name_for(byte, mask):
    for name, (b, m) in CONFIG_MAP.items():
        if b == byte and m == mask:
            return name
    return None


# The boolean settings, in the order the Ollee app shows them. Only toggles:
# the pickers and times change by hand afterwards, and there are few of them.
TOGGLES = [
    "Motion", "Auto sleep", "Bluetooth always on", "Backlight tilt",
    "Night mode DND", "Screen saver", "Animations", "Hold for home",
    "Face timeout disable", "Alarm flip snooze", "Bluetooth triple tap",
    "Favorite glance", "Temperature", "Gestures", "Step count accuracy mode",
    "Heart rate tilt", "EL Bluetooth Safe Mode", "Audio mute",
    "Step count chime", "Bluetooth chime", "Events - Counter enable",
    "Events - Stopwatch enable",
]


def _rounds_needed(count):
    bits = 1
    while (1 << bits) - 1 < count:
        bits += 1
    return bits


def plan_rounds():
    """Give each setting a unique on/off signature across a few rounds.

    Flipping one setting per read takes 22 handovers. Flipping a different
    subset each round identifies all of them in five, because each setting
    appears in a unique combination of rounds.
    """
    rounds = _rounds_needed(len(TOGGLES))
    return rounds, [
        [name for index, name in enumerate(TOGGLES) if (index + 1) >> r & 1]
        for r in range(rounds)
    ]


def _state_path(name):
    return os.path.join(os.path.expanduser("~/.ollee-config"), name)


def cmd_plan(args):
    rounds, groups = plan_rounds()
    print(f"{len(TOGGLES)} toggles, identified in {rounds} rounds instead of "
          f"{len(TOGGLES)}.\n")
    print("Each round: flip EVERY setting listed, leave the rest alone, quit the")
    print("Ollee app, then read the block again. Do not flip anything back.\n")
    print("  ollee_probe.py config <ADDRESS> --save round0\n")
    for index, group in enumerate(groups):
        print(f"--- Round {index + 1} of {rounds} ---")
        for name in group:
            print(f"    flip  {name}")
        print(f"  then: ollee_probe.py config <ADDRESS> --round {index + 1}\n")
    print("Finally:  ollee_probe.py config --solve")
    print("\nThe pickers and times — power profile, nightly deep sleep, auto")
    print("sleep period, time format, LIGHT button, backlight brightness — are")
    print("not booleans, so change those one at a time with --save/--diff.")


def cmd_solve(args):
    import json
    path = _state_path("rounds.json")
    if not os.path.exists(path):
        sys.exit("No rounds recorded yet. Run 'config --plan' and work through it.")
    with open(path) as handle:
        recorded = json.load(handle)

    rounds, _ = plan_rounds()
    done = sorted(int(k) for k in recorded)
    print(f"Recorded rounds: {done} (of {rounds})\n")

    # Each changed bit gets the signature of the rounds it moved in.
    signatures = {}
    for key, changes in recorded.items():
        for entry in changes:
            spot = (entry["byte"], entry["bit"])
            signatures.setdefault(spot, 0)
            signatures[spot] |= 1 << (int(key) - 1)

    by_signature = {}
    for index, name in enumerate(TOGGLES):
        by_signature[index + 1] = name

    print(f"{'BYTE':>4} {'BIT':>5}  {'SIGNATURE':>9}  SETTING")
    print("-" * 56)
    for (byte, bit), signature in sorted(signatures.items()):
        name = by_signature.get(signature)
        label = name if name else f"unclaimed (signature {signature})"
        print(f"{byte:>4} {'0x%02x' % (1 << bit):>5}  {signature:>9}  {label}")

    missing = [n for i, n in enumerate(TOGGLES)
               if (i + 1) not in signatures.values()]
    if len(done) < rounds:
        print(f"\n{rounds - len(done)} round(s) still to go.")
    elif missing:
        print(f"\nNo bit moved for: {', '.join(missing)}")
        print("Those may live outside this block, or the app may not have "
              "written them before the next read.")


# Targets we already understand, so a survey can skip them.
KNOWN_TARGETS = {
    0x23: "set time", 0x24: "read time", 0x25: "write alarm (33 bytes)",
    0x2A: "read version and battery", 0x2B: "read alarms",
    0x2E: "read name tag", 0x2F: "write name tag",
    0x32: "read settings", 0x33: "write settings",
    0x36: "write face list", 0x37: "read face list",
    0x38: "remote button press", 0x3A: "write weather forecast",
    0x39: "forge probe", 0x3D: "forge read slot name",
    0x3E: "forge write slot name", 0x3F: "forge read version",
    0x40: "forge write version", 0x41: "forge script chunk",
    0x27: "history count", 0x28: "history record",
    0x2C: "read timer", 0x2D: "action, no payload",
    0x30: "read activity settings", 0x31: "write activity settings",
    0x34: "write time display", 0x35: "read time display",
    0x3B: "write databank", 0x3C: "read databank",
    0x22: "needs payload", 0x29: "needs payload — may clear history",
    0x42: "needs payload", 0x43: "needs payload",
    0x26: "answers as 0x23",
}

# Never send these, with or without a payload.
NEVER_SURVEY = {
    0x20: "reset and control, with a branch that loops indefinitely",
    0x21: "enters the firmware updater and resets the watch",
}


async def cmd_survey(args):
    """Ask every unknown target, with no payload, and see what answers.

    The watch refuses what it does not support, answering on target 0x01 with
    a code, so an empty request to an unknown target is usually inert. Usually
    is not always: 0x20 and 0x21 are known to reset the watch or put it in the
    firmware updater, and they are never sent.
    """
    BleakClient, _ = _bleak()
    low, high = int(args.start, 16), int(args.end, 16)
    targets = [t for t in range(low, high + 1)
               if t not in NEVER_SURVEY
               and (args.include_known or t not in KNOWN_TARGETS)]

    print(f"Surveying 0x{low:02X}-0x{high:02X} with an empty payload.")
    print(f"  {len(targets)} target(s) to try")
    print(f"  skipping {', '.join('0x%02X' % t for t in sorted(NEVER_SURVEY))} "
          "— these reset the watch")
    if not args.include_known:
        print(f"  skipping {len(KNOWN_TARGETS)} already understood")
    print("\nWatch the watch while this runs. If anything changes on its "
          "screen, or it disconnects, stop and say which target was last.\n")

    if not args.yes:
        if input("Go? [y/N] ").strip().lower() != "y":
            sys.exit("Not started.")

    answered, refused, silent = [], [], []
    print(f"\nConnecting to {args.address} ...")
    async with BleakClient(args.address, timeout=30.0) as client:
        link = Link(client, verbose=False)
        await link.start()
        for target in targets:
            reply = await link.request(target, b"", args.timeout)
            if reply is None:
                # The error path already printed; tell them apart by re-asking
                # nothing — a refusal prints, a silence does not.
                silent.append(target)
                print(f"  0x{target:02X}  no answer")
            else:
                answered.append((target, reply))
                print(f"  0x{target:02X}  ANSWERED {len(reply)}B  {hx(reply)}"
                      f"  {printable(reply)!r}")
            await asyncio.sleep(args.gap)

    print("\n" + "=" * 56)
    print(f"{len(answered)} answered, {len(silent)} silent or refused")
    if answered:
        print("\nWorth following up — these took an empty request and replied:")
        for target, reply in answered:
            print(f"  0x{target:02X} -> 0x{(target + 0x20) & 0xFF:02X}  "
                  f"{len(reply)} bytes")
        print("\nA reply to an empty request usually means a read. Compare the "
              "payload against what the app shows.")


async def cmd_config(args):
    """Read the settings block, and diff it against a saved copy.

    This is how the settings get mapped without a packet capture: read, change
    one thing in the Ollee app, read again, and see which bits moved.
    """
    BleakClient, _ = _bleak()
    store = os.path.expanduser("~/.ollee-config")
    os.makedirs(store, exist_ok=True)

    print(f"Connecting to {args.address} ...")
    async with BleakClient(args.address, timeout=30.0) as client:
        link = Link(client, verbose=False)
        await link.start()
        payload = await link.request(T_CONFIG, b"", 5.0)

    if payload is None:
        sys.exit("The watch did not answer 0x32.")

    print(f"\n{len(payload)} bytes: {hx(payload)}")
    for line in decode_config(payload)[1:]:
        print(f"  {line}")

    if args.save:
        path = os.path.join(store, args.save + ".bin")
        for target in (path, os.path.join(store, "last.bin")):
            with open(target, "wb") as handle:
                handle.write(payload)
        print(f"\nSaved as {args.save!r}.")
        print("Now change ONE setting in the Ollee app, quit it, and run:")
        print(f"  ollee_probe.py config {args.address} --diff {args.save}")
        return

    if args.round:
        import json
        previous = os.path.join(store, "last.bin")
        if not os.path.exists(previous):
            sys.exit("No previous read. Start with --save round0.")
        with open(previous, "rb") as handle:
            before = handle.read()
        changes = []
        for i in range(min(len(before), len(payload))):
            diff = before[i] ^ payload[i]
            for bit in range(8):
                if diff >> bit & 1:
                    changes.append({"byte": i, "bit": bit})
        state = os.path.join(store, "rounds.json")
        recorded = {}
        if os.path.exists(state):
            with open(state) as handle:
                recorded = json.load(handle)
        recorded[str(args.round)] = changes
        with open(state, "w") as handle:
            json.dump(recorded, handle, indent=2)
        with open(previous, "wb") as handle:
            handle.write(payload)
        print(f"\nRound {args.round}: {len(changes)} bit(s) moved.")
        for entry in changes:
            print(f"  byte {entry['byte']:>2} bit 0x{1 << entry['bit']:02x}")
        print("\nNext round, or: ollee_probe.py config --solve")
        return

    if args.diff:
        path = os.path.join(store, args.diff + ".bin")
        if not os.path.exists(path):
            sys.exit(f"No saved block called {args.diff!r}. Save one first with --save.")
        with open(path, "rb") as handle:
            before = handle.read()
        if len(before) != len(payload):
            print(f"\nLength changed: {len(before)} -> {len(payload)} bytes.")
        print(f"\nbefore: {hx(before)}")
        print(f"after : {hx(payload)}")
        changed = [i for i in range(min(len(before), len(payload)))
                   if before[i] != payload[i]]
        if not changed:
            print("\nNothing changed. Either the setting lives elsewhere, or the "
                  "app had not written it yet when you read again.")
            return
        print(f"\n{len(changed)} byte(s) changed:")
        named = []
        for i in changed:
            diff = before[i] ^ payload[i]
            for bit in range(8):
                mask = 1 << bit
                if not diff & mask:
                    continue
                was = "on" if before[i] & mask else "off"
                now_ = "on" if payload[i] & mask else "off"
                label = name_for(i, mask)
                if label:
                    named.append(f"  {label}: {was} -> {now_}")
                else:
                    named.append(f"  byte {i} bit 0x{mask:02x}: {was} -> {now_}  (unmapped)")
        print("\n".join(named))
        if args.diff == "round0":
            print("\nTo put the watch back as it was, flip each of those in the "
                  "Ollee app.")


async def cmd_set(args):
    """Change one setting: read the block, move one bit, write it, verify."""
    BleakClient, _ = _bleak()
    matches = [n for n in CONFIG_MAP if args.setting.lower() in n.lower()]
    if len(matches) != 1:
        print("Name one setting. Candidates:" if matches else "No setting matches that.")
        for name in (matches or sorted(CONFIG_MAP)):
            print(f"  {name}")
        sys.exit(1)
    name = matches[0]
    byte, mask = CONFIG_MAP[name]
    want = args.value.lower() in ("on", "true", "1", "yes")

    print(f"Connecting to {args.address} ...")
    async with BleakClient(args.address, timeout=30.0) as client:
        link = Link(client, verbose=False)
        await link.start()

        before = await link.request(T_CONFIG, b"", 5.0)
        if before is None:
            sys.exit("The watch did not answer 0x32, so there is nothing safe to write.")
        if byte >= len(before):
            sys.exit(f"The map puts {name} at byte {byte}, past this "
                     f"{len(before)}-byte block.")

        current = bool(before[byte] & mask)
        print(f"\n{name} is currently {'on' if current else 'off'}.")
        if current == want:
            print("Already there; nothing to write.")
            return

        updated = bytearray(before)
        updated[byte] = updated[byte] | mask if want else updated[byte] & ~mask
        print(f"before: {hx(before)}")
        print(f"after : {hx(bytes(updated))}")
        print(f"\nOne bit moves: byte {byte}, 0x{mask:02x}.")

        if not args.yes:
            if input("Write it? [y/N] ").strip().lower() != "y":
                sys.exit("Not written.")

        reply = await link.request(T_CONFIG_WRITE, bytes(updated), 6.0)
        if reply is None:
            print("\nNo acknowledgement of the write. Reading back anyway.")

        # A read straight after the write returns the old block even when the
        # write has worked, so pause and re-read a few times.
        check = None
        for attempt in range(5):
            await asyncio.sleep(1.0)
            check = await link.request(T_CONFIG, b"", 5.0)
            if check is not None and bytes(check) == bytes(updated):
                break
        if check is None:
            sys.exit("Could not read back. Check the watch before writing again.")
        if bytes(check) == bytes(updated):
            print(f"\nVerified after {attempt + 1}s: {name} is now "
                  f"{'on' if want else 'off'}.")
        else:
            print(f"\nRead-back does not match what was sent.")
            print(f"  wanted: {hx(bytes(updated))}")
            print(f"  got   : {hx(check)}")
            print("Stop and work out why before writing again.")


T_HISTORY_COUNT = 0x27
T_HISTORY = 0x28
T_ACTION = 0x2D
T_ACTIVITY_READ = 0x30
T_ACTIVITY_WRITE = 0x31
# Not a chime: the databank. 10 entries x 22 bytes — a type byte (0 is the
# app's "note"), then up to 20 characters, then padding.
T_DATABANK_READ = 0x3C
T_DATABANK_WRITE = 0x3B
DATABANK_COUNT = 10
DATABANK_ENTRY = 22


def databank_entries(payload):
    out = []
    for i in range(len(payload) // DATABANK_ENTRY):
        entry = payload[i * DATABANK_ENTRY:(i + 1) * DATABANK_ENTRY]
        text = entry[1:].split(b"\x00")[0].decode("ascii", "replace")
        out.append((entry[0], text))
    return out


def databank_entry_bytes(kind, text):
    body = text.encode("ascii", "replace")[:20]
    return bytes([kind]) + body + bytes(DATABANK_ENTRY - 1 - len(body))


def _when(epoch):
    import datetime
    # The watch stores local wall time as if it were UTC, so format as UTC.
    return datetime.datetime.fromtimestamp(
        epoch, datetime.timezone.utc).strftime("%a %d %b %H:%M")


# Each 0x28 reply is one hourly bucket. The first field is the kind of record,
# not an index: kind 0 matches steps (tens overnight, hundreds when walking);
# kind 1 never exceeds 3600 in an hour, so it is very likely seconds of
# something (still, worn or asleep).
HISTORY_KINDS = {0: "steps", 1: "kind1 seconds?"}


def decode_history(payload):
    if len(payload) < 16:
        return f"{len(payload)}B {hx(payload)}"
    kind = int.from_bytes(payload[0:4], "big")
    start = int.from_bytes(payload[4:8], "big")
    end = int.from_bytes(payload[8:12], "big")
    value = int.from_bytes(payload[12:16], "big")
    span = (end - start) / 60
    extra = f"  +{hx(payload[16:])}" if len(payload) > 16 else ""
    name = HISTORY_KINDS.get(kind, f"kind {kind}")
    return (f"{name:<14} {_when(start)} -> {_when(end)[-5:]} "
            f"({span:.0f} min)  value {value}{extra}")


async def cmd_history(args):
    """Read the activity history. READING REMOVES IT FROM THE WATCH.

    0x28 is a queue, not an array: each request returns the oldest record and
    drops it, whatever index is sent, and the count from 0x27 falls to zero.
    Records read here never reach the Ollee app, so never reach Apple Health.
    Every record read is appended to ~/ollee-history.csv so none are lost.
    """
    BleakClient, _ = _bleak()
    print("Reading the history REMOVES those records from the watch. The Ollee "
          "app\nwill not get them, so they will not reach Apple Health. They are "
          "saved to\n~/ollee-history.csv instead.")
    if not args.yes and _ask("Read and remove them? [y/N]") != "y":
        sys.exit("Not read. The history is untouched.")
    path = os.path.expanduser("~/ollee-history.csv")
    new_file = not os.path.exists(path)
    async with BleakClient(args.address, timeout=30.0) as client:
        link = Link(client, verbose=args.verbose)
        await link.start()
        count_raw = await link.request(T_HISTORY_COUNT, b"", 4.0)
        if count_raw is None:
            sys.exit("0x27 did not answer.")
        count = int.from_bytes(count_raw[-4:], "big")
        print(f"0x27 says {count} records.\n")
        records = []
        with open(path, "a") as out:
            if new_file:
                out.write("kind,start_epoch,end_epoch,value,raw\n")
            for _ in range(min(count, args.limit)):
                reply = await link.request(T_HISTORY, b"", 4.0)
                if reply is None:
                    break            # code 7: the queue is empty
                records.append(reply)
                print(f"  {decode_history(reply)}")
                if len(reply) >= 16:
                    f = [int.from_bytes(reply[i:i + 4], "big") for i in (0, 4, 8, 12)]
                    out.write(f"{f[0]},{f[1]},{f[2]},{f[3]},{reply.hex()}\n")
        left = await link.request(T_HISTORY_COUNT, b"", 4.0)
    print(f"\n{len(records)} records read and saved to {path}")
    if left is not None:
        print(f"0x27 now says {int.from_bytes(left[-4:], 'big')} left.")


async def cmd_databank(args):
    """Read the ten databank entries faces see through Ollee.databank()."""
    BleakClient, _ = _bleak()
    async with BleakClient(args.address, timeout=30.0) as client:
        link = Link(client, verbose=False)
        await link.start()
        raw = await link.request(T_DATABANK_READ, b"", 5.0)
    if raw is None:
        sys.exit("0x3C did not answer.")
    print(f"{len(raw)} bytes, read as {len(raw) // DATABANK_ENTRY} entries of "
          f"{DATABANK_ENTRY}\n")
    for number, (kind, text) in enumerate(databank_entries(raw), 1):
        print(f"  {number:>2}  type {kind}  {text!r}" if text else f"  {number:>2}  empty")


async def _read_databank(link):
    raw = await link.request(T_DATABANK_READ, b"", 5.0)
    return bytes(raw) if raw is not None else None


def _pick_databank_entry(entries, wanted, overwrite):
    """0-based entry to test with: as asked, else the last empty one."""
    if wanted:
        index = wanted - 1
        if entries[index][1] and not overwrite:
            sys.exit(f"Entry {wanted} is in use ({entries[index][1]!r}). Add "
                     "--overwrite to use it anyway; it is put back afterwards.")
        return index
    for index in range(DATABANK_COUNT - 1, -1, -1):
        if not entries[index][1]:
            return index
    if overwrite:
        return DATABANK_COUNT - 1
    sys.exit("Every entry is in use. Add --overwrite to borrow entry 10; it is "
             "put back afterwards.")


async def cmd_databank_test(args):
    """Write, overwrite, try other entry types, then clear. No restore."""
    await test_databank(args.address, None if args.entry is None else args.entry - 1)


async def _write_bank_until(link, payload, expected, attempts=3):
    """Write and re-read until the bank matches; the watch sometimes drops one."""
    for attempt in range(1, attempts + 1):
        if attempt > 1:
            print(f"  restore attempt {attempt} ...")
        await link.request(T_DATABANK_WRITE, payload, 6.0)
        for _ in range(5):
            await asyncio.sleep(1.0)
            if await _read_databank(link) == expected:
                return True
    return False


async def cmd_databank_set(args):
    """Write or overwrite one entry. Nothing is restored afterwards."""
    if len(args.text) > 20:
        sys.exit("Up to 20 characters.")
    client, link = await _open(args.address)
    try:
        bank = await _read_databank(link)
        if bank is None or len(bank) != DATABANK_COUNT * DATABANK_ENTRY:
            sys.exit("Could not read a 220-byte databank, so nothing is written.")
        before = databank_entries(bank)[args.entry - 1][1]
        _, ok = await _databank_write(link, bank, args.entry - 1, args.type, args.text)
        print(f"Entry {args.entry}: {before!r} -> {args.text!r}  {_verdict(ok)}")
        if not ok:
            print("Make sure the Databank is not open on the watch, then try again.")
    finally:
        await client.__aexit__(None, None, None)


async def cmd_databank_clear(args):
    """Empty one entry, only if it holds the expected text."""
    BleakClient, _ = _bleak()
    async with BleakClient(args.address, timeout=30.0) as client:
        link = Link(client, verbose=False)
        await link.start()
        bank = await _read_databank(link)
        if bank is None or len(bank) != DATABANK_COUNT * DATABANK_ENTRY:
            sys.exit("Could not read a 220-byte databank, so nothing is written.")
        i = args.entry - 1
        now = databank_entries(bank)[i][1]
        if not now:
            print(f"Entry {args.entry} is already empty. Nothing to do.")
            return
        if args.expect is not None and now != args.expect:
            sys.exit(f"Entry {args.entry} holds {now!r}, not {args.expect!r}. "
                     "Not touched.")
        lo, hi = i * DATABANK_ENTRY, (i + 1) * DATABANK_ENTRY
        cleared = bank[:lo] + bytes(DATABANK_ENTRY) + bank[hi:]
        if await _write_bank_until(link, cleared, cleared):
            print(f"Entry {args.entry} cleared. Every other entry is unchanged.")
        else:
            print("The watch did not take the write. Make sure the Databank "
                  "is not open on the watch, then try again.")


async def _activity(link):
    reply = await link.request(T_ACTIVITY_READ, b"", 4.0)
    if reply is None or len(reply) < 5:
        return None
    return reply


async def cmd_activity_test(args):
    """Prove a second write: nudge the steps goal by one and put it back."""
    BleakClient, _ = _bleak()
    async with BleakClient(args.address, timeout=30.0) as client:
        link = Link(client, verbose=False)
        await link.start()
        original = await _activity(link)
        if original is None:
            sys.exit("0x30 did not answer.")
        goal = int.from_bytes(original[0:4], "big")
        print(f"steps goal {goal}, pulsometer beats {original[4]}  ({hx(original)})")
        nudged = (goal + 1).to_bytes(4, "big") + bytes(original[4:])
        for label, payload in (("nudge", nudged), ("restore", bytes(original))):
            reply = await link.request(T_ACTIVITY_WRITE, payload, 5.0)
            got = None
            for _ in range(5):
                await asyncio.sleep(1.0)
                got = await _activity(link)
                if got is not None and bytes(got) == payload:
                    break
            ok = got is not None and bytes(got) == payload
            print(f"{label:<8} wrote {hx(payload)}  ack {'yes' if reply is not None else 'no'}"
                  f"  read back {hx(got) if got else 'nothing'}  {'OK' if ok else 'MISMATCH'}")
            if not ok:
                print("Stopping. Check the steps goal in the Ollee app; it should be "
                      f"{goal}.")
                return
        print(f"\n0x31 writes activity settings. Steps goal is back to {goal}.")


async def cmd_adinterval(args):
    """How often the watch advertises while nobody is connected."""
    _, BleakScanner = _bleak()
    loop = asyncio.get_event_loop()
    seen = []

    def on_seen(device, adv):
        if device.address.lower() == args.address.lower():
            seen.append(loop.time())

    try:
        scanner = BleakScanner(detection_callback=on_seen,
                               bluez={"filters": {"DuplicateData": True}})
    except TypeError:
        scanner = BleakScanner(detection_callback=on_seen)
    print(f"Listening {args.seconds:.0f}s for the watch's advertisements. "
          "Nothing must be connected to it.")
    await scanner.start()
    await asyncio.sleep(args.seconds)
    await scanner.stop()

    if len(seen) < 2:
        print(f"\nSeen {len(seen)} time(s). Too few to measure: the watch is "
              "barely advertising, or the scanner merged the reports.")
        return
    gaps = sorted(b - a for a, b in zip(seen, seen[1:]))
    print(f"\n{len(seen)} advertisements in {args.seconds:.0f}s")
    print(f"  gap median {gaps[len(gaps) // 2]:.2f}s, longest {gaps[-1]:.2f}s")
    print("  On iOS a background reconnect waits for the next advertisement, so")
    print("  the longest gap is roughly the worst-case notification delay.")
    print("  Linux can merge reports, so treat this as a lower bound on frequency.")


async def cmd_heartbeat(args):
    """Does data sent by the watch keep the link up past the watchdog?"""
    BleakClient, _ = _bleak()
    loop = asyncio.get_event_loop()
    beats = []
    print("Keep-alive test (Bluetooth link, not heart rate). Needs "
          "Faces/Heartbeat.js\nin a Forge slot. We send nothing; the watch sends")
    print(f"'hb' every two minutes. Watching up to {args.minutes:.0f} minutes.\n")
    async with BleakClient(args.address, timeout=30.0) as client:
        start = loop.time()

        def on_beat(_sender, data):
            beats.append(loop.time() - start)
            print(f"  {beats[-1]:6.1f}s  watch sent {printable(bytes(data))!r}")

        await client.start_notify(FORGE_TX, on_beat)
        while client.is_connected and loop.time() - start < args.minutes * 60:
            await asyncio.sleep(0.5)
        elapsed = loop.time() - start
        survived = client.is_connected

    print()
    if survived:
        print(f"=> Still connected after {elapsed:.0f}s with {len(beats)} heartbeat(s), "
              "well past the 200s watchdog.")
        print("   Data from the watch resets the watchdog. A face can hold the link")
        print("   open on its own, and iOS never needs to reconnect in the background.")
    else:
        print(f"=> Dropped after {elapsed:.0f}s, having received {len(beats)} heartbeat(s).")
        if beats and elapsed > 200:
            print("   It lasted past 200s, so the beats helped — but not indefinitely.")
        else:
            print("   Watch-sent data does not reset the watchdog; the phone has to send.")


class _Tee:
    """Write to the screen and the report at once."""
    def __init__(self, *streams):
        self.streams = streams

    def write(self, data):
        for stream in self.streams:
            stream.write(data)
            stream.flush()

    def flush(self):
        for stream in self.streams:
            stream.flush()


def _ask(question):
    try:
        answer = input(f"\n>>> {question} ").strip().lower()
    except EOFError:
        answer = ""
    # The typed answer reaches the screen but not the report; put it there.
    if isinstance(sys.stdout, _Tee):
        for stream in sys.stdout.streams[1:]:
            stream.write(f"{answer or '(Enter)'}\n")
            stream.flush()
    return answer


async def _stage(title, coroutine_factory, results):
    print("\n" + "#" * 60)
    print(f"# {title}")
    print("#" * 60)
    while True:
        try:
            await coroutine_factory()
            results.append((title, "done"))
            return
        except SystemExit as stop:
            print(f"\n[stage stopped: {stop}]")
            results.append((title, f"stopped: {stop}"))
            return
        except Exception as exc:
            print(f"\n[stage failed: {type(exc).__name__}: {exc}]")
            # The watch's radio switches itself off; that is the usual cause.
            again = _ask("The watch may have turned Bluetooth off. Turn it back "
                         "on and press Enter to retry, or type s to skip:")
            if again == "s":
                results.append((title, f"failed: {type(exc).__name__}: {exc}"))
                return


async def cmd_session(args):
    """Everything in one guided run, written to one report."""
    import datetime
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M")
    path = os.path.expanduser(f"~/ollee-report-{stamp}.txt")
    report = open(path, "w")
    screen = sys.stdout
    sys.stdout = _Tee(screen, report)
    results, answers = [], []
    address = args.address

    def ns(**kw):
        base = dict(address=address, quiet=False, yes=True, force=False)
        base.update(kw)
        return argparse.Namespace(**base)

    try:
        print(f"Ollee session report {stamp}, watch {address}")
        print("Before starting: watch Bluetooth on, Ollee app quit, phone "
              "Bluetooth off.")

        # 1. Reads. Nothing on the watch changes.
        await _stage("1. Services", lambda: cmd_gatt(ns()), results)
        await _stage("2. Stock reads", lambda: cmd_stock(ns()), results)
        await _stage("3. Forge slots", lambda: cmd_slots(ns()), results)

        # 2. Survey. Empty requests only; 0x20 and 0x21 are never sent.
        if _ask("Survey unknown commands? About 3 minutes. Watch the watch "
                "while it runs. [Y/n]") != "n":
            await _stage("4a. Survey 0x42-0x4F",
                         lambda: cmd_survey(ns(start="42", end="4f", timeout=2.5,
                                               gap=0.4, include_known=False)),
                         results)
            await _stage("4b. Survey 0x22-0x41",
                         lambda: cmd_survey(ns(start="22", end="41", timeout=2.5,
                                               gap=0.4, include_known=False)),
                         results)
            changed = _ask("Did the watch's screen change, beep, or reset during "
                           "the survey? Describe, or press Enter for no:")
            answers.append(("Watch changed during survey", changed or "no"))
        else:
            results.append(("4. Survey", "skipped"))

        # 3. The first settings write, checked by ear.
        if _ask("Test the settings write on audio mute? [Y/n]") != "n":
            await _stage("5a. Audio mute ON",
                         lambda: cmd_set(ns(setting="audio mute", value="on")),
                         results)
            answers.append(("Silent after mute on",
                            _ask("Press a button on the watch. Was it silent? [y/n]")))
            await _stage("5b. Audio mute OFF",
                         lambda: cmd_set(ns(setting="audio mute", value="off")),
                         results)
            answers.append(("Beeps back after mute off",
                            _ask("Press a button again. Does it beep? [y/n]")))
        else:
            results.append(("5. Settings write", "skipped"))

        # 4. Face install, only with a slot the user chooses to give up.
        slot = _ask("Install Coin Flip to test the face install? It OVERWRITES a "
                    "slot. Type A, B or C, or press Enter to skip:").upper()
        if slot in ("A", "B", "C"):
            await _stage(f"6. Install Coin Flip to Forge {slot}",
                         lambda: cmd_install(ns(file=os.path.join(
                             os.path.dirname(os.path.abspath(__file__)),
                             "..", "Faces", "CoinFlip.js"),
                             slot=slot, name="Coin", strip=False)),
                         results)
            answers.append(("Coin Flip runs on the watch",
                            _ask(f"Press M to reach Forge {slot}, then A. Does it "
                                 "flip? [y/n]")))
        else:
            results.append(("6. Install", "skipped"))

        # 5. Timing. Mostly waiting.
        if _ask("Run the timing tests? About 5 minutes, mostly waiting. [Y/n]") != "n":
            await _stage("7a. Watchdog: idle drop",
                         lambda: cmd_watchdog(ns(mode="idle", limit=600.0)),
                         results)
            await _stage("7b. Watchdog: reconnect x5",
                         lambda: cmd_watchdog(ns(mode="reconnect", limit=30.0,
                                                 count=5, gap=5.0)),
                         results)
        else:
            results.append(("7. Timing", "skipped"))

        print("\n" + "=" * 60)
        print("SUMMARY")
        print("=" * 60)
        for title, outcome in results:
            print(f"  {title:<40} {outcome}")
        if answers:
            print("\nWhat you observed:")
            for question, answer in answers:
                print(f"  {question:<40} {answer or '(no answer)'}")
    finally:
        sys.stdout = screen
        report.close()

    print(f"\nReport saved: {path}")
    print("Send that file back.")


SESSION5_TESTS = [
    ("Alarms (0x25)", "write, preview, daily 5 nudge; put back", test_alarm),
    ("Ring names (0x25)", "plays rings 0-15 one by one", test_rings),
    ("Face list (0x36)", "hides one stock face, you name it", test_faces),
]


# ------------------------------------------------------------- session 6
#
# One pass over everything still open, in as little time as possible.
# Nothing is put back: the wearer fixes it all in the app afterwards, from the
# list printed at the end. All the Deck's writes go in one connection, then
# one tour of the watch answers for all of them. Every step reruns alone:
#     session6 ADDRESS --only look           one step (or several: look,rings)
#     session6 ADDRESS --from app            that step and everything after
#     session6 ADDRESS --only settings --round 5
#     session6 ADDRESS --list                the step names

S6 = {}          # what earlier steps learned, for later questions
S6_UNDO = []     # human-readable "was / now" lines for the end of the run
START6 = os.path.expanduser("~/ollee-start6.json")
# The alarm and face records as the Deck left them, so rerunning `writes`
# does not nudge the alarm a second minute or swap the faces back.
APPLIED6 = os.path.expanduser("~/ollee-applied6.json")
# Texts the probe has ever written to the databank; cleanup clears only these.
DATABANK_TEST_TEXTS = {"COBWEBS", "SPIDERS", "TYPE 1", "TYPE 2", "TYPE 3",
                       "TYPE 4", "TYPE 5", "ABCDEFGHIJKLMNOPQRST"}
# The app's entry types, in the order its menu lists them. 1-3 were seen on
# the watch as P, L, N; 4 and 5 are what session 6 checks.
DATABANK_TYPES = ["none", "phone", "list", "note", "reminder", "password"]
# Weekday names, two letters each, Monday first. Letter + digit, so whichever
# pair the watch shows names the day it picked.
WEEKDAYS_TEST = b"A1B2C3D4E5F6G7"
# Ring numbers = the app's Alarm Chime list, top to bottom, with Custom
# (listed first in the app) stored as 15. The nine numbers seen on the watch
# before the list was read all match it.
RINGS_KNOWN = dict(enumerate(RING_NAMES))
# Spot check only: three numbers named from the list alone.
RINGS_TO_PLAY = [1, 9, 14]
# Settings rounds for session 6, from the app's own menus (9 Dec). Each round
# changes two pickers to targets chosen so the (old -> new) byte values cannot
# be confused between them, whichever encoding the watch uses: menu index,
# or the value itself (seconds, hour, level). So one app visit maps two.
# Read on 7 Dec: 02 1f 3b 0d | 00 00 00 05 ff 00 ff 00 00 00 00 98 00
# Mapped by the 9 Dec visits: auto sleep (7), brightness (12), deep sleep
# (14), the three volumes (15), weekday display (16); power profile is a
# preset (it flipped Night DND, Motion and Auto sleep, and stored nothing of
# its own); the timer is 0x2C. These visits settle what is left.
SETTINGS6_VISITS = [
    [("Time format (Time Settings page; let it send): Toggle -> 24H",
      [(0, 2, "menu index"), (0, 1, "12h/24h")]),
     ("LIGHT button: 5 seconds -> 2 seconds", [(5, 2, "seconds"), (4, 2, "menu index")]),
     ("Favorite shortcut: Double Press L -> Hold L", [(1, 0, "menu index")])],
    [("Time format: 24H -> AM/PM", [(2, 1, "menu index"), (1, 0, "12h/24h")]),
     ("LIGHT button: 2 seconds -> Hold only", [(2, 0, "seconds / menu index")]),
     ("Timer tab: set the timer to 01 h 02 min 03 sec AND turn Interval timer "
      "mode on", [])],
]
SETTINGS_HINTS = {name: hints for visit in SETTINGS6_VISITS for name, hints in visit}
SETTINGS6_ROUNDS = ["  AND  ".join(name for name, _ in visit) for visit in SETTINGS6_VISITS]
# Pulsometer beats needs no round: 0x30 byte 4 holds the count itself
# (0x14 = 20, as the app shows), and 0x31 writes it.


def explain_settings(suggestion, before, after):
    """Name the settings byte each picker landed in, from SETTINGS_HINTS."""
    old = before.get(T_CONFIG, (None, None))
    new = after.get(T_CONFIG, (None, None))
    if old[0] != "data" or new[0] != "data" or len(old[1]) != len(new[1]):
        return
    moved = [(i, x, y) for i, (x, y) in enumerate(zip(old[1], new[1])) if x != y and i >= 4]
    names = [n for n in SETTINGS_HINTS if n in suggestion and SETTINGS_HINTS[n]]
    if names and not moved:
        print("  => the settings block did not move. Did the app send? Type r at the "
              "next prompt to redo this round.")
        names = []
    for name in names:
        hits = [(i, x, y, enc) for i, x, y in moved
                for (a, b, enc) in SETTINGS_HINTS[name] if (x, y) == (a, b)]
        if hits:
            for i, x, y, enc in hits:
                print(f"  => {name.split(':')[0]} is settings byte {i} ({enc}: {x:02x} -> {y:02x})")
        else:
            print(f"  => {name.split(':')[0]}: no byte matched; maybe packed bits, "
                  "see the bit lines above")
    others = [f"0x{t:02X}" for t in sorted(set(before) | set(after))
              if t != T_CONFIG and before.get(t) != after.get(t)]
    if others:
        print(f"  ({', '.join(others)} also changed: the app rewrote "
              f"{'it' if len(others) == 1 else 'them'} on connect, or the timer)")
    if names and moved and not any(
            (x, y) == (a, b) for _, x, y in moved for n in names
            for (a, b, _e) in SETTINGS_HINTS[n]):
        print("  (nothing matched: if the app showed different starting values, type r "
              "and redo the round with what you actually changed)")


# Reads that settings rounds can move. The full sweep (unknown targets too)
# runs only at the start and the end.
FAST_READS = SNAPSHOT_READS


def _undo(what, was, now):
    S6_UNDO.append(f"{what}: was {was}, now {now}")


S6_MEDIA = []    # screenshots and videos the run asked for, listed at the end


# What each step will ask you to record, said before the run starts.
MEDIA_BY_STEP = {
    "look": ["VIDEO: every face, pressing M from the Clock face back to the Clock",
             "SCREENSHOT: the databank test entries on the watch and in the app"],
    "buttons": ["VIDEO (optional): the watch while the button codes are sent"],
    "settings": ["SCREENSHOT: each app screen you change, before and after",
                 "SCREENSHOT: the Timer tab before and after (with the presets list)",
                 "SCREENSHOT: the app's Databank and Faces screens on the first visit"],
}


def _media(what):
    """Say plainly that a screenshot or video is wanted, and remember it."""
    print(f"\n  [SCREENSHOT/VIDEO] {what}")
    if what not in S6_MEDIA:
        S6_MEDIA.append(what)


def _json_load(path):
    import json
    try:
        with open(path) as f:
            return json.load(f)
    except (OSError, ValueError):
        return {}


def _json_save(path, data):
    import json
    with open(path, "w") as f:
        json.dump(data, f)


def _save_snapshot(shot, path):
    _json_save(path, {f"{t:02x}": [kind, value.hex() if isinstance(value, bytes) else value]
                      for t, (kind, value) in shot.items()})


def _load_snapshot(path):
    return {int(t, 16): (kind, bytes.fromhex(v) if kind == "data" else v)
            for t, (kind, v) in _json_load(path).items()}


async def s6_keepalive(address, args):
    if _ask("Press M until the Heartbeat face (Forge) is showing and leave it "
            "there. Enter to start the 5 minutes, or n if Heartbeat is not "
            "installed:") == "n":
        print("Skipped: needs Faces/Heartbeat.js in a Forge slot.")
        return
    await cmd_heartbeat(argparse.Namespace(address=address, minutes=5.0))


async def s6_clock(address, args):
    await test_time(address)


async def _w_name(link, applied):
    original = await link.request(T_NAME_READ, b"", 4.0)
    if original is None or len(original) != 6:
        raise SystemExit("0x2E did not give 6 bytes; name tag not touched")
    original = bytes(original)
    if original == b"COBWEB":
        print("Name tag: already COBWEB")
        return
    got, ok = await _write_verified(link, T_NAME_WRITE, b"COBWEB", T_NAME_READ,
                                    lambda r: r == b"COBWEB")
    print(f"Name tag {original!r} -> 'COBWEB': {_verdict(ok)}")
    _undo("Name tag", repr(original.decode("ascii", "replace")), "'COBWEB'")


async def _w_time(link, applied):
    original = await link.request(T_TIMEDISPLAY_READ, b"", 4.0)
    if original is None or len(original) != 18:
        raise SystemExit("0x35 did not give 18 bytes; time display not touched")
    original = bytes(original)
    offset = int.from_bytes(original[0:4], "big", signed=True)
    if original[4:] == WEEKDAYS_TEST:
        print(f"World time / weekdays: already applied (offset {offset / 3600:+.1f} h)")
        return
    new = (offset + 3600).to_bytes(4, "big", signed=True) + WEEKDAYS_TEST
    got, ok = await _write_verified(link, T_TIMEDISPLAY_WRITE, new,
                                    T_TIMEDISPLAY_READ, lambda r: r == new)
    print(f"World time {offset / 3600:+.1f} h -> {(offset + 3600) / 3600:+.1f} h, weekday "
          f"names {original[4:].decode('ascii', 'replace')!r} -> "
          f"{WEEKDAYS_TEST.decode()!r}: {_verdict(ok)}")
    _undo("World time offset", f"{offset / 3600:+.1f} h", f"{(offset + 3600) / 3600:+.1f} h")
    _undo("Weekday names", original[4:].decode("ascii", "replace"), WEEKDAYS_TEST.decode())


async def _w_alarms(link, applied):
    original = await link.request(T_ALARMS, b"", 4.0)
    if original is None or len(original) != 33:
        raise SystemExit("0x2B did not give 33 bytes; alarms not touched")
    original = bytes(original)
    if applied.get("alarms") == original.hex():
        print("Alarms: already nudged by an earlier run")
        return
    new = bytearray(original)
    new[4] = (new[4] + 1) % 60                    # main alarm minute
    new[7] = next((m for m in SNOOZE_OPTIONS if m > new[7]), SNOOZE_OPTIONS[0])
    new[29] = (new[29] + 1) % 60                  # daily 5 minute
    new = bytes(new)
    got, ok = await _write_verified(link, T_ALARM_WRITE, alarm_write_payload(new),
                                    T_ALARMS, lambda r: r[:32] == new[:32])
    print(f"Alarms, one write (main minute +1, snooze next option, daily 5 minute +1; "
          f"on/off untouched): {_verdict(ok)}")
    for a, b in zip(decode_alarms(original), decode_alarms(got or b"")):
        print(f"  {a}" if a == b else f"  {a}\n    -> {b}")
    if got:
        print(f"  instrument byte 32 {original[32]} -> {got[32]} (0x25 does not carry it)")
        if ok:
            applied["alarms"] = got.hex()
    _undo("Main alarm", f"{original[3]:02d}:{original[4]:02d}", f"{new[3]:02d}:{new[4]:02d}")
    _undo("Snooze period", f"{original[7]} min", f"{new[7]} min")
    _undo("Daily alarm 5", f"{original[28]:02d}:{original[29]:02d}",
          f"{new[28]:02d}:{new[29]:02d}")


async def _w_databank(link, applied):
    tests = [(4, "TYPE 4"), (5, "TYPE 5"), (0, "ABCDEFGHIJKLMNOPQRST")]
    bank = await _read_databank(link)
    if bank is None or len(bank) != DATABANK_COUNT * DATABANK_ENTRY:
        raise SystemExit("0x3C did not give 220 bytes; databank not touched")
    entries = databank_entries(bank)
    free = [i for i in range(DATABANK_COUNT)
            if not entries[i][1] or entries[i][1] in DATABANK_TEST_TEXTS]
    if not free:
        raise SystemExit("every databank entry holds your own data; clear one "
                         "in the app, then: session6 ADDRESS --only writes")
    tests = tests[:len(free)]
    used = free[-len(tests):]
    new = bytearray(bank)
    for i, (kind, text) in zip(used, tests):
        new[i * DATABANK_ENTRY:(i + 1) * DATABANK_ENTRY] = databank_entry_bytes(kind, text)
    new = bytes(new)
    if new == bank:
        print("Databank: test entries already in place")
        return
    ok = await _write_bank_until(link, new, new)
    print(f"Databank, one write, {len(tests)} entries: {_verdict(ok)}")
    for i, (kind, text) in zip(used, tests):
        print(f"  entry {i + 1}: type {kind} ({DATABANK_TYPES[kind]}) {text!r}")
        _undo(f"Databank entry {i + 1}", repr(entries[i][1] or "blank"), repr(text))


def _face_changes(original):
    """Swap two faces' order, hide one, favourite one. Returns (bytes, notes)."""
    recs = [list(original[i:i + 6]) for i in range(0, len(original), 6)]
    shown = sorted((r for r in recs if not r[2]), key=lambda r: r[5])
    by_id = {r[0]: r for r in recs}
    notes = []
    movable = [r for r in shown if r[3] and r[0] != 4]
    if len(movable) >= 2:
        a, b = movable[0], movable[1]
        a[5], b[5] = b[5], a[5]
        notes.append(f"swapped the order of IDs {a[0]} and {b[0]}")
    swapped = {r[0] for r in movable[:2]}
    # Not the Clock, not the two swapped, and preferably not IDs 22-24, which
    # are new on this firmware and may be the Forge slots.
    hideable = [r for r in shown if r[1] and r[0] != 4 and r[0] not in swapped]
    hideable = [r for r in hideable if r[0] < 22] or hideable
    hidden = hideable[-1] if hideable else None
    if hidden:
        hidden[2] = 1
        notes.append(f"hid ID {hidden[0]}")
    favourite = next((r for r in shown if not r[4] and r[0] != 4
                      and r[0] not in swapped and r is not hidden), None)
    if favourite:
        favourite[4] = 1
        notes.append(f"made ID {favourite[0]} a favourite")
    return b"".join(bytes(by_id[r[0]]) for r in recs), notes


async def _w_faces(link, applied):
    original = await link.request(T_FACES, b"", 4.0)
    if original is None or len(original) % 6:
        raise SystemExit("0x37 did not give whole 6-byte records; faces not touched")
    original = bytes(original)
    if applied.get("faces") == original.hex():
        print("Faces: already changed by an earlier run")
        return
    payload, notes = _face_changes(original)
    if payload == original:
        print("Faces: nothing can be moved, hidden or favourited")
        return
    got, ok = await _write_verified(link, T_FACES_WRITE, payload, T_FACES,
                                    lambda r: r == payload)
    print("Faces, one write: " + ", ".join(notes) + f": {_verdict(ok)}")
    if ok:
        applied["faces"] = payload.hex()
    _undo("Faces", "as before", ", ".join(notes))


async def s6_writes(address, args):
    """Every Deck write in one connection. No questions: `look` asks them."""
    applied = _json_load(APPLIED6)
    S6["wrote"] = True
    client, link = await _open(address)
    try:
        for write in (_w_name, _w_time, _w_alarms, _w_databank, _w_faces):
            try:
                await write(link, applied)
            except SystemExit as stop:
                print(f"[skipped: {stop}]")
    finally:
        await client.__aexit__(None, None, None)
        _json_save(APPLIED6, applied)


async def s6_look(address, args):
    """One tour of the watch for everything `writes` changed."""
    import datetime
    client, link = await _open(address)
    try:
        name = await link.request(T_NAME_READ, b"", 4.0)
        times = await link.request(T_TIMEDISPLAY_READ, b"", 4.0)
        alarms = await link.request(T_ALARMS, b"", 4.0)
        bank = await _read_databank(link)
        faces = await link.request(T_FACES, b"", 4.0)
    finally:
        await client.__aexit__(None, None, None)
    print("\nWhat the watch stores now:")
    if name:
        print(f"  name tag {bytes(name)!r}")
    today = datetime.date.today().weekday()
    pair = "??"
    if times and len(times) == 18:
        offset = int.from_bytes(times[0:4], "big", signed=True)
        pair = bytes(times[4 + 2 * today:6 + 2 * today]).decode("ascii", "replace")
        print(f"  world time {offset / 3600:+.1f} h, weekdays "
              f"{bytes(times[4:]).decode('ascii', 'replace')!r} (today = {pair!r})")
    if alarms and len(alarms) == 33:
        print("  " + decode_alarms(bytes(alarms))[0])
    tests = []
    if bank and len(bank) == DATABANK_COUNT * DATABANK_ENTRY:
        tests = [(i + 1, k, t) for i, (k, t) in enumerate(databank_entries(bytes(bank)))
                 if t in DATABANK_TEST_TEXTS]
        for n, k, t in tests:
            print(f"  databank entry {n}: type {k} ({DATABANK_TYPES[k] if k < 6 else '?'}) {t!r}")
    shown = []
    if faces and len(faces) % 6 == 0:
        recs = [bytes(faces[i:i + 6]) for i in range(0, len(faces), 6)]
        shown = sorted((r for r in recs if not r[2]), key=lambda r: r[5])
        favs = [r[0] for r in recs if r[4]]
        print(f"  {len(shown)} faces showing, IDs in order: "
              + ", ".join(str(r[0]) for r in shown) + f"; favourite IDs {favs}")

    print("\nOne tour of the watch. Answer as you go.")
    _media("VIDEO: from the Clock face, press M through every face and back to "
           "the Clock (names the face IDs; typing them is optional)")
    typed = _ask(f"Type what each face shows, in order, separated by commas "
                 f"({len(shown)} expected), or v if the video covers it:")
    labels = [x.strip() for x in typed.split(",") if x.strip()]
    if shown and len(labels) == len(shown):
        print("Face IDs (M order = the order byte):")
        for r, label in zip(shown, labels):
            print(f"  ID {r[0]:2d} = {label}")
    elif shown:
        print(f"Typed {len(labels)}, expected {len(shown)}: matched by hand later.")
    _ask(f"Clock face: what does the weekday show (expected {pair})? Then HOLD "
         "ALARM on the Clock face: does the name tag say COBWEB?")
    _ask("World Time face: is it one hour later than before? (yes / no / "
         "what it shows):")
    if tests:
        _media("SCREENSHOT: the watch showing databank entries "
               + ", ".join(str(n) for n, _, _ in tests)
               + ", and the app's Databank screen with the same entries")
        _ask("Databank: what do entries " + ", ".join(str(n) for n, _, _ in tests)
             + " show (" + ", ".join(f"{t!r} type {k}" for _, k, t in tests)
             + ")? Separate with commas; say if the long one scrolls:")


async def s6_rings(address, args):
    client, link = await _open(address)
    names = dict(RINGS_KNOWN)
    play = list(range(16)) if args.all_rings else RINGS_TO_PLAY
    try:
        original = await link.request(T_ALARMS, b"", 4.0)
        if original is None or len(original) != 33:
            sys.exit("0x2B did not give 33 bytes, so no alarm is touched.")
        original = bytes(original)
        print(f"Spot check of {len(play)} rings named from the app's list "
              "(--all-rings plays all 16). Type each one's name.\n"
              "  r = play it again   Enter = nothing played (try r first: the "
              "watch drops the odd write)")
        for ring in play:
            trial = bytearray(original)
            trial[6] = ring
            while True:
                await link.request(T_ALARM_WRITE, alarm_write_payload(trial, preview=True), 6.0)
                name = _ask(f"Ring {ring}: which one played?")
                if name != "r":
                    break
            if ring in RINGS_KNOWN and name and name.lower() != RINGS_KNOWN[ring].lower():
                print(f"  ring {ring} was taken to be {RINGS_KNOWN[ring]}: check that")
            names[ring] = name or "nothing"
        # Quietly back to its own ring, so the alarm does not wake you to another.
        await _write_verified(link, T_ALARM_WRITE, alarm_write_payload(original),
                              T_ALARMS, lambda r: r[6] == original[6])
    finally:
        await client.__aexit__(None, None, None)
    print("\nRing numbers:")
    for ring in sorted(names):
        print(f"  {ring:2d}  {names[ring]}")


REMOTE_TRIES = [
    (b"\x00\x01\x00", "middle byte 1 (M short?)"),
    (b"\x00\x02\x00", "middle byte 2"),
    (b"\x01\x00\x00", "first byte 1 (A short?)"),
    (b"\x03\x00\x00", "first byte 3 (A long?)"),
    (b"\x00\x00\x01", "last byte 1 (LIGHT)"),
    (b"\x00\x00\x02", "last byte 2"),
]


async def s6_buttons(address, args):
    client, link = await _open(address)
    try:
        config = await link.request(T_CONFIG, b"", 4.0)
        state = None
        if config:
            byte, mask = CONFIG_MAP["EL Bluetooth Safe Mode"]
            state = "ON" if config[byte] & mask else "off"
            print(f"EL Bluetooth Safe Mode is {state} (when on, the light stays "
                  "off while Bluetooth is busy)")
        tries = REMOTE_TRIES
        if config and state == "ON":
            tries = [t for t in REMOTE_TRIES if t[0][2] == 0]
            print("So the LIGHT codes are skipped.")
        print(f"0x38 takes three bytes. 00 03 00 went to the Clock. {len(tries)} more tries.")
        _media("VIDEO (optional): the watch while the button codes are sent")
        _ask("Put the watch on the Clock face, then Enter:")
        for payload, label in tries:
            ack = await link.request(T_REMOTE, payload, 4.0)
            print(f"\nSent {hx(payload)} ({label}): ack {'yes' if ack is not None else 'no'}"
                  + (f", code {link.last_error}" if ack is None and link.last_error else ""))
            _ask("What happened? (Enter = nothing). Back to the Clock face "
                 "before pressing Enter:")
    finally:
        await client.__aexit__(None, None, None)


async def s6_app(address, args):
    print("Opening the app changes nothing by hand, but the app may rewrite things\n"
          "on connect. A snapshot before and after shows what it sends.")
    before = await _snapshot_with_retry(address, FAST_READS)
    if before is None:
        return
    print("\nNow:")
    print("  1. Open the Ollee app and let it connect. Change NOTHING.")
    print("  2. Answer from what the app shows.")
    print("  3. Swipe the app away (phone Bluetooth off if the Deck can't connect).")
    _ask("Alarms tab: main alarm time, snooze period, daily alarm 5 time?")
    _ask("Databank: the type and full text the app shows for the test entries "
         "(TYPE 4, TYPE 5, ABCDEFGHIJKLMNOPQRST):")
    _ask("Faces screen: the order (first few), which are hidden, which is a "
         "favourite:")
    _ask("Settings > Time: world time and weekday names as the app shows them:")
    _ask("Name tag, if the app shows it anywhere:")
    _ask("Swipe the app away now, then Enter:")
    after = await _snapshot_with_retry(address, FAST_READS)
    if after is None:
        return
    S6["after_app"] = after
    print("\nWhat the app rewrote by connecting:")
    for line in diff_snapshots(before, after) or ["nothing"]:
        print("  " + line)


def _app_questions(number):
    """While the app is open on the first visit: how it reads the Deck's writes."""
    if number != 1 or not S6.get("wrote"):
        return
    print("\n  While the app is open (before swiping it away), from what it shows:")
    _media("SCREENSHOT: the app's Databank screen (types and texts of the test "
           "entries) and its Faces screen")
    _ask("Databank entries 7-9: which type does the app give each, and the full "
         "text? e.g. 'reminder TYPE 4, password TYPE 5, none ABCDEFGHIJKLMNOPQRST':")
    _ask("Anything else looking different in the app? Alarms (main 1 min later, "
         "snooze 15), Faces (order, hidden, favourite), World time, name tag. "
         "Describe, or Enter:")


async def s6_settings(address, args):
    print("Visit 1 also covers what the app shows and rewrites when it connects:\n"
          "changes outside the settings block in that round are the app's own.")
    await chime_hunt(address, SETTINGS6_ROUNDS, "SETTINGS HUNT", start=args.round,
                     first=S6.pop("after_app", None), targets=FAST_READS,
                     explain=explain_settings,
                     during=_app_questions if args.round == 1 else None)
    for name in SETTINGS_HINTS:
        if "->" in name and SETTINGS_HINTS[name]:
            setting, change = name.split(":", 1)
            was, now = (x.strip() for x in change.split("->"))
            _undo(setting, was, now)


async def s6_cleanup(address, args):
    """Per-entry clear of the test databank entries, then what changed overall."""
    client, link = await _open(address)
    cleared = []
    try:
        bank = await _read_databank(link)
        if bank is None or len(bank) != DATABANK_COUNT * DATABANK_ENTRY:
            sys.exit("Could not read a 220-byte databank, so nothing is written.")
        for i, (kind, text) in enumerate(databank_entries(bank)):
            if text not in DATABANK_TEST_TEXTS:
                continue
            lo, hi = i * DATABANK_ENTRY, (i + 1) * DATABANK_ENTRY
            new = bank[:lo] + bytes(DATABANK_ENTRY) + bank[hi:]
            ok = await _write_bank_until(link, new, new)
            print(f"Entry {i + 1} ({text!r}) back to blank: {_verdict(ok)}")
            if ok:
                bank = new
                cleared.append(i + 1)
        if not cleared:
            print("No test entries left in the databank.")
    finally:
        await client.__aexit__(None, None, None)
    if os.path.exists(APPLIED6):
        os.remove(APPLIED6)
    if cleared:
        S6_UNDO[:] = [x for x in S6_UNDO if not x.startswith("Databank entry")]
        _ask(f"Databank: entries {', '.join(map(str, cleared))} blank or gone, the "
             "rest as before? [y/n]")
    if os.path.exists(START6):
        print("\nEverything that now differs from the start of the session:")
        now = await _snapshot_with_retry(address)
        if now is not None:
            for line in diff_snapshots(_load_snapshot(START6), now) or ["nothing"]:
                print("  " + line)


# (name, title, function, in the full run). clock and writes ask nothing, so
# they run straight on; rerun them with --only if one reports a MISMATCH.
AUTOMATIC6 = {"clock", "writes"}
SESSION6_STEPS = [
    ("clock", "Set-time layout (sets the clock right itself)", s6_clock, True),
    ("writes", "All Deck writes, one connection, no questions", s6_writes, True),
    ("look", "One tour of the watch for all of them", s6_look, True),
    ("rings", "Spot-check three ring names (optional)", s6_rings, False),
    ("buttons", "Remote button codes", s6_buttons, True),
    ("app", "App visit with no change (settings visit 1 covers it)", s6_app, False),
    ("settings", "Settings rounds in the app", s6_settings, True),
    ("cleanup", "Clear the test entries, list everything changed", s6_cleanup, True),
    ("keepalive", "Bluetooth keep-alive, 5 min (optional)", s6_keepalive, False),
]


async def cmd_session6(args):
    import datetime
    ids = [s[0] for s in SESSION6_STEPS]
    full = [s[0] for s in SESSION6_STEPS if s[3]]
    if args.list:
        for n, (ident, title, _, default) in enumerate(SESSION6_STEPS, start=1):
            print(f"  {n:2d}  {ident:<10} {title}" + ("" if default else "  [--only]"))
        print("\nSettings rounds (--round N):")
        for n, r in enumerate(SETTINGS6_ROUNDS, start=1):
            print(f"  {n:2d}  {r}")
        return
    remembered = os.path.expanduser("~/.ollee-address")
    if args.address:
        with open(remembered, "w") as f:
            f.write(args.address.strip() + "\n")
    elif os.path.exists(remembered):
        args.address = open(remembered).read().strip()
    else:
        sys.exit("Give the watch address once: session6 00:80:E1:... "
                 "(it is remembered after that)")
    if args.only:
        chosen = [x.strip().lower() for x in args.only.split(",") if x.strip()]
        wrong = [x for x in chosen if x not in ids]
        if wrong:
            sys.exit(f"No step called {', '.join(wrong)}. Steps: {', '.join(ids)}")
    elif args.start:
        if args.start not in full:
            sys.exit(f"No step called {args.start}. Steps: {', '.join(full)}")
        chosen = full[full.index(args.start):]
    else:
        chosen = full
    _bleak()
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M")
    tag = "" if chosen == full else "-" + "-".join(chosen[:3])
    path = os.path.expanduser(f"~/ollee-report6-{stamp}{tag}.txt")
    screen = sys.stdout
    report = open(path, "w")
    sys.stdout = _Tee(screen, report)
    results = []
    address = args.address
    steps = {s[0]: (s[1], s[2]) for s in SESSION6_STEPS}
    try:
        print(f"Ollee session 6 report {stamp}, watch {address}")
        print("Steps: " + ", ".join(chosen))
        print("Before you start: Ollee app swiped away (phone Bluetooth off if the "
              "Deck cannot connect),\nwatch on the Clock face, Databank not open. "
              "Nothing is put back; the list at the\nend says what to fix in the app.")
        wanted = [m for ident in chosen for m in MEDIA_BY_STEP.get(ident, [])]
        if wanted:
            print("\nHave your phone ready to record. This run will ask for:")
            for n, what in enumerate(wanted, start=1):
                print(f"  {n}. {what}")
            _ask("Phone ready (camera for the watch, screenshots for the app)? Enter:")
        if chosen == full:
            print("\nStarting snapshot (reads only), so the end can list every change.")
            shot = await _snapshot_with_retry(address)
            if shot is not None:
                _save_snapshot(shot, START6)
            if os.path.exists(APPLIED6):
                os.remove(APPLIED6)
        for n, ident in enumerate(chosen, start=1):
            title, fn = steps[ident]
            label = f"{n}/{len(chosen)} {ident}: {title}"
            while True:
                await _stage(label, lambda f=fn: f(address, args), results)
                if ident in AUTOMATIC6:
                    choice = ""
                    break
                choice = _ask("Enter = next step, r = redo this step, q = stop here:")
                if choice != "r":
                    break
                label = f"{n}/{len(chosen)} {ident} (redo): {title}"
            if choice == "q":
                rest = [x for x in chosen[n:]]
                if rest:
                    print(f"\nStopped. To carry on: session6 ADDRESS --from {rest[0]}")
                break

        print("\n" + "=" * 60)
        print("SUMMARY")
        print("=" * 60)
        for title, outcome in results:
            print(f"  {title:<60} {outcome}")
        if S6_MEDIA:
            print("\nScreenshots / videos to send with this report:")
            for n, what in enumerate(S6_MEDIA, start=1):
                print(f"  {n}. {what}")
        if S6_UNDO:
            print("\nChanged by the Deck (put back in the app if you want them back):")
            for line in S6_UNDO:
                print("  " + line)
    finally:
        sys.stdout = screen
        report.close()
    print(f"\nReport saved: {path}")
    print("Send that file back.")


async def cmd_session5(args):
    """Repair first, then the retests and what session 4 did not reach."""
    import datetime
    _bleak()
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M")
    path = os.path.expanduser(f"~/ollee-report5-{stamp}.txt")
    screen = sys.stdout
    report = open(path, "w")
    sys.stdout = _Tee(screen, report)
    results, observed = [], []
    address = args.address
    try:
        print(f"Ollee session 5 report {stamp}, watch {address}")
        print("Phone Bluetooth OFF and the Ollee app closed, except in the "
              "settings rounds.")
        print("Session 5 tests leave your alarms, rings and faces as they find them.")
        if args.repair:
            await _stage("1. Repair", lambda: cmd_repair(argparse.Namespace(address=address)),
                         results)

        if _ask("2. Bluetooth keep-alive (not heart rate): 8 minutes, leave the "
                "watch and the Deck alone. Run it? [Y/n]") != "n":
            await _stage("2. Keep-alive", lambda: cmd_heartbeat(
                argparse.Namespace(address=address, minutes=8.0)), results)
            observed.append(("Keep-alive count on Forge A above 0",
                             _ask("Press M to Forge A: is the number after "
                                  "'hb' above 0? [y/n]")))

        for n, (title, note, test) in enumerate(SESSION5_TESTS, start=3):
            if _ask(f"{n}. {title}: {note}. Run it? [Y/n]") == "n":
                continue
            await _stage(f"{n}. {title}", lambda t=test: t(address), results)

        if _ask("6. Settings rounds (needs the Ollee app). Run them? [Y/n]") != "n":
            hunt = []

            async def run_settings():
                hunt.extend(await chime_hunt(address, SETTINGS_ROUNDS, "SETTINGS HUNT"))
            await _stage("6. Settings rounds", run_settings, results)
            for what, changes, hits in hunt:
                observed.append((f"Setting: {what}"[:40], f"{len(changes)} change(s)"))

        print("\n" + "=" * 60)
        print("SUMMARY")
        print("=" * 60)
        for title, outcome in results:
            print(f"  {title:<52} {outcome}")
        for question, answer in observed:
            print(f"  {question:<52} {answer or '(no answer)'}")
    finally:
        sys.stdout = screen
        report.close()
    print(f"\nReport saved: {path}")
    print("Send that file back.")


async def cmd_session4(args):
    """Everything still open: keep-alive, every write, chimes, settings."""
    import datetime
    _bleak()
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M")
    path = os.path.expanduser(f"~/ollee-report4-{stamp}.txt")
    screen = sys.stdout
    report = open(path, "w")
    sys.stdout = _Tee(screen, report)
    results, observed = [], []
    address = args.address
    try:
        print(f"Ollee session 4 report {stamp}, watch {address}")
        print("Phone Bluetooth OFF and the Ollee app closed, except when a "
              "round asks for it.")

        if _ask("PART 1. Bluetooth keep-alive (not heart rate): 8 minutes, "
                "leave the watch and the Deck alone. Run it? [Y/n]") != "n":
            await _stage("1. Keep-alive", lambda: cmd_heartbeat(
                argparse.Namespace(address=address, minutes=8.0)), results)
            observed.append(("Keep-alive count on Forge A above 0",
                             _ask("Press M to Forge A: is the number after "
                                  "'hb' above 0? [y/n]")))

        print("\nPART 2. Write tests: each reads, writes, reads back.")
        for n, (title, note, test) in enumerate(WRITE_TESTS, start=1):
            if _ask(f"2.{n} {title}: {note}. Run it? [Y/n]") == "n":
                continue
            await _stage(f"2.{n} {title}", lambda t=test: t(address), results)

        if _ask("PART 3. Chime rounds (needs the Ollee app). Run them? [Y/n]") != "n":
            hunt = []

            async def run_chimes():
                hunt.extend(await chime_hunt(address, start=args.chime_round))
            await _stage("3. Chime rounds", run_chimes, results)
            for what, changes, hits in hunt:
                observed.append((f"Chime: {what}"[:40],
                                 f"{len(changes)} change(s)" + (" + melody" if hits else "")))

        if _ask("PART 4. Settings rounds (needs the Ollee app). Run them? [Y/n]") != "n":
            hunt = []

            async def run_settings():
                hunt.extend(await chime_hunt(address, SETTINGS_ROUNDS, "SETTINGS HUNT"))
            await _stage("4. Settings rounds", run_settings, results)
            for what, changes, hits in hunt:
                observed.append((f"Setting: {what}"[:40], f"{len(changes)} change(s)"))

        print("\n" + "=" * 60)
        print("SUMMARY")
        print("=" * 60)
        for title, outcome in results:
            print(f"  {title:<52} {outcome}")
        for question, answer in observed:
            print(f"  {question:<52} {answer or '(no answer)'}")
    finally:
        sys.stdout = screen
        report.close()
    print(f"\nReport saved: {path}")
    print("Send that file back.")


async def cmd_session3(args):
    """What session 2 left: heartbeat, databank write, chimes, settings."""
    import datetime
    _bleak()
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M")
    path = os.path.expanduser(f"~/ollee-report3-{stamp}.txt")
    screen = sys.stdout
    report = open(path, "w")
    sys.stdout = _Tee(screen, report)
    results, answers = [], []
    address = args.address

    def ns(**kw):
        base = dict(address=address, quiet=False, yes=True, force=False, verbose=False)
        base.update(kw)
        return argparse.Namespace(**base)

    try:
        print(f"Ollee session 3 report {stamp}, watch {address}")
        print("Phone Bluetooth OFF and the Ollee app closed, except when a "
              "round asks for it.")

        if args.only_chimes:
            pass
        elif _ask("1. Heartbeat test: about 8 minutes, leave the watch and the "
                  "Deck alone. Run it? [Y/n]") != "n":
            await _stage("1. Heartbeat vs the watchdog",
                         lambda: cmd_heartbeat(ns(minutes=8.0)), results)
            answers.append(("Forge A count went up (hb n)",
                            _ask("Look at Forge A: is the number after 'hb' "
                                 "above 0? [y/n]")))

        if args.only_chimes:
            pass
        elif _ask("2. Databank write: puts COBWEBS in an empty entry, you check "
                  "it, then it is removed. Run it? [Y/n]") != "n":
            await _stage("2. Databank write and restore",
                         lambda: cmd_databank_test(ns(text="COBWEBS", yes=False,
                                                      entry=None, overwrite=False)),
                         results)
            answers.append(("Databank showed COBWEBS",
                            _ask("Did the watch show COBWEBS in the databank? [y/n]")))

        if _ask("3. Chime rounds: needs the Ollee app. Run them? [Y/n]") != "n":
            hunt = []

            async def run_chimes():
                hunt.extend(await chime_hunt(address, start=args.chime_round))
            await _stage("3. Chime hunt", run_chimes, results)
            for what, changes, hits in hunt:
                answers.append((f"Chime: {what}"[:40],
                                f"{len(changes)} change(s)" + (" + melody" if hits else "")))

        if _ask("4. Settings rounds: needs the Ollee app. Run them? [Y/n]") != "n":
            hunt = []

            async def run_settings():
                hunt.extend(await chime_hunt(address, SETTINGS_ROUNDS, "SETTINGS HUNT"))
            await _stage("4. Settings hunt", run_settings, results)
            for what, changes, hits in hunt:
                answers.append((f"Setting: {what}"[:40], f"{len(changes)} change(s)"))

        print("\n" + "=" * 60)
        print("SUMMARY")
        print("=" * 60)
        for title, outcome in results:
            print(f"  {title:<52} {outcome}")
        if answers:
            print("\nWhat you observed:")
            for question, answer in answers:
                print(f"  {question:<40} {answer or '(no answer)'}")
    finally:
        sys.stdout = screen
        report.close()
    print(f"\nReport saved: {path}")
    print("Send that file back.")


async def cmd_session2(args):
    """The follow-up run: everything the first report raised."""
    import datetime
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M")
    path = os.path.expanduser(f"~/ollee-report2-{stamp}.txt")
    report = open(path, "w")
    screen = sys.stdout
    sys.stdout = _Tee(screen, report)
    results, answers = [], []
    address = args.address
    here = os.path.dirname(os.path.abspath(__file__))
    _bleak()  # stop here, not at every stage, if bleak is missing

    def ns(**kw):
        base = dict(address=address, quiet=False, yes=True, force=False, verbose=False)
        base.update(kw)
        return argparse.Namespace(**base)

    def face(name):
        return os.path.join(here, "..", "Faces", name)

    try:
        print(f"Ollee follow-up report {stamp}, watch {address}")

        await _stage("1. Slots as they stand", lambda: cmd_slots(ns()), results)

        if _ask("Install the Heartbeat test face to Forge A? A already holds Coin "
                "Flip after the earlier bug, so nothing more is lost. [Y/n]") != "n":
            await _stage("2. Install Heartbeat to Forge A",
                         lambda: cmd_install(ns(file=face("Heartbeat.js"), slot="A",
                                                name="Heartbeat", strip=False)),
                         results)
            answers.append(("Heartbeat shows on Forge A",
                            _ask("Press M to Forge A. Does it show 'hb'? [y/n]")))
            if _ask("Run the heartbeat test? About 8 minutes; leave everything "
                    "alone. [Y/n]") != "n":
                await _stage("3. Heartbeat vs the watchdog",
                             lambda: cmd_heartbeat(ns(minutes=8.0)), results)

        slot = _ask("Verify the slot fix by installing Coin Flip to B or C? That "
                    "slot's face is replaced — only if you have its file. Type B "
                    "or C, or Enter to skip:").upper()
        if slot in ("B", "C"):
            await _stage(f"4. Install Coin Flip to Forge {slot} (slot fix check)",
                         lambda: cmd_install(ns(file=face("CoinFlip.js"), slot=slot,
                                                name="Coin", strip=False)),
                         results)
            answers.append((f"Coin Flip runs on Forge {slot}",
                            _ask(f"Press M to Forge {slot}, then A. Does it flip? [y/n]")))
            answers.append(("Forge A still shows 'hb'",
                            _ask("Now Forge A: does it still show 'hb'? This is the "
                                 "real test. [y/n]")))

        await _stage("6. Second write: steps goal +1 and back",
                     lambda: cmd_activity_test(ns()), results)
        await _stage("7. Action 0x2D",
                     lambda: cmd_raw(ns(target="2d", payload="", timeout=4.0)),
                     results)
        answers.append(("0x2D made the watch beep",
                        _ask("Did the watch just beep or do anything? Describe, or "
                             "Enter for no:") or "no"))
        await _stage("8. Databank", lambda: cmd_databank(ns()), results)
        if _ask("Test writing the databank? Writes entry 10, which you then check "
                "on the watch, then puts it back. [Y/n]") != "n":
            await _stage("8b. Databank write and restore",
                         lambda: cmd_databank_test(ns(text="COBWEBS", yes=False,
                                                     entry=None, overwrite=False)),
                         results)
            answers.append(("Databank showed COBWEBS",
                            _ask("Did the watch show COBWEBS in the databank? [y/n]")))
        await _stage("9. Advertising interval",
                     lambda: cmd_adinterval(ns(seconds=60.0)), results)
        if _ask("Hunt for the chime settings? Needs the Ollee app on your "
                "phone, about 2 minutes a round. [Y/n]") != "n":
            hunt = []

            async def run_hunt():
                hunt.extend(await chime_hunt(address))
            await _stage("10. Chime hunt", run_hunt, results)
            for what, changes, hits in hunt:
                answers.append((f"Chime: {what}"[:40],
                                f"{len(changes)} change(s)" + (" + melody" if hits else "")))

        print("\n" + "=" * 60)
        print("SUMMARY")
        print("=" * 60)
        for title, outcome in results:
            print(f"  {title:<52} {outcome}")
        if answers:
            print("\nWhat you observed:")
            for question, answer in answers:
                print(f"  {question:<40} {answer or '(no answer)'}")
    finally:
        sys.stdout = screen
        report.close()
    print(f"\nReport saved: {path}")
    print("Send that file back.")


async def cmd_raw(args):
    """Send any target with any payload and show the reply.

    The instrument for testing a command byte the moment a capture reveals
    one. Unknown targets are not necessarily safe: see the warning in
    Docs/device-settings.md before guessing.
    """
    BleakClient, _ = _bleak()
    target = int(args.target, 16)
    payload = bytes.fromhex(args.payload.replace(" ", "")) if args.payload else b""
    if not 0 <= target <= 0xFF:
        sys.exit("Target must be one byte.")
    if target in FORBIDDEN and not args.force:
        sys.exit(f"Target 0x{target:02X} is on the do-not-send list: "
                 f"{FORBIDDEN[target]}.\nPass --force only if you are certain.")

    print(f"target 0x{target:02X}, payload {hx(payload) or '(empty)'} "
          f"({len(payload)} bytes), expecting a reply on 0x{(target + 0x20) & 0xFF:02X}")
    print(f"frame: {hx(frame(target, payload))}\n")

    if not args.yes:
        answer = input("An unknown target may do anything. Send it? [y/N] ")
        if answer.strip().lower() != "y":
            sys.exit("Not sent.")

    print(f"\nConnecting to {args.address} ...")
    async with BleakClient(args.address, timeout=30.0) as client:
        print("Connected.\n")
        link = Link(client, verbose=True)
        await link.start()
        reply = await link.request(target, payload, args.timeout)
        print()
        if reply is None:
            print(f"No reply on 0x{(target + 0x20) & 0xFF:02X}. Either the target is "
                  "unused, it needs a payload it did not get, or it answers elsewhere.")
        else:
            print(f"Reply payload: {hx(reply) or '(empty)'}")
            if reply:
                print(f"As text: {printable(reply)!r}")
                print(f"As bytes: {list(reply)}")


async def cmd_selftest(args):
    """Check the framing against vectors the Swift suite also asserts."""
    failures = 0

    def check(label, condition):
        nonlocal failures
        print(("PASS " if condition else "FAIL ") + label)
        if not condition:
            failures += 1

    check("CRC-16/CCITT-FALSE check value 0x29B1", crc16(b"123456789") == 0x29B1)
    check("name-tag vector (independent implementation)",
          frame(0x2F, b"Hello ") == bytes([0x00, 0x0C, 0xAA, 0x55, 0xC0, 0xC2,
                                           0x02, 0x2F, 0x48, 0x65, 0x6C, 0x6C, 0x6F, 0x20]))
    check("probe frame 0x39",
          frame(T_PROBE) == bytes([0x00, 0x06, 0xAA, 0x55, 0xDC, 0x17, 0x02, 0x39]))
    check("length field is payload + 6",
          all((frame(T_CHUNK, b"Z" * n)[0] << 8 | frame(T_CHUNK, b"Z" * n)[1]) == n + 6
              for n in (0, 1, 20, 200, 205)))
    check("reply targets are request + 0x20",
          all((t + 0x20) & 0xFF == r for t, r in
              ((0x39, 0x59), (0x3D, 0x5D), (0x3E, 0x5E),
               (0x3F, 0x5F), (0x40, 0x60), (0x41, 0x61))))

    built = frame(0x5F, bytes([2, 7]))
    check("round trip", parse(built) == (0x5F, bytes([2, 7]), len(built)))
    check("bad CRC rejected", parse(built[:4] + b"\x00\x00" + built[6:])[2] == -1)
    check("partial frame waits for more", parse(built[:-1])[2] == 0)
    check("implausible length resynchronises",
          parse(b"\xff\xff\x00\x00\x00\x00\x00\x00")[2] == -1)
    check("8158 bytes is 41 chunks",
          (MAX_SCRIPT + CHUNK_BYTES - 1) // CHUNK_BYTES == 41)
    check("// inside a string survives stripping",
          strip_comments('var u = "http://x"; // gone\n').strip() == 'var u = "http://x";')

    print()
    if failures:
        print(f"{failures} check(s) failed: the framing here does not match the Swift.")
        sys.exit(1)
    print("Framing matches. Safe to go on to: scan, gatt, slots.")


# -------------------------------------------------------------------- main

PLACEHOLDER = "AA:BB:CC:DD:EE:FF"


def check_address(args):
    """The examples all use a placeholder, which is easy to paste by mistake."""
    address = getattr(args, "address", None)
    if address and "X" in address.upper() and ":" in address:
        sys.exit(f"{address} is still the placeholder. Set your real address "
                 "first, e.g.\n  W=00:80:E1:..:..:..\nor find it with:\n"
                 "  ollee_probe.py scan")
    if address and address.upper() == PLACEHOLDER:
        sys.exit(f"{PLACEHOLDER} is the example address from the docs, not your "
                 "watch.\n\nRun this first to find the real one:\n"
                 "  ollee_probe.py scan")


def main():
    parser = argparse.ArgumentParser(
        description="Probe an Ollee Watch's BLE protocol.",
        epilog="The watch holds one link: turn off phone Bluetooth and quit the Ollee app.",
    )
    parser.add_argument("--quiet", action="store_true", help="hide the frame-by-frame hex")
    sub = parser.add_subparsers(dest="command", required=True)

    p = sub.add_parser("watchdog", help="measure the inactivity watchdog and recovery")
    p.add_argument("address")
    p.add_argument("mode", choices=["idle", "reset", "hold", "reconnect", "advertising"])
    p.add_argument("--limit", type=float, default=600.0, help="seconds to wait before giving up")
    p.add_argument("--at", type=float, default=90.0, help="reset mode: when to probe")
    p.add_argument("--interval", type=float, default=120.0, help="hold mode: keep-alive spacing")
    p.add_argument("--minutes", type=float, default=10.0, help="hold mode: how long to hold")
    p.add_argument("--count", type=int, default=5, help="reconnect mode: attempts")
    p.add_argument("--gap", type=float, default=5.0, help="reconnect mode: pause between")
    p.set_defaults(run=cmd_watchdog)

    p = sub.add_parser("stock", help="read version, battery, clock, name tag, settings, faces, alarms (read-only)")
    p.add_argument("address")
    p.set_defaults(run=cmd_stock)

    p = sub.add_parser("config", help="read the settings block, and diff it (read-only)")
    p.add_argument("address")
    p.add_argument("--save", metavar="NAME", help="save this block under a name")
    p.add_argument("--diff", metavar="NAME", help="compare against a saved block")
    p.add_argument("--round", type=int, metavar="N",
                   help="record round N of the grouped plan")
    p.set_defaults(run=cmd_config)

    p = sub.add_parser("set", help="change one mapped setting (writes)")
    p.add_argument("address")
    p.add_argument("setting", help="part of a setting's name, e.g. 'gestures'")
    p.add_argument("value", choices=["on", "off"])
    p.add_argument("--yes", action="store_true", help="skip the confirmation")
    p.set_defaults(run=cmd_set)

    p = sub.add_parser("plan", help="the fast way to map the settings block")
    p.set_defaults(run=cmd_plan, sync=True)

    p = sub.add_parser("solve", help="turn the recorded rounds into a bit map")
    p.set_defaults(run=cmd_solve, sync=True)

    p = sub.add_parser("session2", help="the follow-up run, guided, into one report")
    p.add_argument("address")
    p.set_defaults(run=cmd_session2)

    p = sub.add_parser("session6", help="everything still open, one pass, no undo; "
                       "--only / --from to rerun steps")
    p.add_argument("address", nargs="?")
    p.add_argument("--only", metavar="STEP[,STEP]", help="run just these steps")
    p.add_argument("--from", dest="start", metavar="STEP",
                   help="start at this step and run the rest")
    p.add_argument("--round", type=int, default=1, metavar="N",
                   help="settings step: start at round N")
    p.add_argument("--all-rings", action="store_true",
                   help="rings step: play all 16, not just the unnamed ones")
    p.add_argument("--list", action="store_true", help="list the steps")
    p.set_defaults(run=cmd_session6)

    p = sub.add_parser("session5", help="keep-alive, alarm/ring/face retests, settings")
    p.add_argument("address")
    p.add_argument("--repair", action="store_true",
                   help="run the 7 Dec repair first (not needed if the app fixed things)")
    p.set_defaults(run=cmd_session5)

    p = sub.add_parser("session4", help="keep-alive, every write test, chimes, settings")
    p.add_argument("address")
    p.add_argument("--chime-round", type=int, default=2, metavar="N",
                   help="start the chime rounds at round N (default 2)")
    p.set_defaults(run=cmd_session4)

    p = sub.add_parser("repair", help="undo what the 7 Dec tests left (alarms, face 5, entry 9)")
    p.add_argument("address")
    p.set_defaults(run=cmd_repair)

    p = sub.add_parser("write-tests", help="every untested write, one by one")
    p.add_argument("address")
    p.set_defaults(run=cmd_write_tests)

    p = sub.add_parser("session3", help="heartbeat, databank write, chimes, settings")
    p.add_argument("address")
    p.add_argument("--only-chimes", action="store_true",
                   help="skip heartbeat and databank, go straight to the rounds")
    p.add_argument("--chime-round", type=int, default=1, metavar="N",
                   help="start the chime rounds at round N")
    p.set_defaults(run=cmd_session3)

    p = sub.add_parser("chime-hunt", help="change chimes in the app, see what moves (reads only)")
    p.add_argument("address")
    p.set_defaults(run=cmd_chime_hunt)

    p = sub.add_parser("settings-hunt", help="change settings in the app, see what moves (reads only)")
    p.add_argument("address")
    p.set_defaults(run=cmd_settings_hunt)

    p = sub.add_parser("history", help="read the activity history (REMOVES it from the watch)")
    p.add_argument("address")
    p.add_argument("--limit", type=int, default=60)
    p.add_argument("--verbose", action="store_true")
    p.add_argument("--yes", action="store_true", help="skip the warning")
    p.set_defaults(run=cmd_history)

    p = sub.add_parser("activity-test", help="steps goal +1, check, put it back (writes)")
    p.add_argument("address")
    p.set_defaults(run=cmd_activity_test)

    p = sub.add_parser("databank", help="read the ten databank entries (read-only)")
    p.add_argument("address")
    p.set_defaults(run=cmd_databank)

    p = sub.add_parser("databank-clear", help="return one entry to blank")
    p.add_argument("address")
    p.add_argument("--entry", type=int, required=True, choices=range(1, 11), metavar="1-10")
    p.add_argument("--expect", default=None,
                   help="only clear if it holds exactly this text")
    p.set_defaults(run=cmd_databank_clear)

    p = sub.add_parser("databank-set", help="write or overwrite one entry")
    p.add_argument("address")
    p.add_argument("--entry", type=int, required=True, choices=range(1, 11), metavar="1-10")
    p.add_argument("--text", required=True, help="up to 20 characters")
    p.add_argument("--type", type=int, default=0, help="entry type byte (0 = note)")
    p.set_defaults(run=cmd_databank_set)

    p = sub.add_parser("databank-test", help="write, overwrite, entry types, clear (no restore)")
    p.add_argument("address")
    p.add_argument("--entry", type=int, choices=range(1, 11), metavar="1-10",
                   help="entry to test with (default: the last empty one)")
    p.set_defaults(run=cmd_databank_test)

    p = sub.add_parser("adinterval", help="how often the watch advertises (read-only)")
    p.add_argument("address")
    p.add_argument("--seconds", type=float, default=60.0)
    p.set_defaults(run=cmd_adinterval)

    p = sub.add_parser("keepalive", aliases=["heartbeat"],
                       help="Bluetooth keep-alive: does watch-sent data beat the watchdog")
    p.add_argument("address")
    p.add_argument("--minutes", type=float, default=8.0)
    p.set_defaults(run=cmd_heartbeat)

    p = sub.add_parser("session", help="everything, guided, into one report file")
    p.add_argument("address")
    p.set_defaults(run=cmd_session)

    p = sub.add_parser("survey", help="ask unknown targets with no payload (read-ish)")
    p.add_argument("address")
    p.add_argument("--start", default="22", help="first target in hex")
    p.add_argument("--end", default="4f", help="last target in hex")
    p.add_argument("--timeout", type=float, default=2.5)
    p.add_argument("--gap", type=float, default=0.4, help="pause between targets")
    p.add_argument("--include-known", action="store_true",
                   help="also re-ask the targets we already understand")
    p.add_argument("--yes", action="store_true")
    p.set_defaults(run=cmd_survey)

    p = sub.add_parser("raw", help="send an arbitrary target and payload (writes)")
    p.add_argument("address")
    p.add_argument("target", help="one byte in hex, e.g. 3d")
    p.add_argument("payload", nargs="?", default="", help="hex bytes, e.g. '00 01'")
    p.add_argument("--timeout", type=float, default=4.0)
    p.add_argument("--yes", action="store_true", help="skip the confirmation")
    p.add_argument("--force", action="store_true", help="allow a target on the do-not-send list")
    p.set_defaults(run=cmd_raw)

    p = sub.add_parser("selftest", help="check the framing; needs no watch and no bleak")
    p.set_defaults(run=cmd_selftest)

    p = sub.add_parser("scan", help="list nearby BLE devices (read-only)")
    p.add_argument("--seconds", type=float, default=12.0)
    p.add_argument("--detail", action="store_true",
                   help="also show advertised services and manufacturer data")
    p.add_argument("--compare", action="store_true",
                   help="scan, wait while you switch the watch on, scan again, "
                        "and show what appeared")
    p.set_defaults(run=cmd_scan)

    p = sub.add_parser("gatt", help="dump services and characteristics (read-only)")
    p.add_argument("address")
    p.set_defaults(run=cmd_gatt)

    p = sub.add_parser("slots", help="probe, then read every slot's name and version (read-only)")
    p.add_argument("address")
    p.set_defaults(run=cmd_slots)

    p = sub.add_parser("install", help="install a face into a slot (writes)")
    p.add_argument("address")
    p.add_argument("file")
    p.add_argument("--slot", default="B", choices=["A", "B", "C", "D", "a", "b", "c", "d"])
    p.add_argument("--name", default=None, help="up to 20 ASCII characters")
    p.add_argument("--strip", action="store_true", help="drop comments to fit the limit")
    p.add_argument("--force", action="store_true", help="allow slots beyond A and B")
    p.set_defaults(run=cmd_install)

    p = sub.add_parser("notify", help="write to a running face's Forge channel (writes)")
    p.add_argument("address")
    p.add_argument("message")
    p.add_argument("--tone", type=int, default=0)
    p.add_argument("--urgent", action="store_true")
    p.add_argument("--raw", action="store_true", help="send the text with no CN header")
    p.add_argument("--wait", type=float, default=6.0, help="seconds to watch for a reply")
    p.set_defaults(run=cmd_notify)

    args = parser.parse_args()
    check_address(args)
    try:
        if getattr(args, "sync", False):
            args.run(args)
            return
        asyncio.run(args.run(args))
    except KeyboardInterrupt:
        print("\nInterrupted.")
    except Exception as exc:
        print(f"\nFailed: {type(exc).__name__}: {exc}")
        print("\nIf this was a connection error, something else holds the link: "
              "quit the Ollee app and turn Bluetooth off on your phone.")
        sys.exit(1)


if __name__ == "__main__":
    main()
