#!/usr/bin/env python3
"""Find the watch firmware inside a copy of the official Ollee app.

    Tools/capture firmware FILE

FILE: an Android .apk / .xapk / .apkm, an iPhone .ipa, a .zip, a folder, or a
firmware .bin itself. Nothing is installed or run; the file is only read.

The app ships the watch's application firmware among its Flutter assets
(the third-party research found HW 01.04.00 and 01.05.00 images there).
Every candidate is copied to ~/ollee-firmware/ with a short inventory, plus a
list of protocol-looking strings from the app's compiled Dart code.

Vendor firmware never goes in the repo; keep it on the Deck and send it to
Claude directly.
"""

import argparse
import hashlib
import io
import os
import re
import struct
import sys
import zipfile

MAX_MEMBER = 400 * 1024 * 1024
NAME_HINT = re.compile(r"(^|[/_.-])(fw|firmware|ota|ow-fw)([/_.-]|$)|\.(bin|hex|sfb)$", re.I)
VERSION = re.compile(rb"(?:HW|FW|V)?[ _]?\d{1,2}\.\d{2}\.\d{2,4}(?:\.\d{2}){0,2}")
KEYWORDS = re.compile(
    r"ollee|watch|face|tide|lunitid|weather|forecast|melod|chime|ring|alarm|timer|"
    r"interval|preset|databank|name ?tag|pulsomet|steps|history|sync|clock|ota|"
    r"firmware|stm32|command|opcode|packet|frame|uuid|6e4000|fe2[0-4]|c6fb|forge|"
    r"temperature|celsius|fahrenheit|light|backlight|volume|snooze|deep sleep",
    re.I)


def vector_table(data):
    """(initial SP, reset vector, likely load address) if this looks like Cortex-M."""
    if len(data) < 0x200:
        return None
    sp, reset = struct.unpack_from("<II", data)
    if not (0x20000000 <= sp <= 0x20040000 and reset & 1 and 0x08000000 <= reset < 0x08100000):
        return None
    best = None
    for base in range(0x08000000, 0x08100000, 0x1000):
        if not base <= (reset & ~1) < base + len(data):
            continue
        handlers = struct.unpack_from("<64I", data)[1:]
        inside = sum(1 for v in handlers if v & 1 and base <= (v & ~1) < base + len(data))
        if best is None or inside >= best[1]:   # ties: the highest base wins
            best = (base, inside)
    return sp, reset, best[0] if best else None


def intel_hex(text):
    out, upper = {}, 0
    for line in text.splitlines():
        line = line.strip()
        if not line.startswith(":"):
            continue
        raw = bytes.fromhex(line[1:])
        n, addr, kind = raw[0], raw[1] << 8 | raw[2], raw[3]
        if kind == 0:
            for i, b in enumerate(raw[4:4 + n]):
                out[upper + addr + i] = b
        elif kind == 4:
            upper = (raw[4] << 8 | raw[5]) << 16
    if not out:
        return None, None
    lo, hi = min(out), max(out)
    blob = bytearray(b"\xff" * (hi - lo + 1))
    for a, b in out.items():
        blob[a - lo] = b
    return bytes(blob), lo


def walk(name, data, depth=0):
    """Yield (path, bytes) for every file, opening zips inside zips."""
    if depth < 3 and data[:4] == b"PK\x03\x04":
        try:
            z = zipfile.ZipFile(io.BytesIO(data))
        except zipfile.BadZipFile:
            yield name, data
            return
        for info in z.infolist():
            if info.is_dir() or info.file_size > MAX_MEMBER:
                continue
            inner = z.read(info)
            path = f"{name}!/{info.filename}"
            if info.filename.lower().endswith((".apk", ".zip", ".xapk", ".apkm", ".ipa")):
                yield from walk(path, inner, depth + 1)
            else:
                yield path, inner
    else:
        yield name, data


def sources(path):
    if os.path.isdir(path):
        for root, _dirs, files in os.walk(path):
            for f in files:
                full = os.path.join(root, f)
                if os.path.getsize(full) <= MAX_MEMBER:
                    with open(full, "rb") as fh:
                        yield from walk(full, fh.read())
    else:
        with open(path, "rb") as fh:
            yield from walk(os.path.basename(path), fh.read())


def dart_strings(data, limit=4000):
    found = []
    seen = set()
    for m in re.finditer(rb"[\x20-\x7e]{5,120}", data):
        s = m.group().decode("ascii")
        if s not in seen and KEYWORDS.search(s):
            seen.add(s)
            found.append(s)
            if len(found) >= limit:
                break
    return found


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("file")
    ap.add_argument("--out", default=os.path.expanduser("~/ollee-firmware"))
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)

    report = []
    say = report.append
    candidates, app_code, assets = [], [], []
    for path, data in sources(args.file):
        low = path.lower()
        if "flutter_assets" in low:
            assets.append((path, len(data)))
        if low.endswith(("/libapp.so", "app.framework/app")):
            app_code.append((path, data))
        hinted = bool(NAME_HINT.search(low.rsplit("/", 1)[-1])) or "flutter_assets" in low
        if not hinted or len(data) > 4 * 1024 * 1024:
            continue
        blob, base = data, None
        if low.endswith(".hex"):
            blob, base = intel_hex(data.decode("ascii", "replace"))
            if blob is None:
                continue
        vt = vector_table(blob)
        if vt or NAME_HINT.search(low.rsplit("/", 1)[-1]) and len(blob) > 50_000:
            candidates.append((path, blob, vt, base))

    say(f"OLLEE FIRMWARE SEARCH   {os.path.basename(args.file)}")
    say("")
    if not candidates:
        say("No firmware image found.")
        say("The app may download firmware only when an update is offered; tell "
            "Claude, and send the asset list below.")
    for path, blob, vt, base in candidates:
        digest = hashlib.sha256(blob).hexdigest()
        name = re.sub(r"[^A-Za-z0-9._-]", "_", path.rsplit("/", 1)[-1])
        if not name.lower().endswith(".bin"):
            name += ".bin"
        dest = os.path.join(args.out, f"{digest[:12]}-{name}")
        with open(dest, "wb") as f:
            f.write(blob)
        say(f"FIRMWARE CANDIDATE  {path}")
        say(f"  saved to  {dest}")
        say(f"  size      {len(blob):,} bytes")
        say(f"  sha256    {digest}")
        if vt:
            sp, reset, load = vt
            say(f"  vectors   initial SP 0x{sp:08x}, reset 0x{reset:08x}, "
                f"load address {('0x%08x' % load) if load else '?'}"
                f"{'' if base is None else f' (hex file starts 0x{base:08x})'}")
        else:
            say("  vectors   no Cortex-M vector table at the start (may be packed or "
                "encrypted)")
        versions = sorted({v.decode() for v in VERSION.findall(blob)})[:12]
        if versions:
            say("  versions  " + ", ".join(versions))
        say("")

    for path, data in app_code:
        strings = dart_strings(data)
        dest = os.path.join(args.out, "app-strings.txt")
        with open(dest, "w") as f:
            f.write(f"# protocol-looking strings from {path}\n")
            f.write("\n".join(strings) + "\n")
        say(f"APP CODE  {path}  ({len(data):,} bytes)")
        if data[:4] == b"\xcf\xfa\xed\xfe":
            enc = re.search(rb"\x2c\x00\x00\x00\x18\x00\x00\x00.{8}(.)\x00\x00\x00", data[:65536],
                            re.S)
            if enc:
                say(f"  encryption flag (cryptid) {enc.group(1)[0]}  (0 = readable)")
        say(f"  {len(strings)} protocol-looking strings saved to {dest}")
        say("")

    if assets:
        say("FLUTTER ASSETS (largest 40)")
        for path, size in sorted(assets, key=lambda a: -a[1])[:40]:
            say(f"  {size:>12,}  {path.split('flutter_assets/', 1)[-1]}")

    text = "\n".join(report) + "\n"
    dest = os.path.join(args.out, "firmware-report.txt")
    with open(dest, "w") as f:
        f.write(text)
    print(text)
    print(f"Report saved to {dest}")
    print("Send Claude: the report, every .bin listed above, and app-strings.txt.")
    print("Don't add any of them to the Cobwebs repo.")


if __name__ == "__main__":
    sys.exit(main())
