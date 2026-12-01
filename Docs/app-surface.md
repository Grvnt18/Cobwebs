# What the official app controls

Beyond Device Settings, from the app's own screens. None of these commands are
mapped yet — this is the inventory of what an all-in-one has to cover.

## Alarms

Two kinds, on separate tabs.

**Alarm** — one alarm with a time, weekday repeat (Mon–Fri and so on), snooze
on/off and a snooze period. Chime selected by name, with a **Try chime**
button that previews it on the watch without saving. That preview is almost
certainly the research's note that setting byte 8 of the 33-byte `0x25`
payload to `01` plays the sound rather than storing it.

**Daily Alarm** — five slots, each a time, a name and an enable toggle. The
slots were named Blocks, Indy, Dinosaur, Galactic, Plumber, which read as
chime names rather than labels.

**Hourly chime** has an **active window**, not just on/off: a dial with two
handles, showing "Active from 9 AM to 8 AM, 24 chimes per day". Worth knowing
for `Sonnerie.js`, which overlaps the stock chime — though the stock one
strikes once an hour and cannot do quarters or a repeater.

## Custom alarm chime — the watch has a melody engine

**This corrects something stated earlier.** The watch plays **RTTTL
ringtones**, up to 1527 characters, through a selectable **instrument**
("Pluck" is the default), and the app says changing the instrument updates the
watch immediately.

So the hardware does pitched melodies. What it does not do is expose them to
Forge: a face still has only `Ollee.beep()` and `Ollee.beepShort()`. The
earlier claim that "the watch has two beep lengths and no pitch control" is
true of the **Forge API** and false of the **hardware**.

That makes a second worthwhile request to Ollee, alongside exposing the
accelerometer's movement events: **let a Forge face play a melody**. A real
sonnerie needs two gongs, and the watch evidently has them.

## Timers

A timer in hours, minutes and seconds, a "start timer from app" toggle, an
interval timer mode, and **ten presets** with names and durations — Interval
1–4, Interval Stop, Quick reset, Brush teeth, Boil eggs, Break, Focus time.
Another structure to read and write.

## Time settings

- Clock auto sync, and a manual "Sync clock now" — `0x23`
- **Location & Tide**: a place name plus **LTI**, the lunitidal interval. The
  research found `lunitidalIntervalMinutes` in the app, so the tide feature is
  real and location feeds it
- **Time format** — 12 hour, 24 hour, or **Toggle**, where pressing **ALARM**
  on the Clock face switches it
- **Weekday display** — what the Clock face shows in place of the weekday,
  also switchable with **ALARM** when set to Toggle, and only when Time format
  is not already using it
- **Weekday format** — the weekday names themselves, editable for other
  languages. User text that has to reach the watch
- **World time** — an offset for the World Time face, so that face exists

So the **ALARM button on the Clock face** does three things depending on
settings: shows the name tag when held, and toggles either time format or
weekday display when one of them is set to Toggle.

## Activity and health

- **Health Connect / Apple Health: enabled.** The official app already writes
  to Apple Health on iOS, so steps and heart rate reach Health today
- **Pulsometer target beats** — how many beats a measurement counts, 20 here.
  So heart rate is measured in bursts rather than continuously
- **Steps goal** — 5,000
- Temperature units, app-side only

## Forge Apps

The app's own screen confirms **three slots**: Forge A, B and C, each showing
its face name and version. That matches the watch answering error 5 for slot 3
and settles it from both ends.

Faces arrive either from My Apps, which needs an Ollee account, or as a `.js`
chosen from the phone. Name is capped at 20 characters and the version is
major and minor, exactly as the install path expects.
