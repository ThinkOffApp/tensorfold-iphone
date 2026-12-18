// Runs Cache Hit's rules headless with bots, to tune levelParams. Usage: node cachehit_tune.js <download-game.html>
const fs = require('fs');
const html = fs.readFileSync(process.argv[2], 'utf8');
const core = html.slice(html.indexOf('// ---- CORE START'), html.indexOf('// ---- CORE END'));
const M = new Function(core + '; return { levelParams, newGame, tick, load, speed, slotOf, cleared };')();
function rng(seed) { let s = seed >>> 0; return () => { s = (s * 1664525 + 1013904223) >>> 0; return s / 4294967296; }; }

// Bots. Each acts every `react` ms (a person's reaction time) and sees only the shown words.
const bots = {
  idle: () => {},                                     // never loads: only the forced loads on a stall
  // Loads the first shown word's expert that is missing, into the slot whose expert is needed last (or never)
  // in the shown words. One load at a time (waits for the flash to be free), as a careful player would.
  smart: (g) => {
    if (g.flashFree - g.now > g.p.loadBeats * g.p.beat * 0.5) return;   // at most one load queued, nearly done
    const shown = g.words.slice(g.idx, g.idx + g.p.ahead);
    const miss = shown.find(w => M.slotOf(g, w.e) < 0);
    if (!miss) return;
    let far = -1, farAt = -1;
    g.slots.forEach((s, i) => {
      if (s.readyAt > g.now) return;
      let at = shown.findIndex(w => w.e === s.e); if (at < 0) at = 999;
      if (at > farAt) { farAt = at; far = i; }
    });
    if (far >= 0 && farAt > shown.indexOf(miss)) { g.selected = far; M.load(g, miss.e); }
  },
  // Loads the first missing shown expert into the default (least recently used) slot, never picks a slot.
  simple: (g) => {
    if (g.flashFree > g.now) return;
    const miss = g.words.slice(g.idx, g.idx + g.p.ahead).find(w => M.slotOf(g, w.e) < 0);
    if (miss) M.load(g, miss.e);
  },
};
function play(l, bot, seed, react) {
  const g = M.newGame(l, rng(seed)); let nextAct = 0;
  while (!g.done && g.now < 600000) {
    M.tick(g, 16);
    if (g.now >= nextAct) { bots[bot](g); nextAct = g.now + react; }
  }
  return M.cleared(g);
}
const N = 200;
console.log('level  exp slots ahead beat load  goal hot | idle simple smart(250ms) smart(450ms)');
for (let l = 1; l <= 15; l++) {
  const p = M.levelParams(l), r = {};
  for (const [name, bot, react] of [['idle', 'idle', 250], ['simple', 'simple', 250], ['s250', 'smart', 250], ['s450', 'smart', 450]]) {
    let w = 0; for (let s = 0; s < N; s++) if (play(l, bot, s * 7919 + l, react)) w++; r[name] = (100 * w / N).toFixed(0) + '%';
  }
  console.log(`${String(l).padStart(5)} ${String(p.experts).padStart(4)} ${String(p.slots).padStart(5)} ${String(p.ahead).padStart(5)} ${String(p.beat).padStart(4)} ${p.loadBeats.toFixed(1).padStart(4)} ${p.goal.toFixed(1).padStart(5)} ${p.hot ? ' y ' : ' - '} | ${r.idle.padStart(4)} ${r.simple.padStart(6)} ${r.s250.padStart(11)} ${r.s450.padStart(12)}`);
}
