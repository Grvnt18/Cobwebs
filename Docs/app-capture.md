# Learning from the official app

Probing the watch only shows what it answers. Melody upload, weather,
Location & Tide, setting the clock and the timer presets are things the
official app *sends*, so the quickest way to learn them is to record the app,
or to read the firmware the app carries.

Nothing here talks to the watch.

## 1. Record the app (`Tools/capture`)

Apple's **Bluetooth logging profile** makes an iPhone log every Bluetooth
packet. Get it from Apple's developer "Profiles and Logs" page (a free Apple ID
is enough), install it, then restart the phone. The profile expires after a
few days.

| Route | Needs | Steps are labelled by |
| --- | --- | --- |
| Live, iPhone on USB to the Deck | `usbmuxd` on the Deck; `pymobiledevice3` (installed into `~/pmd3` on first run) | Enter between steps |
| sysdiagnose | nothing on the Deck | ten-second pauses between steps (the decoder splits on gaps) |
| Android phone | Bluetooth HCI snoop log in developer options | ten-second pauses |

```bash
Tools/capture                       # live: checklist, then the report
Tools/capture decode FILE           # .pklg, sysdiagnose .tar.gz, btsnoop_hci.log, .pcapng
```

What the decoder does:

- Rebuilds the Ollee frames from the HCI log and labels each one with its
  checklist step.
- Decodes the payloads we already understand.
- Lists every command the app sent, flagging the new ones.
- Keeps only connections that carry Ollee frames or go to an STMicro
  (`00:80:E1`) address.
- Saves a large write to another characteristic as a `.bin`, in case the app
  ran a firmware update during the capture.

The report goes to `~/…-decoded.txt` and `.json` and can be sent as is. The raw
`.pklg` holds all the phone's Bluetooth traffic, so it stays on the Deck.

## 2. Read the firmware (`Tools/capture firmware FILE`)

The third-party research found the vendor application image in the app's
Flutter assets: `OW-FW-APP_HW_01.05.00_FW_00.01.10.bin`, 221,128 bytes, loaded
at `0x08007000`. The iOS app's Flutter code (`App.framework/App`) is not
encrypted; only the Runner executable is.

`FILE` can be an Android `.apk`, `.xapk` or `.apkm`, an `.ipa` (for example
from `ipatool`), a folder, or the `.bin` itself. The tool:

- copies every firmware candidate to `~/ollee-firmware/`, with its size,
  SHA-256, vector table and version strings;
- saves the protocol-looking strings from the app's compiled Dart code to
  `app-strings.txt`.

With the firmware, the dispatcher and each handler's payload checks give the
full command list and layouts, including commands the app never uses.

**Vendor firmware and app files never go in this repo.** The same goes for
capture reports, which contain the name tag, databank and location.
