# Finding the rest of the commands ourselves

Two things we want that nobody has to give us: **custom chimes** and
**accelerometer data**. Both already exist in the watch. Neither needs a new
API from Ollee — they need the existing commands found.

## Why this is now reasonable

The watch turned out to be well behaved about requests it does not support. It
answers on target `0x01` with the offending target and a code, rather than
doing something unexpected or going quiet. So asking an unknown target with an
empty payload is usually inert.

Usually, not always. `0x20` resets and contains a branch that loops forever;
`0x21` puts the watch in the firmware updater. Those two are never sent, by
anything in this repo.

## Custom chimes

The app's **Custom Alarm Chime** screen takes an RTTTL string of up to 1527
characters, a choice of instrument, and sends both to the watch — the
instrument "updates the watch right away". So there are at least two commands:
one that uploads the melody, one that sets the instrument. Probably a third
that previews it, since the Alarm screen has a **Try chime** button.

1527 characters is far more than one 20-byte write, so the upload is chunked,
much as a Forge script is.

Finding them:

- **`survey`** will show which unknown targets answer an empty request. The
  melody upload will not — it expects data — but the instrument getter might,
  and so might a "what chime is loaded" read. Those point at the neighbourhood.
- The **settings diff method does not apply**: the melody is not in the
  17-byte block.
- If the survey is inconclusive, a **PacketLogger capture** of pasting a
  ringtone and pressing Send is decisive and takes one session.
- **`chime-hunt`** (also stage 10 of `session2`) takes every safe read,
  waits while one chime setting is changed in the app, reads again and prints
  the bytes that moved. It flags the custom melody if its text shows up in any
  read. Preset rings are already visible: the daily alarm chimes are the last
  byte of each 4-byte slot in `0x2B`.
- The survey's 220-byte `0x3C` read looked like a chime ("KICK ASS") but is
  the **Databank** note list. The chime is not among the empty-payload reads;
  `0x22`, `0x42` and `0x43` (code 11, need a payload) remain the candidates.

## Accelerometer data

The sensor is an ST LIS2DUX12 family part. The firmware already computes
movement and inactivity events; what the September research could not find was
a BLE route out — on **firmware 00.01.10**.

This watch runs **02.02.0000.01.13**, and in the meantime the app has grown an
**Activity and Health** screen that syncs to Apple Health and Health Connect.
Syncing step and activity history means **a read-history command now exists**
that did not when that research was written.

That is the thing to hunt. Its payload may carry more than daily totals — if
it holds per-interval counts, that is actigraphy, and the sleep tracker gets
the signal it wants without any new API.

Finding it:

- **`survey`** first. A history read may well answer an empty request with its
  most recent record, or with a count.
- Then **open the steps screen in the app and let it sync**, with PacketLogger
  running if the survey comes up short.

## Running a survey

```
ollee_probe.py survey <ADDRESS>
```

Defaults to `0x22`–`0x4F`, skipping the two dangerous targets and the eighteen
already understood. It pauses between each and prints what answered.

**Watch the watch while it runs.** If its screen changes, or it disconnects,
stop and note the last target tried. That is data too.

Narrow it if you would rather go carefully:

```
ollee_probe.py survey <ADDRESS> --start 42 --end 4f
```

Everything from `0x42` up is past the range the old research mapped, so it is
the most likely home for commands added since — which is exactly where
activity history and custom chimes would have landed.

## What a survey cannot do

It only sends empty payloads, so it finds **reads**, not writes. A command
expecting a 33-byte alarm or a melody chunk will simply refuse. That is the
point: it maps the surface without writing anything.

Turning a discovered read into a working write still needs either the app's
traffic or careful inference from the reply format.
