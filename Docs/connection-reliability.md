# Keeping notifications alive across a dropped link

The watch's Bluetooth link is not durable, by design.

## The rule, from the vendor

Three facts, stated by Gregor Ollee in the Forge Discord on 27 Nov 2026:

1. **The watch disconnects from any host after 3 minutes without a data
   exchange over BLE.** This watchdog runs *regardless of the settings*.
2. **Any one message in that window resets the timer** — a keep-alive counts.
3. **"Bluetooth always on" is about BLE advertising only.** It does not change
   behaviour while connected, so it does not disable the watchdog.

A fourth, from the same channel: the watch **talks to one app at a time**. Both
apps can be installed; only one can be connected.

So there are two separate problems, and point 3 means one setting does not
solve both: staying connected (the watchdog) and being able to reconnect
(advertising).

The link also drops when the watch sleeps, when the Ollee app takes it, when
the EL backlight fires while Bluetooth is active, and whenever the radio is
off.

Anything that treats a notification as "write it and hope" loses alerts. So
Cobwebs does not.

## The prerequisite no code can replace

**"Bluetooth always on" must be enabled on the watch.** With it off, the radio
is not advertising at all and nothing can reach it until someone turns it on
by hand. That is the "Timed out. Check if Bluetooth is active on watch!"
message in the stock app, and it is why that setting is first on the capture
list in `device-settings.md`.

**Bluetooth triple tap** is a useful companion: it lets you bring the radio up
from the Clock face without going through menus.

Both cost battery. That is the trade, and the UI should say so rather than
quietly turning them on.

## Keeping the link up: `KeepAlive`

Sends a probe when the link has been silent too long. Default interval is
**120 s** — the 180 s watchdog less a 60 s margin, so a late tick still beats
it. Any ordinary read or write counts as activity and defers the next one, so
an app that is already talking to the watch sends none at all. A failed
keep-alive does not reset the clock, so the next tick retries rather than
assuming the link is healthy.

The reference Android companion sends one every 20–40 s. That is far tighter
than necessary, and it is worth knowing why they went there: Android pauses
their timer while the phone sleeps, so they over-send to compensate and are
moving it to a system alarm.

### iOS cannot do what Android does here

That matters, because the Android fix does not transfer. iOS gives a
backgrounded app no reliable periodic wake-up — `BGTaskScheduler` is measured
in tens of minutes, and a `Timer` does not fire while suspended. There is no
iOS equivalent of a system alarm firing every two minutes.

So Cobwebs does not try to hold the link open in the background. The strategy
is the opposite:

- **Foreground:** run the keep-alive, so the link stays up while someone is
  using the app and everything feels immediate.
- **Background:** let the watchdog drop it. Rely on CoreBluetooth's pending
  reconnect, which wakes the app when the watch reappears, and on the queue to
  hold anything that arrives meanwhile.

This is why **"Bluetooth always on" genuinely is the critical setting**, and
now for a precise reason rather than a vague one: it governs advertising, and
advertising is what lets the pending reconnect find the watch at all. Without
it, after the first background drop, nothing reconnects until someone turns the
radio on by hand.

## What the code does

**`OlleeLink`** handles the link itself:

- A pending reconnect is registered the moment the link drops, so CoreBluetooth
  brings it back as soon as the watch reappears, without polling.
- State preservation and restoration, so iOS can hand the connection back after
  terminating the app.
- Filtered scanning by service UUID, which is also what makes background
  scanning permissible.
- Existing system connections are reused before scanning.
- Every in-flight write fails fast on disconnect rather than hanging.

**`DeliveryQueue`** keeps what could not be sent:

- Persisted, so a notification survives iOS killing the app.
- Bounded (20 by default), dropping the oldest first.
- Expiring (5 minutes by default) — a two-minute-old "message from Dani" is
  noise, not news.
- Capped per flush (3 by default), keeping the newest. Twenty buzzes after a
  long disconnection is worse than missing eighteen of them.
- Gives up on a message after a set number of failed attempts.

**`ResilientForgeChannel`** ties them together:

- `send` **never throws**. It delivers if it can and queues if it cannot.
- `flush` sends what is waiting, oldest first, so the newest ends up on screen.
- It stops flushing the moment a write fails, rather than burning every
  message's attempts against a link that has already gone.
- Face settings are re-applied **before** queued notifications, because the
  watch keeps them in RAM only. A face that came back with default settings
  would otherwise alert wrongly for everything that followed.

## Wiring it up in the app

- Call `flush()` on connect, and when the app comes to the foreground.
- Point `settingsOnReconnect` at the user's current `AlertSettings`.
- Pass `isReady` from `OlleeLink.state == .ready`.
- Persist with a file in Application Support.

## What is still not solved

- **The watch takes one link.** Cobwebs and the Ollee app cannot both be
  connected, and you will still want the stock app for firmware updates. A
  deliberate hand-off is needed: disconnect, leave the link free for a while,
  reconnect. The reference Android companion has exactly this as a user-facing
  action, which suggests there is no cleverer answer.
- **iOS background execution is not guaranteed.** Expect occasional misses.
  The queue turns most of them into late delivery instead of loss, but not all.
- **Nothing here has run against hardware.** The timings worth measuring are
  how long a reconnect actually takes after the watch sleeps, and how much
  battery "Bluetooth always on" really costs.
