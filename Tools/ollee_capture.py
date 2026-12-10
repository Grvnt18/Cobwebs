#!/usr/bin/env python3
"""Record and decode what the official Ollee app says to the watch.

    Tools/capture                      guided live capture from an iPhone over USB
    Tools/capture decode FILE          decode a saved capture

FILE can be:
  * a .pklg PacketLogger file (from this tool, or from inside a sysdiagnose)
  * a whole sysdiagnose .tar.gz (the .pklg files inside are found for you)
  * an Android btsnoop_hci.log
  * a .pcapng with Bluetooth HCI frames (Wireshark)

Only connections that carry Ollee frames, or that go to an STMicro
(00:80:E1) address, are reported; everything else in the log (headphones,
other devices) is dropped.

The live capture uses pymobiledevice3's `btlogger`, which needs Apple's
Bluetooth logging profile on the iPhone and usbmuxd on this computer.
Nothing here talks to the watch.
"""

import argparse
import datetime
import gzip
import io
import json
import os
import shutil
import signal
import struct
import subprocess
import sys
import tarfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import ollee_probe as P  # noqa: E402  (framing, names and decoders)

STM_OUI = "00:80:E1"

# ------------------------------------------------------------------ readers
# Every reader yields (offset, seconds, kind, sent, payload):
#   offset  where the record starts in its file (used for step marks)
#   kind    "cmd", "evt" or "acl"; anything else is skipped
#   sent    True host -> controller (the phone sending), False receiving,
#           None unknown


def _pklg_endian(data):
    if len(data) < 4:
        return ">"
    big = struct.unpack_from(">I", data)[0]
    return ">" if 9 <= big <= 0x10000 else "<"


PKLG_KINDS = {0x00: ("cmd", True), 0x01: ("evt", False),
              0x02: ("acl", True), 0x03: ("acl", False)}


def read_pklg(data):
    endian = _pklg_endian(data)
    pos = 0
    while pos + 13 <= len(data):
        length = struct.unpack_from(endian + "I", data, pos)[0]
        if length < 9 or pos + 4 + length > len(data):
            break
        secs, usecs = struct.unpack_from(endian + "II", data, pos + 4)
        kind = data[pos + 12]
        payload = data[pos + 13:pos + 4 + length]
        if kind in PKLG_KINDS:
            name, sent = PKLG_KINDS[kind]
            yield pos, secs + usecs / 1e6, name, sent, payload
        pos += 4 + length


H4 = {1: "cmd", 2: "acl", 4: "evt"}
BTSNOOP_EPOCH = 0x00dcddb30f2f8000   # microseconds from year 0 to 1970


def read_btsnoop(data):
    datalink = struct.unpack_from(">I", data, 12)[0]
    pos = 16
    while pos + 24 <= len(data):
        orig, incl, flags, _drops, ts = struct.unpack_from(">IIIIq", data, pos)
        body = data[pos + 24:pos + 24 + incl]
        start = pos
        pos += 24 + incl
        sent = not (flags & 1)
        if datalink == 1002:          # H4: first byte is the packet type
            if not body or body[0] not in H4:
                continue
            kind, body = H4[body[0]], body[1:]
        else:                         # 1001: no type byte, flags say cmd/evt
            kind = ("cmd" if sent else "evt") if flags & 2 else "acl"
        yield start, (ts - BTSNOOP_EPOCH) / 1e6, kind, sent, body


def read_pcapng(data):
    pos = 0
    endian = "<"
    links = []
    while pos + 12 <= len(data):
        if data[pos:pos + 4] == b"\x0a\x0d\x0d\x0a":
            endian = "<" if data[pos + 8:pos + 12] == b"\x4d\x3c\x2b\x1a" else ">"
            links = []
        btype, blen = struct.unpack_from(endian + "II", data, pos)
        if blen < 12 or pos + blen > len(data):
            break
        body = data[pos + 8:pos + blen - 4]
        if btype == 1:
            links.append(struct.unpack_from(endian + "H", body)[0])
        elif btype == 6 and len(body) >= 20:
            iface, hi, lo, cap = struct.unpack_from(endian + "IIII", body)
            frame = body[20:20 + cap]
            link = links[iface] if iface < len(links) else None
            sent = None
            if link == 201 and len(frame) >= 5:      # 4-byte direction header
                sent = struct.unpack_from(">I", frame)[0] == 0
                frame = frame[4:]
            if link in (187, 201) and frame and frame[0] in H4:
                yield pos, ((hi << 32) | lo) / 1e6, H4[frame[0]], sent, frame[1:]
        pos += blen


def open_capture(path):
    """Return a list of (label, records) for each log in the file."""
    with open(path, "rb") as f:
        data = f.read()
    if data[:2] == b"\x1f\x8b" or path.endswith((".tar", ".tgz", ".tar.gz")):
        out = []
        with tarfile.open(fileobj=io.BytesIO(data), mode="r:*") as tar:
            members = sorted((m for m in tar.getmembers()
                              if m.isfile() and m.name.lower().endswith(".pklg")),
                             key=lambda m: m.name)
            for m in members:
                blob = tar.extractfile(m).read()
                out.append((m.name, list(read_pklg(blob))))
        if not out:
            sys.exit("No .pklg file inside that archive. Was Apple's Bluetooth "
                     "logging profile installed (and the phone restarted) before "
                     "the sysdiagnose?")
        return out
    if data[:8] == b"btsnoop\x00":
        return [(os.path.basename(path), list(read_btsnoop(data)))]
    if data[:4] == b"\x0a\x0d\x0d\x0a":
        return [(os.path.basename(path), list(read_pcapng(data)))]
    if data[:2] == b"\x1f\x8b":
        data = gzip.decompress(data)
    return [(os.path.basename(path), list(read_pklg(data)))]

# ------------------------------------------------------------------ HCI -> ATT


def _addr(raw):
    return ":".join(f"{b:02X}" for b in reversed(raw))


ATT_NAMES = {0x12: "write request", 0x52: "write command", 0x1B: "notification",
             0x1D: "indication", 0x16: "prepare write", 0x0A: "read request",
             0x0B: "read response"}


class Decoder:
    """Turn HCI records into ATT values and Ollee frames, per connection."""

    def __init__(self):
        self.peers = {}        # connection handle -> (peer address, connected at)
        self.events = []       # (seconds, offset, text) connects / disconnects
        self.acl = {}          # (handle, sent) -> [expected length, bytes]
        self.streams = {}      # (handle, att handle, to_watch) -> pending bytes
        self.ollee = set()     # (handle, att handle, to_watch) with frames
        self.frames = []       # dicts, in order
        self.raw = {}          # (handle, att handle, to_watch) -> [(secs, off, value)]
        self.prepared = {}     # handle -> [att handle, bytes]

    # -- records
    def feed(self, offset, secs, kind, sent, payload):
        if kind == "evt":
            self._event(offset, secs, payload)
        elif kind == "acl":
            self._acl(offset, secs, sent, payload)

    def _event(self, offset, secs, p):
        if len(p) < 2:
            return
        code = p[0]
        if code == 0x3E and len(p) >= 13 and p[2] in (0x01, 0x0A):
            status, handle = p[3], struct.unpack_from("<H", p, 4)[0] & 0x0FFF
            if status == 0:
                addr = _addr(p[8:14])
                self.peers[handle] = (addr, secs)
                self.events.append((secs, offset, handle,
                                    f"connected to {addr} (handle 0x{handle:03x})"))
        elif code == 0x05 and len(p) >= 6:
            handle, reason = struct.unpack_from("<H", p, 3)[0] & 0x0FFF, p[5]
            addr = self.peers.get(handle, ("?", 0))[0]
            self.events.append((secs, offset, handle,
                                f"disconnected from {addr} (reason 0x{reason:02x})"))

    def _acl(self, offset, secs, sent, p):
        if len(p) < 4:
            return
        head, length = struct.unpack_from("<HH", p)
        handle, boundary = head & 0x0FFF, head >> 12 & 3
        body = p[4:4 + length]
        key = (handle, sent)
        if boundary in (0, 2):                     # first fragment
            if len(body) < 4:
                return
            need = struct.unpack_from("<H", body)[0] + 4
            self.acl[key] = [need, bytearray(body)]
        elif key in self.acl:
            self.acl[key][1] += body
        else:
            return
        need, buf = self.acl[key]
        if len(buf) >= need:
            del self.acl[key]
            cid = struct.unpack_from("<H", buf, 2)[0]
            if cid == 0x0004:
                self._att(offset, secs, handle, sent, bytes(buf[4:need]))

    def _att(self, offset, secs, handle, sent, pdu):
        if not pdu:
            return
        op = pdu[0]
        if op in (0x12, 0x52) and len(pdu) >= 3:
            self._value(offset, secs, handle, struct.unpack_from("<H", pdu, 1)[0], True, pdu[3:])
        elif op in (0x1B, 0x1D) and len(pdu) >= 3:
            self._value(offset, secs, handle, struct.unpack_from("<H", pdu, 1)[0], False, pdu[3:])
        elif op == 0x16 and len(pdu) >= 5:
            att = struct.unpack_from("<H", pdu, 1)[0]
            entry = self.prepared.setdefault(handle, [att, bytearray()])
            entry[1] += pdu[5:]
        elif op == 0x18 and len(pdu) >= 2 and handle in self.prepared:
            att, value = self.prepared.pop(handle)
            if pdu[1] == 1:
                self._value(offset, secs, handle, att, True, bytes(value))

    def _value(self, offset, secs, handle, att, to_watch, value):
        key = (handle, att, to_watch)
        self.raw.setdefault(key, []).append((secs, offset, value))
        buf = self.streams.setdefault(key, bytearray())
        buf += value
        while True:
            if len(buf) >= 4 and buf[2:4] != b"\xaa\x55":
                used = -1          # not a frame start; don't wait for a bogus length
            else:
                target, payload, used = P.parse(bytes(buf))
            if used == 0:
                break
            if used < 0:
                # Not a frame start: drop to the next plausible one.
                nxt = buf.find(b"\xaa\x55", 3)
                del buf[:max(1, nxt - 2) if nxt > 0 else len(buf)]
                continue
            self.ollee.add(key)
            self.frames.append({"secs": secs, "offset": offset, "handle": handle,
                                "att": att, "to_watch": to_watch,
                                "target": target, "payload": payload})
            del buf[:used]
        if len(buf) > 4096:
            del buf[:-1024]

    # -- which connections matter
    def watch_handles(self):
        handles = {h for h, _a, _d in self.ollee}
        handles |= {h for h, (addr, _t) in self.peers.items() if addr.startswith(STM_OUI)}
        return handles

# ------------------------------------------------------------------ meaning


def target_name(target, to_watch):
    if target == P.T_ERROR:
        return "error reply"
    if not to_watch and target >= 0x40 and target - 0x20 in P.KNOWN_TARGETS:
        return f"reply to 0x{target - 0x20:02X} ({P.KNOWN_TARGETS[target - 0x20]})"
    return P.KNOWN_TARGETS.get(target, "UNKNOWN")


def explain(target, payload, to_watch):
    """Extra lines for the payloads we already understand."""
    try:
        if target == P.T_ERROR and len(payload) >= 5:
            code = payload[4]
            return [f"error for 0x{payload[0]:02X}: code {code} "
                    f"({P.ERROR_CODES.get(code, 'unknown')})"]
        if to_watch and target == 0x25 and len(payload) == 33:
            lines = P.decode_alarms(payload[:8] + payload[9:33] + b"\x00")
            return ([f"preview flag {payload[8]}"] +
                    [l for l in lines if not l.startswith("custom chime")])
        if not to_watch and target == 0x4B:
            return P.decode_alarms(payload)
        if (to_watch and target == 0x33) or (not to_watch and target == 0x52):
            out = P.decode_config(payload)
            if len(payload) > 15:
                out.append("volumes: " + P.decode_volumes(payload[15]))
            return out
        if not to_watch and target == 0x44:
            return P.decode_time(payload)
        if to_watch and target == 0x23 and len(payload) >= 8:
            epoch = int.from_bytes(payload[0:4], "little")
            offset = int.from_bytes(payload[4:8], "little", signed=True)
            when = datetime.datetime.fromtimestamp(epoch, datetime.timezone.utc)
            return [f"{len(payload)} bytes; if bytes 0-7 are epoch + offset: "
                    f"{when:%Y-%m-%d %H:%M:%S} UTC-epoch, offset {offset} s "
                    f"({offset / 3600:+.2f} h)",
                    f"rest: {P.hx(payload[8:])}"]
        if (to_watch and target == 0x36) or (not to_watch and target == 0x57):
            return P.decode_faces(payload)
        if not to_watch and target == 0x4A:
            return P.decode_version(payload)
        if (to_watch and target == 0x3B) or (not to_watch and target == 0x5C):
            return [f"entry type {k} ({P.DATABANK_TYPES[k] if k < len(P.DATABANK_TYPES) else '?'})"
                    f" {t!r}" for k, t in P.databank_entries(payload)]
    except Exception as exc:     # a decoder tripping must not lose the capture
        return [f"(decoder failed: {exc})"]
    return []


def wrap_hex(payload, width=32):
    return [P.hx(payload[i:i + width]) + "   " + P.printable(payload[i:i + width])
            for i in range(0, len(payload), width)] or ["(no payload)"]

# ------------------------------------------------------------------ report


def label_for(offset, marks, log_index):
    """The step a record belongs to: the last mark at or before it."""
    name = "before step 1"
    for mark in marks:
        if mark.get("log", 0) == log_index and mark["offset"] <= offset:
            name = mark["title"]
    return name


def decode(path, marks_path=None, out_prefix=None, quiet=False):
    marks = []
    if marks_path and os.path.exists(marks_path):
        with open(marks_path) as f:
            saved = json.load(f)
        made_for = os.path.basename(saved.get("capture", path))
        if made_for == os.path.basename(path):
            marks = saved.get("steps", [])
        elif not quiet:
            print(f"(marks were made for {made_for}, not this file; ignoring them)")
    logs = open_capture(path)
    report, data = [], []
    say = report.append
    say(f"OLLEE CAPTURE REPORT   {os.path.basename(path)}")
    say(f"made {datetime.datetime.now():%Y-%m-%d %H:%M}")
    summary = {}
    total = 0
    for log_index, (label, records) in enumerate(logs):
        dec = Decoder()
        for rec in records:
            dec.feed(*rec)
        handles = dec.watch_handles()
        frames = [f for f in dec.frames if f["handle"] in handles]
        total += len(frames)
        say("")
        say(f"== log {label}: {len(records)} records, {len(frames)} Ollee frames")
        if not records:
            continue
        start = records[0][1]
        for secs, _off, handle, text in dec.events:
            if handle in handles or STM_OUI in text:
                say(f"  +{secs - start:8.2f}s  {text}")
        if not frames:
            say("  No Ollee frames. Check that the app connected during the capture.")
            continue
        step = None
        last = None
        for f in frames:
            name = label_for(f["offset"], marks, log_index) if marks else None
            if not marks and (last is None or f["secs"] - last > 8):
                name = f"burst starting +{f['secs'] - start:.1f}s"
            if name != step and name is not None:
                say("")
                say(f"---- {name}")
                step = name
            last = f["secs"]
            arrow = "app -> watch" if f["to_watch"] else "watch -> app"
            t, p = f["target"], f["payload"]
            say(f"  +{f['secs'] - start:8.2f}s  {arrow}  0x{t:02X} {target_name(t, f['to_watch'])}"
                f"  [{len(p)} bytes]")
            for line in wrap_hex(p):
                say("        " + line)
            for line in explain(t, p, f["to_watch"]):
                say("        = " + line)
            if f["to_watch"]:
                entry = summary.setdefault(t, {"lengths": set(), "steps": []})
                entry["lengths"].add(len(p))
                if step not in entry["steps"]:
                    entry["steps"].append(step)
            data.append({"log": log_index, "t": round(f["secs"] - start, 3), "step": step,
                         "dir": "to_watch" if f["to_watch"] else "to_app",
                         "target": f"0x{t:02X}", "payload": p.hex()})
        # Anything else written on the watch link: OTA, Forge, CCCD etc.
        for (handle, att, to_watch), values in sorted(dec.raw.items()):
            if handle not in handles or (handle, att, to_watch) in dec.ollee:
                continue
            size = sum(len(v) for _s, _o, v in values)
            direction = "app -> watch" if to_watch else "watch -> app"
            say("")
            say(f"  other values on the watch link: ATT handle 0x{att:04x}, {direction}, "
                f"{len(values)} values, {size} bytes")
            for secs, _o, v in values[:6]:
                say(f"    +{secs - start:8.2f}s  {P.hx(v[:40])}{' ...' if len(v) > 40 else ''}")
            if to_watch and size > 50_000 and out_prefix:
                blob = out_prefix + f"-handle{att:04x}.bin"
                with open(blob, "wb") as b:
                    b.write(b"".join(v for _s, _o, v in values))
                say(f"    looks like a firmware upload; saved to {blob}")
    say("")
    say("== Every command the app sent")
    say(f"  {'target':<7} {'name':<34} {'lengths':<14} steps")
    for t in sorted(summary):
        name = P.KNOWN_TARGETS.get(t, "")
        if not name or name.startswith("needs payload"):
            name = (name + " ** NEW **").strip()
        lengths = ",".join(str(n) for n in sorted(summary[t]["lengths"]))
        steps = "; ".join(s or "" for s in summary[t]["steps"])
        say(f"  0x{t:02X}    {name:<34} {lengths:<14} {steps}")
    text = "\n".join(report) + "\n"
    if out_prefix:
        with open(out_prefix + ".txt", "w") as f:
            f.write(text)
        with open(out_prefix + ".json", "w") as f:
            json.dump({"marks": marks, "frames": data}, f, indent=1)
    if not quiet:
        print(text)
    return total


def count_frames(path):
    """Quick check during a live capture: how many Ollee frames so far."""
    try:
        with open(path, "rb") as f:
            data = f.read()
        dec = Decoder()
        for rec in read_pklg(data):
            dec.feed(*rec)
        return len(dec.frames)
    except OSError:
        return 0

# ------------------------------------------------------------------ live capture

# (title, what to do in the app). Each step is everything between two Enters.
STEPS = [
    ("1 Connect", "Open the Ollee app and wait until it has connected and synced "
     "(pull down to refresh if the screen allows it). Wait 10 seconds."),
    ("2 Time", "Time settings: tap Sync clock now. Then set Time format to 24H, "
     "wait 3 s, AM/PM, wait 3 s, back to Toggle."),
    ("3 Buttons and units", "LIGHT button: 1 second, then 10 seconds, then back to "
     "your usual value. Favorite shortcut: switch it, then switch it back. "
     "Temperature units: switch, then switch back."),
    ("4 Timer", "Timer tab: set 01 h 02 min 03 sec. Interval timer mode on, then "
     "off. Change preset 1 to 2 minutes, then back to 1. Tap Start timer from app, "
     "then stop it."),
    ("5 Custom chime", "Alarm chime: open Custom and make or pick a melody, then "
     "save / send it to the watch. Then preview any one ring."),
    ("6 Weather", "Weather: make the app send the forecast (refresh, or turn the "
     "weather setting off and on). Take the WEATHER screenshot now."),
    ("7 Location and tide", "Location & Tide: raise the lunitidal interval by one "
     "step and send it, then put it back. (Your location stays on the Deck and "
     "in the report you send me; it never goes in the repo.)"),
    ("8 Faces", "Faces: take the FACES screenshot (whole list). Hide one face and "
     "show it again; move one face and move it back; favourite a face and "
     "un-favourite it."),
    ("9 Databank", "Databank: add a Reminder entry R4 and a Password entry P5, "
     "then delete both."),
    ("10 Activity", "Activity & Health: open it and let it sync (pull to refresh)."),
    ("11 Anything else", "Tap anything else that talks to the watch that we have "
     "not covered (find watch, test sounds...). NOT a firmware update."),
]

MEDIA = [
    "WEATHER screenshot: the app's weather screen right after it sent (step 6)",
    "FACES screenshot(s): the app's whole face list, in order (step 8)",
]


def _ask(prompt):
    try:
        return input(prompt).strip().lower()
    except EOFError:
        return "q"


def live(args):
    stamp = datetime.datetime.now().strftime("%Y%m%d-%H%M")
    home = os.path.expanduser("~")
    capture = args.out or os.path.join(home, f"ollee-capture-{stamp}.pklg")
    marks_path = capture.rsplit(".", 1)[0] + "-marks.json"
    pmd = args.pmd

    print("OLLEE APP CAPTURE — the iPhone records its Bluetooth, the Deck labels the steps")
    print()
    print("Get these ready before starting (Enter after each step, as in session 6):")
    for item in MEDIA:
        print("  [SCREENSHOT] " + item)
    print()
    print("Before Enter:")
    print("  * Apple's Bluetooth logging profile installed on the iPhone, phone restarted")
    print("  * iPhone plugged into the Deck by USB, unlocked; tap Trust if asked")
    print("  * The Deck NOT connected to the watch (no probe running); phone Bluetooth on")
    if _ask("Ready? Enter (q to quit) ") == "q":
        return

    with open(capture + ".log", "w") as errlog:
        proc = subprocess.Popen([pmd, "btlogger", "capture", capture],
                                stdout=errlog, stderr=subprocess.STDOUT)
    started = time.time()
    while time.time() - started < 20 and proc.poll() is None:
        if os.path.exists(capture) and os.path.getsize(capture) > 0:
            break
        time.sleep(0.5)
    if proc.poll() is not None:
        with open(capture + ".log") as f:
            tail = f.read()[-1500:]
        print(tail)
        print("The capture stopped straight away. Usual causes: the phone is locked "
              "or not trusted, the logging profile isn't installed (or the phone "
              "wasn't restarted after installing it), or usbmuxd isn't running.")
        return
    print(f"Recording to {capture}")

    marks = []

    def save_marks():
        with open(marks_path, "w") as f:
            json.dump({"capture": capture, "steps": marks}, f, indent=1)

    i = 0
    try:
        while i < len(STEPS):
            title, todo = STEPS[i]
            marks.append({"title": title, "offset": os.path.getsize(capture), "log": 0})
            save_marks()
            print()
            print(f"STEP {title}")
            print("  " + todo)
            answer = _ask("  Done? Enter = next, r = redo this step, q = finish now ")
            if i == 0 and answer != "r":
                n = count_frames(capture)
                if n:
                    print(f"  OK: {n} Ollee frames captured so far.")
                else:
                    print("  !! No Ollee frames yet. Is the app connected? Is the logging "
                          "profile installed and the phone restarted? Type r to retry "
                          "after fixing, or Enter to carry on anyway.")
                    answer = _ask("  ")
            if answer == "r":
                marks[-1]["title"] = title + " (abandoned try)"
                continue
            if answer == "q":
                break
            i += 1
    finally:
        marks.append({"title": "after the last step", "offset": os.path.getsize(capture), "log": 0})
        save_marks()
        proc.send_signal(signal.SIGINT)
        try:
            proc.wait(timeout=10)
        except subprocess.TimeoutExpired:
            proc.kill()

    prefix = capture.rsplit(".", 1)[0]
    n = decode(capture, marks_path, prefix, quiet=True)
    print()
    print(f"Decoded {n} Ollee frames.")
    print("Send me these files:")
    print(f"  {prefix}.txt")
    print(f"  {prefix}.json")
    print("  plus the screenshots listed at the start.")
    print(f"(The raw capture {capture} also has your other Bluetooth traffic; keep it, "
          "don't send it.)")


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("live", help="guided capture from an iPhone over USB")
    p.add_argument("--pmd", default=shutil.which("pymobiledevice3") or
                   os.path.expanduser("~/pmd3/bin/pymobiledevice3"))
    p.add_argument("--out", help="where to write the .pklg")
    p = sub.add_parser("decode", help="decode a capture or sysdiagnose")
    p.add_argument("file")
    p.add_argument("--marks", help="the -marks.json a live capture wrote")
    args = ap.parse_args()
    if args.cmd == "live":
        live(args)
    else:
        marks = args.marks
        guess = args.file.rsplit(".", 1)[0] + "-marks.json"
        if not marks and args.file.endswith(".pklg") and os.path.exists(guess):
            marks = guess
        stem = os.path.basename(args.file).replace(".", "-")
        prefix = os.path.join(os.path.expanduser("~"), stem + "-decoded")
        n = decode(args.file, marks, prefix, quiet=True)
        print(f"Decoded {n} Ollee frames.")
        print(f"Send me {prefix}.txt and {prefix}.json")


if __name__ == "__main__":
    main()
