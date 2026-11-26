// Cobwebs Metronome
//
// Tempo, bar accent and subdivision, driven entirely by the two buttons.
//
//   A            start / stop
//   A hold       next field: tempo -> beats per bar -> subdivision
//   L            step the selected field up by one, wrapping at the top
//   L hold       keep stepping, accelerating after a moment
//   Tilt         tap tempo: tilt in time three or more times (optional,
//                everything here is reachable with the buttons)
//
// Display:
//   Main digits  tempo, then the beat within the bar: "120  3"
//   Day digits   which field is selected: 1 tempo, 2 beats, 3 subdivision
//   LAP          lit while running
//   Colon        on for the first subdivision of each beat
//
// The watch has two beep lengths and no pitch control, so the accent on the
// first beat of a bar is the longer beep() and the rest are beepShort().
//
// Unlike a face that redraws on a clock event, a metronome has to run a fast
// timer while it ticks — that is the feature. It stops the moment you stop it,
// on exit(), and never runs in the background.

var MIN_BPM = 20;
var MAX_BPM = 300;
var MAX_BEATS = 16;
var MAX_SUB = 4;
var REPEAT_MS = 140;
var REPEAT_FAST_MS = 60;
var REPEAT_ACCEL_AFTER = 6;
var TAP_RESET_MS = 3000;
var TAP_MIN = 3;

var bpm = 120;
var beats = 4;
var sub = 1;

var field = 1;
var running = false;
var count = 0;

var tickId = -1;
var repeatId = -1;
var repeatCount = 0;
var taps = [];

var subscribe =
  E_BUTTONS + E_A_SHORT + E_A_LONG + E_L_SHORT + E_L_LONG + E_TILT;

function pad3(n) {
  var s = "   " + n;
  return s.substring(s.length - 3);
}

function draw() {
  if (!Ollee.active()) return;
  var beat = beats > 0 ? (Math.floor(count / sub) % beats) + 1 : 1;
  Ollee.drawMain(pad3(bpm) + "  " + beat);
  Ollee.drawDay(String(field));
  Ollee.drawLap(running);
}

function stopTick() {
  if (tickId !== -1) Ollee.clearInterval(tickId);
  tickId = -1;
}

function stopRepeat() {
  if (repeatId !== -1) Ollee.clearInterval(repeatId);
  repeatId = -1;
  repeatCount = 0;
}

function intervalMs() {
  var ms = Math.round(60000 / (bpm * sub));
  return ms < 20 ? 20 : ms;
}

function tick() {
  var perBar = beats * sub;
  var atBarStart = perBar > 0 && count % perBar === 0;
  var atBeat = count % sub === 0;

  if (atBarStart && beats > 1) Ollee.beep();
  else Ollee.beepShort();

  Ollee.drawColon(atBeat);
  count = perBar > 0 ? (count + 1) % perBar : count + 1;
  draw();
}

function startTick() {
  stopTick();
  count = 0;
  running = true;
  tickId = Ollee.setInterval(tick, intervalMs());
  draw();
}

function retime() {
  // Keep the beat position but pick up a new tempo or subdivision.
  if (!running) return;
  stopTick();
  tickId = Ollee.setInterval(tick, intervalMs());
}

function stop() {
  stopTick();
  running = false;
  count = 0;
  Ollee.drawColon(0);
  draw();
}

function step() {
  if (field === 1) {
    bpm = bpm >= MAX_BPM ? MIN_BPM : bpm + 1;
  } else if (field === 2) {
    beats = beats >= MAX_BEATS ? 1 : beats + 1;
    count = 0;
  } else {
    sub = sub >= MAX_SUB ? 1 : sub + 1;
    count = 0;
  }
  retime();
  draw();
}

function repeatTick() {
  repeatCount++;
  // Accelerate so the whole tempo range is reachable without a long wait.
  if (field === 1 && repeatCount > REPEAT_ACCEL_AFTER) {
    bpm = bpm + 4 > MAX_BPM ? MIN_BPM : bpm + 4;
    retime();
    draw();
  } else {
    step();
  }
  if (repeatCount === REPEAT_ACCEL_AFTER) {
    if (repeatId !== -1) Ollee.clearInterval(repeatId);
    repeatId = Ollee.setInterval(repeatTick, REPEAT_FAST_MS);
  }
}

// ---- input ------------------------------------------------------------

function a_short() {
  if (running) stop();
  else startTick();
}

function a_long() {
  field = field >= 3 ? 1 : field + 1;
  draw();
}

function l_short() {
  step();
}

function l_long() {
  stopRepeat();
  step();
  repeatId = Ollee.setInterval(repeatTick, REPEAT_MS);
}

function button(btn, event, millis) {
  // Releasing L ends its auto-repeat. Nothing else needs the raw edges.
  if (btn === B_L && event === E_UP) stopRepeat();
}

function tilt() {
  // Tap tempo. Timed from the clock, not button millis, which stops while
  // the watch sleeps.
  var now = new Date().getTime();
  if (taps.length && now - taps[taps.length - 1] > TAP_RESET_MS) taps = [];
  taps.push(now);
  if (taps.length > 5) taps.shift();

  if (taps.length >= TAP_MIN) {
    var span = taps[taps.length - 1] - taps[0];
    var average = span / (taps.length - 1);
    if (average > 0) {
      var tapped = Math.round(60000 / average);
      if (tapped < MIN_BPM) tapped = MIN_BPM;
      if (tapped > MAX_BPM) tapped = MAX_BPM;
      bpm = tapped;
      field = 1;
      retime();
      draw();
    }
  }
}

// ---- lifecycle --------------------------------------------------------

function enter() {
  Ollee.clear();
  // Deliberately silent on open: a metronome that starts beeping the moment
  // you reach it is startling, and it costs battery.
  running = false;
  count = 0;
  taps = [];
  draw();
}

function exit() {
  stopTick();
  stopRepeat();
  running = false;
}
