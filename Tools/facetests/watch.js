// A simulated Ollee Watch, enough to exercise a face's logic in Node.
//
// Models what the real watch gives a face: the two beep lengths, the LED, the
// 6-character main digits and 2-character day digits, the 4 shared timer
// slots, and a clock the test drives rather than the wall clock.

'use strict';

const RealDate = Date;

function makeWatch() {
  const state = {
    now: 0, nextId: 1, timers: new Map(), log: [],
    main: '', day: '', active: true, led: false, lap: false, colon: false,
  };

  const Ollee = {
    drawMain: t => {
      const s = String(t);
      state.main = s.length > 6 ? s.slice(0, 6) : s.padStart(6);
      state.log.push('main:' + state.main);
    },
    drawDay: t => { state.day = String(t).padStart(2); },
    clear: () => { state.main = ''; state.day = ''; },
    drawLap: v => { state.lap = !!v; },
    drawColon: v => { state.colon = !!v; },
    drawPM: () => {}, drawHR: () => {},
    beep: () => state.log.push('beep'),
    beepShort: () => state.log.push('short'),
    led_on: () => { state.led = true; state.log.push('led_on'); },
    led_off: () => { if (state.led) state.log.push('led_off'); state.led = false; },
    active: () => state.active,
    subscribe: bits => state.log.push('subscribe:' + bits),
    unsubscribe: () => {},
    connected: () => true,
    send: data => { state.log.push('send:' + data); return true; },
    battery: () => 2.85,
    temperature: () => 21,
    steps: () => 1234,
    databank: () => '',
    hwRand: () => Math.floor(Math.random() * 0xEFFF),
    setTimeout: (fn, ms) => {
      const id = state.nextId++;
      state.timers.set(id, { fn, at: state.now + ms, repeat: 0 });
      return id;
    },
    setInterval: (fn, ms) => {
      const id = state.nextId++;
      state.timers.set(id, { fn, at: state.now + ms, repeat: ms });
      return id;
    },
    clearTimeout: id => state.timers.delete(id),
    clearInterval: id => state.timers.delete(id),
  };

  // The watch's own globals, as the firmware defines them.
  const globals = {
    Ollee,
    E_BUTTONS: 1, E_A_SHORT: 2, E_A_LONG: 4, E_L_SHORT: 8, E_L_LONG: 16,
    E_TILT: 32, E_TAP: 64, E_BLE_RX: 128, E_CLOCK_MINUTE: 256,
    E_CLOCK_HOUR: 512, E_CLOCK_SECOND: 1024,
    E_BLE_CONNECT: 2048, E_BLE_DISCONNECT: 4096,
    B_A: 0, B_L: 1, E_DOWN: 0, E_UP: 1,
    Math, String, isNaN, console,
    // Faces time things with the clock, as the docs require, so the harness
    // drives the clock. UTC throughout, so a test reads the same wherever it
    // runs; the watch's own getHours() is local, which for these purposes is
    // the same thing.
    Date: function () {
      const d = new RealDate(state.now);
      return {
        getTime: () => state.now,
        getHours: () => d.getUTCHours(),
        getMinutes: () => d.getUTCMinutes(),
        getSeconds: () => d.getUTCSeconds(),
        getDay: () => d.getUTCDay(),
        getDate: () => d.getUTCDate(),
        getMonth: () => d.getUTCMonth(),
        getFullYear: () => d.getUTCFullYear(),
      };
    },
  };

  return {
    state,
    Ollee,
    load(path, hooks) {
      const src = require('fs').readFileSync(path, 'utf8');
      const body = src + '; return {' + hooks + '};';
      return new Function(...Object.keys(globals), body)(...Object.values(globals));
    },
    advance(ms) {
      const end = state.now + ms;
      let guard = 0;
      while (guard++ < 100000) {
        let due = null;
        for (const [id, t] of state.timers) {
          if (t.at <= end && (!due || t.at < due[1].at)) due = [id, t];
        }
        if (!due) break;
        const [id, t] = due;
        state.now = t.at;
        if (t.repeat) t.at = state.now + t.repeat; else state.timers.delete(id);
        t.fn();
      }
      state.now = end;
    },
    clearLog() { state.log.length = 0; },
  };
}

let passed = 0, failed = 0;
function ok(label, condition) {
  console.log((condition ? '  PASS ' : '  FAIL ') + label);
  condition ? passed++ : failed++;
}
function section(name) { console.log('\n' + name); }
function summary() {
  console.log(`\n${passed} passed, ${failed} failed`);
  return failed === 0;
}

module.exports = { makeWatch, ok, section, summary };
