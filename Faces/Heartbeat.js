// Cobwebs Heartbeat — a test face, not one to keep.
//
// Question it answers: does data sent FROM the watch reset its 3-minute
// Bluetooth watchdog?
//
// If it does, a face can keep the link to the phone alive on its own, and
// the phone never has to reconnect in the background — which on iOS is the
// difference between notifications arriving at once and arriving late.
//
// Every two minutes, while a phone is connected, it sends "hb<n>" on the
// Forge channel. It runs in the background on every face.
//
//   A        send one now
//   Display  "hb" and how many it has sent

var EVERY = 2;      // minutes
var minutes = 0;
var sent = 0;

var subscribe = E_A_SHORT;

function draw() {
  if (!Ollee.active()) return;
  Ollee.drawMain("hb " + (sent % 1000));
  Ollee.drawDay(Ollee.connected() ? "1" : "0");
}

function beat() {
  if (Ollee.connected() && Ollee.send("hb" + sent)) sent++;
  draw();
}

function init() {
  Ollee.subscribe(E_CLOCK_MINUTE);
}

function clock_minute() {
  minutes++;
  if (minutes % EVERY === 0) beat();
}

function a_short() {
  beat();
}

function enter() {
  Ollee.clear();
  draw();
}

function exit() {
}
