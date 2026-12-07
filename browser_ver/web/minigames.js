// The five minigames. Ball and Type are ported from
// Sources/Shared/MiniGames.swift (Ball is from TamaPoke.ino itself, Type
// from the ShadowEnemyx/TamaPoke "Expanded" fork -- see
// upstream-expanded/README.md and LICENSE/NOTICE). Dodge, Rhythm and Sponge
// are this browser build's own and replace the iOS app's Catch, Memo and
// Clean: each scores through the same C++ result call as the game it
// replaces, so the rewards, records and daily goals are unchanged.
// Physics/timers/sequence state only: main.js owns drawing and input.
const rnd = (n) => Math.floor(Math.random() * n);

// The C++ string table only knows the iOS games, so the three swapped-in
// games carry their own text, in its language order (ES EN FR DE IT PT KO).
const GAME_TEXT = {
  dodge: ["ESQUIVA", "DODGE", "ESQUIVE", "AUSWEICHEN", "SCHIVA", "ESQUIVA", "피하기"],
  rhythm: ["RITMO", "RHYTHM", "RYTHME", "RHYTHMUS", "RITMO", "RITMO", "리듬"],
  sponge: ["ESPONJA", "SPONGE", "EPONGE", "SCHWAMM", "SPUGNA", "ESPONJA", "스펀지"],
  dodgeHint: ["Arrastra para esquivar", "Drag to dodge", "Glisse pour esquiver",
    "Ziehen zum Ausweichen", "Trascina per schivare", "Arraste para esquivar",
    "드래그해서 피하세요"],
  rhythmHint: ["Toca cuando el aro se cierre", "Tap as the ring closes",
    "Touche quand l'anneau se ferme", "Tippe, wenn der Ring zugeht",
    "Tocca quando l'anello si chiude", "Toque quando o anel fechar",
    "링이 닫힐 때 터치하세요"],
  spongeHint: ["Frota la suciedad", "Scrub the dirt away", "Frotte la salete",
    "Schrubb den Schmutz weg", "Strofina via lo sporco", "Esfregue a sujeira",
    "문질러서 닦아 주세요"],
};

// fns.language() 7 is the English UI with Korean species names.
function gameText(key) {
  const lang = fns.language();
  return GAME_TEXT[key][lang === 7 ? 1 : lang] || GAME_TEXT[key][1];
}

const BallGame = {
  score: 0,
  misses: 0,
  ballX: 233, ballY: 96,
  vx: 0, vy: 0,
  petX: 233,
  hitX: 0, hitY: 0, hitAt: 0,
  overUntil: 0,
  newHigh: false,
  running: false,

  start() {
    this.score = 0;
    this.misses = 0;
    this.overUntil = 0;
    this.hitAt = 0;
    this.petX = 233;
    this.running = true;
    this.respawn();
  },

  respawn() {
    this.ballX = 150 + Math.random() * 166;
    this.ballY = 96;
    const speed = Math.min(1.6 + this.score * 0.05, 4.0);
    this.vx = Math.random() < 0.5 ? speed : -speed;
    this.vy = 0;
  },

  // dtMs scaled against the fork's own ~85ms frame, same as the Swift port,
  // so the ball moves at the same speed regardless of this port's tick rate.
  step(dtMs, now) {
    if (!this.running || this.overUntil !== 0) return;
    const k = Math.min(dtMs, 100) / 85.0;
    const gravity = Math.min(0.40 + this.score * 0.013, 0.80);
    this.vy += gravity * k;
    this.ballX += this.vx * k;
    this.ballY += this.vy * k;

    const dx = this.ballX - TP.cx, dy = this.ballY - TP.cy;
    const d = Math.sqrt(dx * dx + dy * dy);
    if (d > 205 && d > 0) {
      const nx = dx / d, ny = dy / d;
      const dot = this.vx * nx + this.vy * ny;
      if (dot > 0) {
        this.vx = (this.vx - 2 * dot * nx) * 0.85;
        this.vy = (this.vy - 2 * dot * ny) * 0.85;
      }
      this.ballX = TP.cx + nx * 205;
      this.ballY = TP.cy + ny * 205;
    }

    if (this.ballY > 384) {
      this.misses += 1;
      if (this.misses >= 3) {
        this.newHigh = Module._tp_play_result(this.score) !== 0;
        this.overUntil = now + 4000;
      } else {
        this.respawn();
      }
    }

    this.petX += Math.max(Math.min((this.ballX - this.petX) * 0.12 * k, 7), -7);
  },

  // Returns true if the tap connected.
  tap(x, y, now) {
    if (this.overUntil !== 0) return false;
    const dx = this.ballX - x, dy = this.ballY - y;
    if (dx * dx + dy * dy >= 74 * 74) return false;
    this.score += 1;
    const lift = 6.6 + (this.score > 16 ? 3.5 : this.score * 0.22);
    this.vy = -lift;
    this.vx = Math.max(Math.min(this.vx + dx * 0.12, 6.5), -6.5);
    this.hitX = this.ballX;
    this.hitY = this.ballY;
    this.hitAt = now;
    return true;
  },
};

// Dodge (replaces Catch): rocks fall across the habitat and the player
// drags anywhere to steer the creature along the ground under them. Each
// rock that lands clear scores; three hits or 20s end the run.
const DodgeGame = {
  groundY: 394, topY: 150, minX: 96, maxX: 370, rockR: 16, petSpeed: 600,

  score: 0, misses: 0,
  petX: 233, targetX: 233, petW: 56, petH: 56,
  rocks: [], spawnAt: 0, runUntil: 0, hurtAt: 0, startedAt: 0,
  overUntil: 0, newHigh: false,

  // petSize is the creature's visible size as drawn ({ w, h } in screen
  // px), so a rock only hurts when it visibly lands on it.
  start(now, petSize) {
    this.score = 0; this.misses = 0; this.overUntil = 0; this.hurtAt = 0;
    this.petX = 233; this.targetX = 233;
    this.petW = petSize.w; this.petH = petSize.h;
    this.rocks = [];
    this.startedAt = now; this.runUntil = now + 20000; this.spawnAt = now + 700;
  },
  spawn(now) {
    const speed = Math.min(160 + this.score * 7, 380); // px per second
    this.rocks.push({ x: this.minX + rnd(this.maxX - this.minX), y: this.topY, vy: speed });
    this.spawnAt = now + Math.max(950 - this.score * 20, 420);
  },
  // Returns "hurt" if a rock landed on the creature this frame, else null.
  step(dtMs, now, pointer) {
    if (this.overUntil !== 0) return null;
    if (now >= this.runUntil) { this.finish(now); return null; }
    if (now >= this.spawnAt) this.spawn(now);
    const dt = Math.min(dtMs, 100) / 1000;
    this.steer(pointer, dt);
    const hurt = this.moveRocks(dt, now);
    if (this.misses >= 3) this.finish(now);
    return hurt ? "hurt" : null;
  },
  steer(pointer, dt) {
    if (pointer) this.targetX = Math.min(Math.max(pointer.x, this.minX), this.maxX);
    const maxStep = this.petSpeed * dt;
    this.petX += Math.max(Math.min(this.targetX - this.petX, maxStep), -maxStep);
  },
  moveRocks(dt, now) {
    let hurt = false;
    for (const r of this.rocks) {
      r.y += r.vy * dt;
      if (this.touchesPet(r)) {
        r.gone = true; hurt = true;
        this.misses += 1; this.hurtAt = now;
      } else if (r.y >= this.groundY - this.rockR) {
        r.gone = true;
        this.score += 1;
      }
    }
    this.rocks = this.rocks.filter((r) => !r.gone);
    return hurt;
  },
  // A rock has to overlap the creature by a few px, not just graze it.
  touchesPet(r) {
    const reach = this.rockR * 0.75;
    return Math.abs(r.x - this.petX) < this.petW / 2 + reach &&
      r.y + reach > this.groundY - this.petH;
  },
  finish(now) {
    this.newHigh = Module._tp_catch_result(this.score) !== 0;
    this.overUntil = now + 4000;
  },
};

// Rhythm (replaces Memo): Memo's four pads and tones stay, but each note is
// a ring closing onto one pad -- tap that pad as the ring lands. Eight
// notes a round, every round a little faster; a wrong pad, an early tap or
// a note let through costs one of three lives. Scores its cleared rounds.
const RhythmGame = {
  padX: [142, 324, 142, 324], padY: [164, 164, 318, 318],
  notesPerRound: 8, maxRounds: 14, hitWindow: 150, leadIn: 700,

  notes: [], rounds: 0, misses: 0, beatMs: 640,
  flashPad: -1, flashGood: false, flashUntil: 0,
  overUntil: 0, newHigh: false, gain: 0,

  get approachMs() { return this.beatMs * 2; },

  start(now) {
    this.rounds = 0; this.misses = 0; this.overUntil = 0;
    this.flashPad = -1; this.flashUntil = 0;
    this.startRound(now);
  },
  startRound(now) {
    this.beatMs = Math.max(640 - this.rounds * 22, 340);
    this.notes = [];
    let at = now + this.leadIn + this.approachMs;
    for (let i = 0; i < this.notesPerRound; i++) {
      this.notes.push({ pad: rnd(4), hitAt: at, done: false });
      at += this.gapAfter(i);
    }
  },
  // From round 3 on, some gaps are half a beat -- only after odd notes, so
  // two never come in a row.
  gapAfter(i) {
    const half = this.rounds >= 2 && i % 2 === 1 && rnd(3) === 0;
    return half ? this.beatMs / 2 : this.beatMs;
  },
  padAt(x, y) {
    for (let i = 0; i < 4; i++) {
      const dx = x - this.padX[i], dy = y - this.padY[i];
      if (dx * dx + dy * dy <= 54 * 54) return i;
    }
    return -1;
  },
  pending() { return this.notes.filter((n) => !n.done); },
  // Returns "miss" if a note slipped past this frame, "round" when a round
  // was cleared, else null.
  step(now) {
    if (this.overUntil !== 0) return null;
    let event = null;
    for (const n of this.pending()) {
      if (now <= n.hitAt + this.hitWindow) continue;
      n.done = true;
      this.loseLife(now);
      event = "miss";
    }
    if (this.overUntil !== 0 || this.pending().length > 0) return event;
    return this.clearRound(now);
  },
  clearRound(now) {
    this.rounds += 1;
    if (this.rounds >= this.maxRounds) this.finish(now);
    else this.startRound(now);
    return "round";
  },
  // Called on pointerdown, not release, so the timing is the finger's own.
  // Returns { kind: "hit" | "miss" | "free" | "ignored", pad }; "free" is a
  // pad tapped with nothing near, which only plays its tone.
  press(x, y, now) {
    const pad = this.padAt(x, y);
    if (this.overUntil !== 0 || pad < 0) return { kind: "ignored", pad };
    const due = this.pending().filter((n) => Math.abs(now - n.hitAt) <= this.hitWindow);
    const match = due.find((n) => n.pad === pad);
    if (match) {
      match.done = true;
      this.flash(pad, true, now);
      return { kind: "hit", pad };
    }
    if (due.length > 0) {
      due[0].done = true;
      return this.wrongPress(pad, now);
    }
    const early = this.pending().some((n) => n.hitAt > now && n.hitAt - now <= this.hitWindow * 2);
    return early ? this.wrongPress(pad, now) : { kind: "free", pad };
  },
  wrongPress(pad, now) {
    this.flash(pad, false, now);
    this.loseLife(now);
    return { kind: "miss", pad };
  },
  flash(pad, good, now) {
    this.flashPad = pad; this.flashGood = good; this.flashUntil = now + 200;
  },
  loseLife(now) {
    this.misses += 1;
    if (this.misses >= 3) this.finish(now);
  },
  finish(now) {
    this.newHigh = Module._tp_memo_result(this.rounds) !== 0;
    this.gain = Module._tp_last_gain();
    this.overUntil = now + 4000;
  },
};

// Sponge (replaces Clean): dirt settles around the habitat and the player
// scrubs it off by dragging across it -- moving, not just holding still. A
// spot left too long dries in and costs one of three lives; 18s a run.
const SpongeGame = {
  maxSpots: 4, reach: 36, scrubPerPx: 0.55, maxStroke: 80,

  score: 0, misses: 0, spots: [], lastPointer: null,
  spawnAt: 0, until: 0, startedAt: 0,
  hitX: 0, hitY: 0, hitAt: 0,
  overUntil: 0, newHigh: false, gain: 0,

  start(now) {
    this.score = 0; this.misses = 0; this.spots = []; this.lastPointer = null;
    this.hitAt = 0; this.overUntil = 0;
    this.startedAt = now; this.until = now + 18000; this.spawnAt = now;
  },
  spawn(now) {
    const life = Math.max(5200 - this.score * 120, 3200);
    this.spots.push({ x: 88 + rnd(290), y: 122 + rnd(224), dirt: 100, dryAt: now + life });
    this.spawnAt = now + Math.max(1100 - this.score * 40, 600);
  },
  // Returns "miss" if a spot dried in this frame, "clean" if one came off,
  // else null.
  step(now, pointer) {
    if (this.overUntil !== 0) return null;
    if (now >= this.until) { this.finish(now); return null; }
    if (now >= this.spawnAt && this.spots.length < this.maxSpots) this.spawn(now);
    const cleaned = this.scrub(pointer, this.strokeLength(pointer), now);
    const dried = this.dryOut(now);
    if (this.misses >= 3) this.finish(now);
    if (dried) return "miss";
    return cleaned ? "clean" : null;
  },
  // How far the finger moved since the last frame. A lift forgets the old
  // position, so the next touch does not count as one long stroke.
  strokeLength(pointer) {
    const last = this.lastPointer;
    this.lastPointer = pointer ? { x: pointer.x, y: pointer.y } : null;
    if (!pointer || !last) return 0;
    return Math.min(Math.hypot(pointer.x - last.x, pointer.y - last.y), this.maxStroke);
  },
  scrub(pointer, moved, now) {
    if (moved === 0) return false;
    let cleaned = false;
    for (const s of this.spots) {
      if (Math.hypot(pointer.x - s.x, pointer.y - s.y) > this.reach) continue;
      s.dirt -= moved * this.scrubPerPx;
      if (s.dirt > 0) continue;
      s.gone = true; cleaned = true;
      this.score += 1;
      this.hitX = s.x; this.hitY = s.y; this.hitAt = now;
    }
    this.spots = this.spots.filter((s) => !s.gone);
    return cleaned;
  },
  dryOut(now) {
    const before = this.spots.length;
    this.spots = this.spots.filter((s) => now < s.dryAt);
    this.misses += before - this.spots.length;
    return this.spots.length < before;
  },
  finish(now) {
    this.newHigh = Module._tp_clean_result(this.score) !== 0;
    this.gain = Module._tp_last_gain();
    this.overUntil = now + 4000;
  },
};

// Type: a type-effectiveness quiz -- pick which of three types beats the
// shown one before the 4.2s clock runs out. Ports TPTypeGame -- mirrors
// nextTypeQuestion/typeTap/renderTypeGame. Type ids are dex.h's TYPE_*
// values (1 NORMAL .. 18 FAIRY), matching browser_glue.cpp's
// tp_type_effect_pct wrapper around the real battleTypeEffectPct.
const TypeGame = {
  defenders: [5, 2, 3, 4, 13, 9, 10, 8, 11, 14, 15, 6, 16, 17, 18],
  counters: [2, 3, 5, 9, 3, 3, 4, 11, 12, 14, 6, 2, 7, 2, 17],
  options: [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18],

  enemy: 0, choices: [0, 0, 0], correct: 0,
  until: 0, score: 0, misses: 0,
  overUntil: 0, newHigh: false,

  start(now) {
    this.score = 0; this.misses = 0; this.overUntil = 0;
    this.nextQuestion(now);
  },
  nextQuestion(now) {
    const q = rnd(this.defenders.length);
    this.enemy = this.defenders[q];
    const answer = this.counters[q];
    this.correct = rnd(3);
    this.choices = [0, 0, 0];
    this.choices[this.correct] = answer;
    for (let i = 0; i < 3; i++) {
      if (i === this.correct) continue;
      let cand;
      do {
        cand = this.options[rnd(this.options.length)];
      } while (cand === answer || this.choices.includes(cand) ||
               Module._tp_type_effect_pct(cand, this.enemy) > 100);
      this.choices[i] = cand;
    }
    this.until = now + 4200;
  },
  step(now) {
    if (this.overUntil !== 0) return;
    if (now < this.until) return;
    this.misses += 1;
    if (this.misses >= 3) {
      this.newHigh = Module._tp_type_result(this.score) !== 0;
      this.gain = Module._tp_last_gain();
      this.overUntil = now + 4000;
    } else {
      this.nextQuestion(now);
    }
  },
  choiceAt(x, y) {
    // Same three 290x48 buttons renderTypeGame draws at x 88, y 210+60i.
    for (let i = 0; i < 3; i++) {
      const by = 210 + i * 60;
      if (x >= 88 && x <= 378 && y >= by && y <= by + 48) return i;
    }
    return -1;
  },
  tap(choice, now) {
    if (this.overUntil !== 0) return "ignored";
    if (choice === this.correct) {
      this.score += 1;
      this.nextQuestion(now);
      return "hit";
    }
    this.misses += 1;
    if (this.misses >= 3) {
      this.newHigh = Module._tp_type_result(this.score) !== 0;
      this.gain = Module._tp_last_gain();
      this.overUntil = now + 4000;
    }
    return "miss";
  },
};

// Training sack: 10 seconds of tapping, then the strength it bought.
// Ports TPSackGame; scoring/high-score live in C++ (browser_card2.cpp's
// tp_sack_* -- see the Battle-page "TRAIN STRENGTH" button that opens
// this).
const SackGame = {
  shake: 0,
  start(now) { this.shake = 0; Module._tp_sack_start(now); },
  step(now) {
    Module._tp_sack_step(now);
    if (this.shake > 0) this.shake = Math.max(0, this.shake - 1);
  },
  tap(now) {
    if (Module._tp_sack_is_over() !== 0) return;
    Module._tp_sack_tap(now);
    this.shake = 16;
  },
};
