#!/usr/bin/env node
// Runs every Cobwebs face against the simulated watch in watch.js.
//
//     node Tools/facetests/run.js
//
// Needs only Node. No install, no network.

'use strict';
const path = require('path');
const { makeWatch, ok, section, summary } = require('./watch.js');

const FACES = path.join(__dirname, '..', '..', 'Faces');
const face = name => path.join(FACES, name);

// ---------------------------------------------------------- Notifications

function testNotifications() {
  section('Notifications.js');
  const w = makeWatch();
  const f = w.load(face('Notifications.js'),
    'init,enter,exit,ble_rx,a_short,l_short,a_long,l_long');
  const s = w.state;

  f.init();
  ok('init subscribes for background BLE', s.log.some(l => l.startsWith('subscribe:')));
  f.enter();
  ok('shows "none" with an empty list', s.main.includes('none'));

  w.clearLog();
  f.ble_rx('CN00X Joe Rogan');
  w.advance(300);
  ok('a notification beeps', s.log.some(l => l === 'beep' || l === 'short'));
  ok('and flashes the LED', s.log.includes('led_on'));
  ok('beep and flash land together',
     s.log.indexOf('led_on') < 2 && s.log.findIndex(l => l === 'beep' || l === 'short') < 3);
  ok('day digit shows index 1', s.day === ' 1');

  w.advance(9000);
  const frames = new Set(s.log.filter(l => l.startsWith('main:')).map(l => l.slice(5)));
  ok('scrolls the whole label', frames.size > 6 &&
     [...frames].some(x => x.startsWith('X Joe')) && [...frames].some(x => x.includes('ogan')));
  ok('LED ends off', !s.led);

  f.ble_rx('CN01Messenger Dani');
  f.ble_rx('CN02Gmail Indeed');
  w.advance(9000);
  ok('newest is index 1', s.day === ' 1');
  f.a_short(); ok('A steps to 2', s.day === ' 2');
  f.a_short(); ok('A steps to 3', s.day === ' 3');
  f.a_short(); ok('A wraps to 1', s.day === ' 1');
  f.l_short(); ok('L wraps back to 3', s.day === ' 3');

  f.ble_rx('CN00Fourth One');
  w.advance(9000);
  f.a_short(); f.a_short(); f.a_short();
  ok('keeps exactly 3', s.day === ' 1');

  w.clearLog();
  f.ble_rx('CSr4'); f.ble_rx('CSl31'); f.ble_rx('CSt0GGG'); f.ble_rx('CSa0');
  f.ble_rx('CN00Test');
  w.advance(12000);
  ok('custom pattern, 4 cycles, 12 short beeps',
     s.log.filter(l => l === 'short').length === 12);
  ok('custom LED count applied', s.log.filter(l => l === 'led_on').length === 12);

  w.clearLog();
  f.ble_rx('CT1'); w.advance(8000);
  ok('CT previews a tone without adding to the list',
     s.log.some(l => l === 'beep' || l === 'short') && s.day === ' 1');

  f.ble_rx('CX');
  ok('CX clears the list', s.main.includes('none'));

  w.clearLog();
  f.ble_rx('CSo1'); f.ble_rx('CSr2'); f.ble_rx('CSt0gggg');
  f.ble_rx('CN00SNAP Dani');
  w.advance(100);
  ok('sound-first holds the label back', s.main.includes('----'));
  ok('sound-first holds the LED back', !s.log.includes('led_on'));
  w.advance(4000);
  ok('sound-first then reveals the label', !s.main.includes('----'));
  ok('every beep precedes the first flash',
     s.log.findIndex(l => l === 'beep' || l === 'short') < s.log.indexOf('led_on'));

  f.ble_rx('CSo0');
  w.clearLog();
  let threw = false;
  for (const bad of ['', 'C', 'X', 'CN', 'CN00', 'CS', 'CSt', 'CSz9', 'CNxx??', 'C\u0000\u0001']) {
    try { f.ble_rx(bad); } catch (e) { threw = true; }
  }
  w.advance(5000);
  ok('malformed writes never throw', !threw);

  s.active = false;
  w.clearLog();
  f.ble_rx('CN00Offscreen');
  w.advance(8000);
  ok('still alerts while off screen', s.log.some(l => l === 'beep' || l === 'short'));
  ok('does not draw while off screen', !s.log.some(l => l.startsWith('main:')));
  s.active = true;

  f.exit();
  ok('exit leaves no timers running', s.timers.size === 0);
  ok('exit leaves the LED off', !s.led);
}

// -------------------------------------------------------------- Metronome

function testMetronome() {
  section('Metronome.js');
  const w = makeWatch();
  const f = w.load(face('Metronome.js'),
    'enter,exit,a_short,a_long,l_short,l_long,button,tilt');
  const s = w.state;

  f.enter();
  ok('opens silent', !s.log.some(l => l === 'beep' || l === 'short'));
  ok('shows 120 and beat 1', s.main === '120  1');
  ok('LAP off while stopped', !s.lap);

  w.clearLog();
  f.a_short();
  w.advance(2000);
  const ticks = s.log.filter(l => l === 'beep' || l === 'short').length;
  ok(`120 bpm gives 4 ticks in 2 s (got ${ticks})`, ticks >= 4 && ticks <= 5);
  ok('LAP lit while running', s.lap);
  ok('bar start uses the longer beep', s.log.filter(l => l === 'beep').length >= 1);
  ok('other beats use the short beep', s.log.filter(l => l === 'short').length >= 3);

  w.clearLog();
  f.a_short();
  w.advance(2000);
  ok('A again stops it', s.log.filter(l => l === 'beep' || l === 'short').length === 0 && !s.lap);

  f.a_long(); ok('A hold selects field 2', s.day === ' 2');
  f.a_long(); ok('then field 3', s.day === ' 3');
  f.a_long(); ok('then wraps to field 1', s.day === ' 1');

  const before = s.main;
  f.l_short();
  ok('L raises the tempo', s.main !== before && s.main.startsWith('121'));

  for (let i = 0; i < 200; i++) f.l_short();
  ok('tempo wraps instead of sticking', parseInt(s.main.slice(0, 3), 10) >= 20);

  f.l_long();
  w.advance(3000);
  const held = s.main;
  f.button(1, 1, 0);
  w.advance(3000);
  ok('releasing L stops the auto-repeat', s.main === held);

  f.tilt(); s.now += 500; f.tilt(); s.now += 500; f.tilt();
  const tapped = parseInt(s.main.slice(0, 3), 10);
  ok(`tap tempo reads 120 from 500 ms taps (got ${tapped})`, tapped >= 115 && tapped <= 125);
  ok('tap tempo selects the tempo field', s.day === ' 1');

  f.a_short();
  w.advance(1000);
  f.exit();
  ok('exit stops every timer', s.timers.size === 0);
}

// --------------------------------------------------------------- CoinFlip

function testCoinFlip() {
  section('CoinFlip.js');
  const w = makeWatch();
  const f = w.load(face('CoinFlip.js'), 'enter,exit,a_short,l_short,tap');
  const s = w.state;

  f.enter();
  ok('invites a flip before first use', s.main.includes('FLIP'));

  w.clearLog();
  f.a_short();
  w.advance(2000);
  ok('lands on heads or tails', s.main.includes('HEAdS') || s.main.includes('tAILS'));
  ok('spins before landing', s.log.filter(l => l.startsWith('main:')).length >= 4);
  ok('beeps on landing', s.log.includes('beep'));

  const seen = new Set();
  for (let i = 0; i < 200; i++) { f.a_short(); w.advance(2000); seen.add(s.main.trim()); }
  ok('both outcomes occur over 200 flips',
     seen.size === 2 && seen.has('HEAdS') && seen.has('tAILS'));

  f.l_short(); w.advance(2000);
  ok('L flips too', s.main.includes('HEAdS') || s.main.includes('tAILS'));
  f.tap(); w.advance(2000);
  ok('tap flips too', s.main.includes('HEAdS') || s.main.includes('tAILS'));

  const last = s.main;
  f.exit(); f.enter();
  ok('remembers the result on return', s.main === last);
  f.a_short(); f.exit();
  ok('exit cancels a spin in progress', s.timers.size === 0);
}

// --------------------------- the Swift encoders, through the face's parser

function testSwiftAgreement() {
  section('Swift encoders -> the real face parser');
  const w = makeWatch();
  const f = w.load(face('Notifications.js'), 'init,enter,exit,ble_rx,a_short,l_short');
  const s = w.state;
  f.init(); f.enter();

  const BUILT_IN = { gmail: 'GML', messenger: 'TXT', snapchat: 'SNAP', x: 'X' };
  const LIMIT = 16, MAX_WRITE = 20;
  const label = (app, who) => {
    const code = BUILT_IN[app.toLowerCase()] ||
      [...app].filter(c => /[a-z0-9]/i.test(c)).slice(0, 4).join('').toUpperCase();
    if (!who.trim()) return code.slice(0, LIMIT);
    if (code.length + 1 >= LIMIT) return code.slice(0, LIMIT);
    return code + ' ' + who.trim().slice(0, LIMIT - code.length - 1);
  };
  const notification = (l, t, u) => 'CN' + t + (u ? '1' : '0') + l.slice(0, LIMIT);

  for (const [app, who, want] of [
    ['X', 'Joe Rogan', 'X Joe Rogan'],
    ['Messenger', 'Dani', 'TXT Dani'],
    ['Gmail', 'Indeed', 'GML Indeed'],
  ]) {
    const built = label(app, who);
    ok(`"${app}" / "${who}" becomes "${want}"`, built === want);
    const msg = notification(built, 0, false);
    ok(`  fits one write (${Buffer.byteLength(msg)}B)`, Buffer.byteLength(msg) <= MAX_WRITE);
    w.clearLog();
    f.ble_rx(msg);
    w.advance(9000);
    const frames = new Set(s.log.filter(l => l.startsWith('main:')).map(l => l.slice(5)));
    ok('  the face scrolls it in full',
       [...frames].some(x => x.startsWith(want.slice(0, 6))) &&
       [...frames].some(x => x.includes(want.slice(-4))));
  }
}

// ---------------------------------------------------------------- Sonnerie

function testSonnerie() {
  section('Sonnerie.js');
  const w = makeWatch();
  const f = w.load(face('Sonnerie.js'),
    'init,enter,exit,ble_rx,a_short,a_long,l_short,l_long,clock_minute,clock_hour');
  const s = w.state;

  // The harness clock drives Date, so set the time by moving `now`.
  const setTime = (h, m) => { s.now = Date.UTC(2026, 0, 1, h, m); };
  const strikes = () => s.log.filter(x => x === 'beep' || x === 'short');
  const longs = () => s.log.filter(x => x === 'beep').length;
  const shorts = () => s.log.filter(x => x === 'short').length;

  f.init();
  f.enter();
  ok('subscribes in the background', s.log.some(x => x.startsWith('subscribe:')));

  // Petite sonnerie is the default: hours on the hour.
  setTime(3, 0);
  w.clearLog(); f.ble_rx('CHq0'); f.clock_minute(); w.advance(20000);
  ok('petite: 3 o\'clock strikes 3 hour gongs', longs() === 3 && shorts() === 0);

  setTime(3, 45);
  w.clearLog(); f.clock_minute(); w.advance(20000);
  ok('petite: quarter to strikes 3 quarter pairs, no hours',
     longs() === 3 && shorts() === 3);

  setTime(3, 20);
  w.clearLog(); f.clock_minute(); w.advance(20000);
  ok('petite: nothing on a non-quarter', strikes().length === 0);

  // Grande sonnerie repeats the hour at every quarter.
  f.ble_rx('CHm5');
  setTime(3, 45);
  w.clearLog(); f.clock_minute(); w.advance(30000);
  ok('grande: quarter to three strikes hours then quarters',
     longs() === 6 && shorts() === 3);

  setTime(3, 0);
  w.clearLog(); f.clock_minute(); w.advance(20000);
  ok('grande: on the hour is hours only', longs() === 3 && shorts() === 0);

  // The repeater push: hours, quarters, then minutes past the quarter.
  f.ble_rx('CHm4');
  setTime(10, 52);
  w.clearLog(); f.a_short(); w.advance(40000);
  // 10 hours, 3 quarters (3 long + 3 short), 7 minutes
  ok('repeater at 10:52 strikes 10 + 3 quarters + 7 minutes',
     longs() === 13 && shorts() === 10);

  setTime(12, 0);
  w.clearLog(); f.a_short(); w.advance(30000);
  ok('repeater at 12:00 strikes 12 and nothing else', longs() === 12 && shorts() === 0);

  // 12-hour counting.
  setTime(15, 0);
  w.clearLog(); f.ble_rx('CHm2'); f.clock_hour(); w.advance(20000);
  ok('15:00 strikes 3 when counting 1-12', longs() === 3);
  f.ble_rx('CHh0');
  w.clearLog(); f.clock_hour(); w.advance(30000);
  ok('15:00 strikes 15 when counting 0-23', longs() === 15);
  f.ble_rx('CHh1');

  // Quiet hours, including the wrap past midnight.
  f.ble_rx('CHn2208'); f.ble_rx('CHq1');
  setTime(23, 0);
  w.clearLog(); f.clock_hour(); w.advance(20000);
  ok('silent at 23:00 inside quiet hours', strikes().length === 0);
  setTime(3, 0);
  w.clearLog(); f.clock_hour(); w.advance(20000);
  ok('silent at 03:00, so quiet hours wrap midnight', strikes().length === 0);
  setTime(9, 0);
  w.clearLog(); f.clock_hour(); w.advance(20000);
  ok('sounds at 09:00 outside quiet hours', longs() === 9);

  // The repeater push ignores quiet hours: you asked for it.
  setTime(23, 30);
  w.clearLog(); f.a_short(); w.advance(30000);
  ok('the repeater push still answers during quiet hours', strikes().length > 0);

  // Silencing.
  setTime(12, 0);
  w.clearLog(); f.a_short(); w.advance(400); f.l_short(); w.advance(30000);
  ok('L silences a strike in progress', longs() < 12);
  ok('silencing leaves no timer', s.timers.size === 0);

  // Mode cycling and off.
  f.ble_rx('CHm0');
  setTime(12, 0);
  w.clearLog(); f.clock_hour(); f.clock_minute(); w.advance(20000);
  ok('mode off strikes nothing', strikes().length === 0);

  w.clearLog();
  for (let i = 0; i < 6; i++) f.a_long();
  ok('A hold cycles the modes and returns', s.day === ' 0');

  // Robustness.
  w.clearLog();
  let threw = false;
  for (const bad of ['', 'C', 'CH', 'CHm', 'CHn', 'CHn12', 'CHg', 'CHzz', 'CH\u0000']) {
    try { f.ble_rx(bad); } catch (e) { threw = true; }
  }
  w.advance(5000);
  ok('malformed settings never throw', !threw);

  f.ble_rx('CHm5');
  s.active = false;
  setTime(14, 15);   // outside the quiet window set above
  w.clearLog(); f.clock_minute(); w.advance(30000);
  ok('strikes while off screen', strikes().length > 0);
  ok('does not draw while off screen', !s.log.some(x => x.startsWith('main:')));
  s.active = true;

  f.exit();
  ok('exit stops every timer', s.timers.size === 0);
  ok('exit leaves the LED off', !s.led);
}

function testHeartbeat() {
  section('Heartbeat.js');
  const w = makeWatch();
  const f = w.load(face('Heartbeat.js'), 'init,enter,exit,a_short,clock_minute');
  const s = w.state;
  f.init();
  ok('subscribes to the minute in the background', s.log.some(l => l.startsWith('subscribe:')));
  w.clearLog();
  for (let i = 0; i < 6; i++) f.clock_minute();
  const sends = s.log.filter(l => l.startsWith('send:'));
  ok('sends every two minutes (3 in 6)', sends.length === 3);
  f.enter(); f.a_short();
  ok('A sends one now', s.log.filter(l => l.startsWith('send:')).length === 4);
  ok('display counts what it sent', s.main.includes('4'));
  ok('no timers at all', s.timers.size === 0);
}

testNotifications();
testHeartbeat();
testMetronome();
testCoinFlip();
testSwiftAgreement();
testSonnerie();
process.exit(summary() ? 0 : 1);
