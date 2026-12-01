// Cobwebs Sonnerie
//
// An hour chime and minute repeater in the striking-clock tradition, for a
// watch with two beep lengths and no pitch control.
//
// A real repeater uses two gongs: a low tone for hours, a high tone for
// minutes, and a high-low pair for each quarter. The watch's alarm engine does
// play pitched melodies, but a Forge face gets only Ollee.beep() (longer) and
// Ollee.beepShort() (very short), so:
//
//   hour     beep()                 the "low" gong
//   quarter  beep() + beepShort()   the ding-dong pair
//   minute   beepShort()            the "high" gong
//
// Modes:
//   0  off
//   1  single      one strike on the hour
//   2  hourly      the hour count on the hour
//   3  quarters    the quarter count at each quarter, no hours
//   4  petite      hours on the hour, quarters at each quarter
//   5  grande      hours and quarters at every quarter
//
// Buttons:
//   A         strike the time now (the repeater push: hours, quarters, minutes)
//   A hold    next mode
//   L         silence what is striking
//   L hold    quiet hours on or off
//
// Settings arrive over the Forge BLE service (write to C6FB0002, max 20 bytes
// per write, ASCII):
//   CHm<n>           mode, '0'-'5'
//   CHh<n>           '1' counts 1-12, '0' counts 0-23
//   CHn<hhhh>        quiet hours, e.g. "CHn2208" for 22:00 to 08:00
//   CHq<0|1>         quiet hours on or off
//   CHg<s><g>        gap between strikes, gap between groups, '1'-'9' x50 ms
//   CHl<0|1>         flash the LED with each strike
//   CHt              strike now
//   CHx              silence
//
// Background striking needs Ollee.subscribe, which init() sets up: the
// subscription follows the mode, so an hourly chime wakes the script once an
// hour rather than once a minute.
//
// The watch has its own hourly chime in Device Settings. Turn that off, or
// they both sound.

var MODE_OFF = 0, MODE_SINGLE = 1, MODE_HOURLY = 2;
var MODE_QUARTERS = 3, MODE_PETITE = 4, MODE_GRANDE = 5;
var MODE_MAX = 5;

var mode = 4;            // MODE_PETITE
var twelveHour = true;
var quietFrom = 22;
var quietTo = 8;
var quietOn = true;
var strikeGap = 7;
var groupGap = 14;
var pairGap = 4;
var useLed = false;

var queue = [];
var at = 0;
var timerId = -1;
var ledOn = false;
var showing = "";

var subscribe = E_A_SHORT + E_A_LONG + E_L_SHORT + E_L_LONG;

function clamp(n, lo, hi) {
  if (isNaN(n) || n < lo) return lo;
  if (n > hi) return hi;
  return n;
}

function digit(ch, lo, hi) {
  return clamp(ch.charCodeAt(0) - 48, lo, hi);
}

function pad2(n) {
  return (n < 10 ? "0" : "") + n;
}

// ---- when to strike ---------------------------------------------------

function wantsMinutes() {
  return mode === MODE_QUARTERS || mode === MODE_PETITE || mode === MODE_GRANDE;
}

function applySubscription() {
  // Only ask for what this mode needs. A minute subscription wakes the script
  // all day on every face; an hour one wakes it twelve times less often.
  Ollee.unsubscribe(E_CLOCK_MINUTE + E_CLOCK_HOUR);
  if (mode === MODE_OFF) return;
  if (wantsMinutes()) Ollee.subscribe(E_CLOCK_MINUTE);
  else Ollee.subscribe(E_CLOCK_HOUR);
}

function isQuiet(hour) {
  if (!quietOn) return false;
  if (quietFrom === quietTo) return false;
  if (quietFrom < quietTo) return hour >= quietFrom && hour < quietTo;
  return hour >= quietFrom || hour < quietTo;   // wraps past midnight
}

function hourCount(hour) {
  if (!twelveHour) return hour;
  var h = hour % 12;
  return h === 0 ? 12 : h;
}

// ---- building a strike ------------------------------------------------

// 'h' hour gong, 'q' quarter pair, 'm' minute gong, '-' a group's silence.
function build(hours, quarters, minutes) {
  var out = [];
  var i;
  for (i = 0; i < hours; i++) out.push("h");
  if (hours > 0 && quarters > 0) out.push("-");
  for (i = 0; i < quarters; i++) out.push("q");
  if (quarters > 0 && minutes > 0) out.push("-");
  else if (hours > 0 && quarters === 0 && minutes > 0) out.push("-");
  for (i = 0; i < minutes; i++) out.push("m");
  return out;
}

function strikeFor(hour, minute, withMinutes) {
  var quarters = Math.floor(minute / 15);
  var minutes = withMinutes ? minute % 15 : 0;

  if (mode === MODE_SINGLE && minute === 0) return build(1, 0, 0);
  if (mode === MODE_HOURLY && minute === 0) return build(hourCount(hour), 0, 0);
  if (mode === MODE_QUARTERS) {
    return quarters > 0 ? build(0, quarters, 0) : [];
  }
  if (mode === MODE_PETITE) {
    if (minute === 0) return build(hourCount(hour), 0, 0);
    return quarters > 0 ? build(0, quarters, 0) : [];
  }
  if (mode === MODE_GRANDE) {
    return build(hourCount(hour), quarters, minutes);
  }
  return [];
}

// ---- sounding it ------------------------------------------------------

function stopStrike() {
  if (timerId !== -1) Ollee.clearTimeout(timerId);
  timerId = -1;
  queue = [];
  at = 0;
  if (ledOn) { Ollee.led_off(); ledOn = false; }
}

function draw() {
  if (!Ollee.active()) return;
  Ollee.drawMain(showing);
  Ollee.drawDay(String(mode));
  Ollee.drawColon(timerId !== -1);
  Ollee.drawPM(quietOn ? 1 : 0);
}

function step() {
  timerId = -1;
  if (ledOn) { Ollee.led_off(); ledOn = false; }

  if (at >= queue.length) {
    showClock();
    draw();
    return;
  }

  var token = queue[at];
  at++;
  var wait = strikeGap * 50;

  if (token === "-") {
    wait = groupGap * 50;
  } else if (token === "h") {
    Ollee.beep();
    if (useLed) { Ollee.led_on(); ledOn = true; }
  } else if (token === "m") {
    Ollee.beepShort();
    if (useLed) { Ollee.led_on(); ledOn = true; }
  } else if (token === "q") {
    // The ding-dong of a quarter: the two gongs in quick succession.
    Ollee.beep();
    if (useLed) { Ollee.led_on(); ledOn = true; }
    queue.splice(at, 0, "Q");
    wait = pairGap * 50;
  } else if (token === "Q") {
    Ollee.beepShort();
  }

  timerId = Ollee.setTimeout(step, wait);
}

function play(tokens) {
  stopStrike();
  if (!tokens.length) return;
  queue = tokens;
  at = 0;
  step();
}

function showClock() {
  var now = new Date();
  showing = pad2(now.getHours()) + pad2(now.getMinutes()) + "  ";
}

// ---- events -----------------------------------------------------------

function chimeNow(withMinutes) {
  var now = new Date();
  var hour = now.getHours();
  if (isQuiet(hour)) return;
  showing = pad2(hour) + pad2(now.getMinutes()) + "  ";
  draw();
  play(strikeFor(hour, now.getMinutes(), withMinutes));
}

function clock_minute() {
  if (mode === MODE_OFF) return;
  var now = new Date();
  if (now.getMinutes() % 15 !== 0) return;
  chimeNow(mode === MODE_GRANDE);
}

function clock_hour() {
  if (mode === MODE_OFF || wantsMinutes()) return;
  chimeNow(false);
}

// The repeater push: the full time on demand, quiet hours or not.
function a_short() {
  var now = new Date();
  var hour = now.getHours();
  var minute = now.getMinutes();
  showing = pad2(hour) + pad2(minute) + "  ";
  draw();
  play(build(hourCount(hour), Math.floor(minute / 15), minute % 15));
}

function a_long() {
  mode = mode >= MODE_MAX ? MODE_OFF : mode + 1;
  applySubscription();
  stopStrike();
  showClock();
  draw();
}

function l_short() {
  stopStrike();
  showClock();
  draw();
}

function l_long() {
  quietOn = !quietOn;
  draw();
}

function ble_rx(data) {
  if (!data || data.length < 3 || data.charAt(0) !== "C" || data.charAt(1) !== "H") return;
  var key = data.charAt(2);
  var rest = data.substring(3);

  if (key === "m") {
    mode = digit(rest.charAt(0), 0, MODE_MAX);
    applySubscription();
  } else if (key === "h") {
    twelveHour = rest.charAt(0) === "1";
  } else if (key === "n" && rest.length >= 4) {
    quietFrom = clamp(parseInt(rest.substring(0, 2), 10), 0, 23);
    quietTo = clamp(parseInt(rest.substring(2, 4), 10), 0, 23);
  } else if (key === "q") {
    quietOn = rest.charAt(0) === "1";
  } else if (key === "g" && rest.length >= 2) {
    strikeGap = digit(rest.charAt(0), 1, 9);
    groupGap = digit(rest.charAt(1), 1, 9) * 2;
  } else if (key === "l") {
    useLed = rest.charAt(0) === "1";
  } else if (key === "t") {
    a_short();
  } else if (key === "x") {
    stopStrike();
  }
  draw();
}

// ---- lifecycle --------------------------------------------------------

function init() {
  applySubscription();
}

function enter() {
  Ollee.clear();
  showClock();
  draw();
}

function exit() {
  stopStrike();
  Ollee.led_off();
}
