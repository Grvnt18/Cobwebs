# Keeping notifications alive across a dropped link

The watch's Bluetooth link is not durable, by design. It drops when the watch
sleeps, when the Ollee app takes the link, when the EL backlight fires while
Bluetooth is active, and whenever the radio is simply off — which, unless
**Bluetooth always on** is enabled, is most of the time.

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
