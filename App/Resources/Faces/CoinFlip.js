// Cobwebs Coin Flip
//
// Press A for heads or tails. That is all it does.
//
//   A       flip
//   L       flip
//   Tap     flip (optional; both buttons do the same)
//
// A short spin plays before the result so it feels like a flip rather than a
// readout. Everything stops on exit, and nothing runs in the background.
//
// The words are chosen for a segment LCD: H, E, A, d, S, t, I and L all read
// cleanly. Check the emulator's Character set panel if you change them —
// digit positions 4 and 6 remap some characters.

var SPIN_FRAMES = ["HEAd  ", "tAIL  ", "HEAd  ", "tAIL  ", "HEAd  "];
var SPIN_MS = 110;

var spinId = -1;
var spinAt = 0;
var result = "";

var subscribe = E_A_SHORT + E_L_SHORT + E_TAP;

function stopSpin() {
  if (spinId !== -1) Ollee.clearTimeout(spinId);
  spinId = -1;
}

function show(text) {
  if (Ollee.active()) Ollee.drawMain(text);
}

function land() {
  spinId = -1;
  // hwRand returns 0 to 0xEFFF, so the low bit is as good as a coin.
  result = Ollee.hwRand() % 2 === 0 ? " HEAdS" : " tAILS";
  show(result);
  Ollee.beep();
}

function spinStep() {
  spinId = -1;
  if (spinAt >= SPIN_FRAMES.length) {
    land();
    return;
  }
  show(SPIN_FRAMES[spinAt]);
  Ollee.beepShort();
  spinAt++;
  spinId = Ollee.setTimeout(spinStep, SPIN_MS);
}

function flip() {
  stopSpin();
  spinAt = 0;
  spinStep();
}

function a_short() {
  flip();
}

function l_short() {
  flip();
}

function tap() {
  flip();
}

function enter() {
  Ollee.clear();
  show(result === "" ? "  FLIP" : result);
}

function exit() {
  stopSpin();
}
