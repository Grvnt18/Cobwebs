// Cobwebs Notifications
//
// Shows short "<App> <Who>" labels pushed from the phone, keeps the 3 most
// recent, and lets you scroll back through them with the buttons.
//
// Wire protocol, over the Forge BLE service (write to C6FB0002, 20 bytes max
// per write, one write per message). All ASCII.
//
//   CN<tone><urgent><label>  New notification. tone '0'-'4', urgent '0'/'1',
//                            label up to 16 chars, e.g. "CN00X Joe Rogan"
//   CSt<slot><pattern>       Define tone slot '0'-'4' (see Patterns below)
//   CSr<n>                   Alert cycles per notification, '0'-'9'
//   CSl<n><len>              LED flashes per cycle '0'-'9', flash length
//                            '0'-'9' in 50 ms units
//   CSa<n>                   Cycles before the display returns to the idle
//                            view, '0'-'9'. '0' keeps the label up
//   CSs<n>                   Scroll step, '1'-'9' in 50 ms units
//   CSo<n>                   Playback order. '0' sounds the beeps, flashes the
//                            LED and shows the label together. '1' plays the
//                            beeps through first, then flashes and reveals it
//   CT<slot>                 Play a tone slot now, store nothing
//   CX                       Clear the list
//
// Patterns: one character per beep. Lowercase = Ollee.beep(), uppercase =
// Ollee.beepShort(). The letter's position in the alphabet is the gap after
// that beep, in 50 ms steps, so 'a' = 0 ms and 'z' = 1250 ms. "ggA" is two
// long beeps 300 ms apart then a short one.
//
// Buttons (every feature is reachable without gestures):
//   A        next (older) notification
//   A hold   replay the alert and scroll for the one on screen
//   L        previous (newer) notification
//   L hold   clear the list
//
// Background delivery needs the watch's Bluetooth kept on: init() calls
// Ollee.subscribe(E_BLE_RX) so alerts arrive while another face is showing.

var MAX = 3;
var list = [];
var view = 0;

var tones = ["gA", "ggA", "GGGG", "gcgcA", "g"];
var cycles = 2;
var ledCount = 2;
var ledLen = 2;
var autoReturn = 0;
var scrollStep = 7;
var soundFirst = false;

var alertId = -1;
var ledId = -1;
var scrollId = -1;
var pattern = "";
var patIndex = 0;
var cycleLeft = 0;
var ledLeft = 0;
var ledOn = false;
var scrollOff = 0;
var scrollSeen = 0;
var idle = false;
var pending = false;

var subscribe = E_BLE_RX + E_A_SHORT + E_A_LONG + E_L_SHORT + E_L_LONG;

function clampDigit(ch, lo, hi) {
  var n = ch.charCodeAt(0) - 48;
  if (isNaN(n) || n < lo) return lo;
  if (n > hi) return hi;
  return n;
}

function stopAlert() {
  if (alertId !== -1) Ollee.clearTimeout(alertId);
  alertId = -1;
  if (ledId !== -1) Ollee.clearTimeout(ledId);
  ledId = -1;
  ledOn = false;
  Ollee.led_off();
}

function stopScroll() {
  if (scrollId !== -1) Ollee.clearInterval(scrollId);
  scrollId = -1;
}

// ---- display ----------------------------------------------------------

function windowAt(text, off) {
  var loop = text + "  ";
  var out = "";
  var k;
  for (k = 0; k < 6; k++) out += loop.charAt((off + k) % loop.length);
  return out;
}

function label() {
  if (!list.length) return "";
  return list[view].text;
}

function draw() {
  if (!Ollee.active()) return;
  if (!list.length) {
    Ollee.drawMain("  none");
    Ollee.drawDay(" 0");
    return;
  }
  if (idle || pending) {
    Ollee.drawMain("  ----");
    Ollee.drawDay(String(view + 1));
    return;
  }
  Ollee.drawMain(windowAt(label(), scrollOff));
  // Position 2 of the day digits lacks segments, so the index sits in
  // position 3: 1 is the newest held notification, 3 the oldest.
  Ollee.drawDay(String(view + 1));
}

function scrollTick() {
  var text = label();
  if (!text.length) { stopScroll(); return; }
  var span = text.length + 2;
  scrollOff = (scrollOff + 1) % span;
  if (scrollOff === 0) {
    scrollSeen++;
    // One pass per alert cycle, then stop: a running timer costs power.
    if (scrollSeen >= 1 && cycleLeft <= 0) {
      stopScroll();
      if (autoReturn > 0) idle = true;
    }
  }
  draw();
}

function startScroll() {
  stopScroll();
  scrollOff = 0;
  scrollSeen = 0;
  idle = false;
  pending = false;
  draw();
  if (label().length > 6) {
    scrollId = Ollee.setInterval(scrollTick, scrollStep * 50);
  }
}

// ---- alert ------------------------------------------------------------

// The LED runs on its own chain so a flash lands with its beep instead of
// queueing up behind the whole pattern.
function ledTick() {
  ledId = -1;
  if (ledOn) {
    Ollee.led_off();
    ledOn = false;
    if (ledLeft > 0) ledId = Ollee.setTimeout(ledTick, ledLen * 50);
    return;
  }
  if (ledLeft > 0) {
    ledLeft--;
    Ollee.led_on();
    ledOn = true;
    ledId = Ollee.setTimeout(ledTick, ledLen * 50);
  }
}

function startLed() {
  if (ledId !== -1) Ollee.clearTimeout(ledId);
  ledId = -1;
  ledLeft = ledCount;
  if (ledOn) { Ollee.led_off(); ledOn = false; }
  if (ledLeft > 0) ledTick();
}

function alertTick() {
  alertId = -1;

  if (patIndex >= pattern.length) {
    cycleLeft--;
    if (cycleLeft <= 0) {
      if (pending) {
        // Sound-first: the beeps are done, so flash and reveal the label now.
        pending = false;
        startLed();
        if (Ollee.active()) startScroll(); else draw();
      } else if (autoReturn > 0) {
        idle = true;
        draw();
      }
      return;
    }
    patIndex = 0;
    if (!pending) startLed();
    alertId = Ollee.setTimeout(alertTick, 400);
    return;
  }

  var ch = pattern.charAt(patIndex);
  patIndex++;
  var lower = ch.toLowerCase();
  if (ch === lower) Ollee.beep(); else Ollee.beepShort();

  var gap = lower.charCodeAt(0) - 97;
  if (gap < 0 || gap > 25) gap = 0;
  alertId = Ollee.setTimeout(alertTick, gap * 50);
}

function playTone(slot, extraCycles, holdDisplay) {
  stopAlert();
  pattern = tones[slot] || tones[0];
  patIndex = 0;
  cycleLeft = cycles + extraCycles;
  if (cycleLeft < 1) cycleLeft = 1;
  pending = holdDisplay ? true : false;
  if (!pending) startLed();
  alertTick();
}

// ---- incoming ---------------------------------------------------------

function addNotification(text, tone, urgent) {
  list.unshift({ text: text, tone: tone });
  while (list.length > MAX) list.pop();
  view = 0;
  stopScroll();
  playTone(tone, urgent ? 2 : 0, soundFirst);
  if (pending) draw();
  else if (Ollee.active()) startScroll();
}

function applySetting(data) {
  var key = data.charAt(2);
  var rest = data.substring(3);
  if (key === "t") {
    tones[clampDigit(rest.charAt(0), 0, 4)] = rest.substring(1);
  } else if (key === "r") {
    cycles = clampDigit(rest.charAt(0), 0, 9);
  } else if (key === "l") {
    ledCount = clampDigit(rest.charAt(0), 0, 9);
    ledLen = clampDigit(rest.charAt(1), 1, 9);
  } else if (key === "a") {
    autoReturn = clampDigit(rest.charAt(0), 0, 9);
  } else if (key === "s") {
    scrollStep = clampDigit(rest.charAt(0), 1, 9);
  } else if (key === "o") {
    soundFirst = rest.charAt(0) === "1";
  }
}

function ble_rx(data) {
  if (!data || data.length < 2 || data.charAt(0) !== "C") return;
  var type = data.charAt(1);

  if (type === "N" && data.length > 4) {
    addNotification(
      data.substring(4),
      clampDigit(data.charAt(2), 0, 4),
      data.charAt(3) === "1"
    );
  } else if (type === "S" && data.length > 3) {
    applySetting(data);
  } else if (type === "T") {
    playTone(clampDigit(data.charAt(2), 0, 4), 0, false);
  } else if (type === "X") {
    list = [];
    view = 0;
    stopAlert();
    stopScroll();
    idle = false;
    pending = false;
    draw();
  }
}

// ---- buttons ----------------------------------------------------------

function a_short() {
  if (!list.length) return;
  view = (view + 1) % list.length;
  startScroll();
}

function l_short() {
  if (!list.length) return;
  view = (view + list.length - 1) % list.length;
  startScroll();
}

function a_long() {
  if (!list.length) return;
  playTone(list[view].tone, 0, false);
  startScroll();
}

function l_long() {
  list = [];
  view = 0;
  stopAlert();
  stopScroll();
  idle = false;
  pending = false;
  draw();
}

// ---- lifecycle --------------------------------------------------------

function init() {
  // Alerts while another face is showing. Needs Bluetooth left on.
  Ollee.subscribe(E_BLE_RX);
}

function enter() {
  Ollee.clear();
  idle = false;
  if (pending) draw();
  else if (list.length) startScroll();
  else draw();
}

function exit() {
  stopAlert();
  stopScroll();
  Ollee.led_off();
}
