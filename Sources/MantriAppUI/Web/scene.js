"use strict";
/* The moving court.

   Draws FIGURES on one canvas: the minister at the centre, a body for each task
   or resting member on a tilted path round it, and a spark for each thing that
   really passes between them. It knows nothing of orders: draw.js tells it who
   is there and in what state. The names are ordinary buttons laid over it.

   It must not use the battery for nothing. It draws 60 pictures a second while
   somebody works and 30 at rest, and none at all while the window is hidden,
   while something covers the court, or while the court is held still. */
const Scene = (() => {
  const TAU = Math.PI * 2;
  const WHITE = [255, 255, 255];
  const COLOUR = {
    cyan: [124, 217, 255],
    warm: [247, 162, 94],
    red: [255, 127, 110],
    grey: [141, 148, 171],
    dim: [112, 170, 200],
  };
  /* turn: how fast the figure spins. ring: what is drawn round it. halo: how far it glows. */
  const LOOK = {
    idle: { colour: COLOUR.dim, alpha: 0.95, turn: 0.35 },
    work: { colour: COLOUR.warm, alpha: 1, turn: 1.5, halo: 0.5, beats: true },
    wait: { colour: COLOUR.cyan, alpha: 0.95, turn: 0.3, ring: "arc", halo: 0.16 },
    done: { colour: COLOUR.cyan, alpha: 1, turn: 0.12, ring: "whole", halo: 0.3 },
    fail: { colour: COLOUR.red, alpha: 1, turn: 0, ring: "broken", halo: 0.42 },
    stop: { colour: COLOUR.grey, alpha: 0.85, turn: 0, ring: "dashed" },
    flag: { colour: COLOUR.red, alpha: 1, turn: 0.12, ring: "blink", halo: 0.34 },
  };
  /* The centre: its colour, and how brightly it burns. */
  const CENTRE = {
    idle: { colour: COLOUR.cyan, heat: 0.2 },
    work: { colour: COLOUR.warm, heat: 0.95 },
    wait: { colour: COLOUR.cyan, heat: 0.34 },
    flag: { colour: COLOUR.red, heat: 0.5 },
    off: { colour: COLOUR.dim, heat: 0 },
  };

  let canvas, pen, labels;
  let moved = () => {};
  let width = 0;
  let height = 0;
  let scale = 1;
  /** The room between the panels, the bar and the order box. */
  let area = { x: 0, y: 0, w: 800, h: 500 };

  let still = false; // nothing moves: reduced motion, or the King's wish
  let held = false; // the path stops for a moment, so a member can be read or clicked
  let covered = false; // a report, the settings or the setup screen is in front
  let request = 0;
  let lastFrame = 0;
  let time = 0;

  let path = 0.5; // how far round the court has moved
  let pace = 1;
  let roll = 0;
  let lean = [0, 0];
  let flash = 0;
  let seat = null; // where the centre is; it glides when the room changes
  const bodies = new Map();
  const sparks = [];
  const centre = { colour: [...COLOUR.cyan], heat: 0.2, want: CENTRE.idle, busy: false };

  const mix = (a, b, k) => a.map((x, i) => x + (b[i] - x) * k);
  const rgba = (c, alpha) => `rgba(${c[0] | 0},${c[1] | 0},${c[2] | 0},${alpha})`;
  const isSeen = () => !covered && !document.hidden;

  /* ---------- Where things are ---------- */

  function shape() {
    const r = Math.min(area.h * 0.185, area.w * 0.15, 110);
    return {
      r,
      x: seat ? seat.x : area.x + area.w / 2,
      y: seat ? seat.y : area.y + area.h * 0.485,
      rx: Math.min(area.w * 0.4, r * 3.3),
      ry: Math.min(area.h * 0.335, r * 1.88),
      tilt: -0.17,
    };
  }

  function onPath(angle, g) {
    const x = g.rx * Math.cos(angle);
    const y = g.ry * Math.sin(angle);
    const c = Math.cos(g.tilt);
    const s = Math.sin(g.tilt);
    return { x: g.x + x * c - y * s, y: g.y + x * s + y * c, depth: Math.sin(angle) };
  }

  /** Where a spark starts or ends: "mid", "box" (the order box) or a body's id. */
  function whereIs(end) {
    if (end === "box") return { x: area.x + area.w / 2, y: area.y + area.h + 30 };
    return bodies.get(end) || shape();
  }

  function alongSpark(spark, k) {
    const a = whereIs(spark.from);
    const b = whereIs(spark.to);
    const q = k * k * (3 - 2 * k);
    const u = 1 - q;
    const bendX = (a.x + b.x) / 2 + (b.y - a.y) * 0.22;
    const bendY = (a.y + b.y) / 2 - (b.x - a.x) * 0.22;
    return {
      x: u * u * a.x + 2 * u * q * bendX + q * q * b.x,
      y: u * u * a.y + 2 * u * q * bendY + q * q * b.y,
    };
  }

  /* ---------- Moving ---------- */

  function step(dt) {
    const ease = (rate) => (still ? 1 : Math.min(1, dt * rate));
    pace += ((held || still ? 0 : 1) - pace) * Math.min(1, dt * 5);
    path += dt * 0.1 * pace * (centre.busy ? 1 : 0.6);
    roll += dt * pace * (0.07 + centre.want.heat * 0.3);

    const x = area.x + area.w / 2;
    const y = area.y + area.h * 0.485;
    if (!seat || still) seat = { x, y };
    seat.x += (x - seat.x) * ease(6);
    seat.y += (y - seat.y) * ease(6);
    centre.colour = mix(centre.colour, centre.want.colour, ease(2.6));
    centre.heat += (centre.want.heat - centre.heat) * ease(2.6);
    flash *= Math.exp(-dt * 1.4);

    const g = shape();
    for (const b of bodies.values()) {
      const look = LOOK[b.state];
      const gap = ((b.slot - b.angle + TAU * 1.5) % TAU) - TAU / 2;
      b.angle += gap * ease(2.4);
      b.shown += ((b.gone ? 0 : 1) - b.shown) * ease(3.4);
      b.spin += dt * pace * look.turn;
      b.colour = mix(b.colour, look.colour, ease(4));
      b.hit *= 0.94;
      const p = onPath(path + b.angle, g);
      const out = 0.35 + 0.65 * b.shown;
      b.x = g.x + (p.x - g.x) * out;
      b.y = g.y + (p.y - g.y) * out;
      b.depth = p.depth;
      if (b.gone && b.shown < 0.03) bodies.delete(b.id);
    }

    for (let i = sparks.length - 1; i >= 0; i--) {
      const spark = sparks[i];
      spark.k += dt / 1.05;
      if (spark.k < 1) continue;
      if (spark.to === "mid") flash = Math.max(flash, 0.8);
      else if (bodies.has(spark.to)) bodies.get(spark.to).hit = 1;
      sparks.splice(i, 1);
    }
    // The centre leans towards where a spark is going.
    const pull = sparks.length ? whereIs(sparks[0].to) : g;
    lean = [
      lean[0] + ((pull.x - g.x) / 400 - lean[0]) * Math.min(1, dt * 2),
      lean[1] + ((pull.y - g.y) / 400 - lean[1]) * Math.min(1, dt * 2),
    ];
  }

  /* ---------- Drawing ---------- */

  function glow(x, y, r, colour, alpha) {
    const g = pen.createRadialGradient(x, y, 0, x, y, r);
    g.addColorStop(0, rgba(colour, alpha));
    g.addColorStop(0.45, rgba(colour, alpha * 0.42));
    g.addColorStop(1, rgba(colour, 0));
    disc(x, y, r, g);
  }

  function disc(x, y, r, fill) {
    pen.fillStyle = fill;
    pen.beginPath();
    pen.arc(x, y, r, 0, TAU);
    pen.fill();
  }

  function arc(x, y, r, from, to) {
    pen.beginPath();
    pen.arc(x, y, r, from, to);
    pen.stroke();
  }

  /** Turns a figure, then draws its far lines faintly and its near ones brightly. */
  function drawFigure(figure, x, y, r, [rx, ry, rz], colour, alpha, weight) {
    const [cx, sx] = [Math.cos(rx), Math.sin(rx)];
    const [cy, sy] = [Math.cos(ry), Math.sin(ry)];
    const [cz, sz] = [Math.cos(rz), Math.sin(rz)];
    const points = figure.points.map(([px, py, pz]) => {
      const x1 = px * cz - py * sz;
      const y1 = px * sz + py * cz;
      const x2 = x1 * cy + pz * sy;
      const z2 = pz * cy - x1 * sy;
      const y3 = y1 * cx - z2 * sx;
      const z3 = z2 * cx + y1 * sx;
      const nearer = 1 / (1 - z3 * 0.22);
      return [x + x2 * r * nearer, y + y3 * r * nearer, z3];
    });
    const brightness = (z) => Math.max(0.2, Math.min(1, 0.62 + z * 0.62));

    // Four strengths of line, so a figure takes a few strokes and not one for each line.
    const strengths = [[], [], [], []];
    for (const [a, b, strength] of figure.lines) {
      const q = brightness((points[a][2] + points[b][2]) / 2) * strength;
      strengths[Math.min(3, (q * 4) | 0)].push([a, b]);
    }
    pen.lineCap = "round";
    strengths.forEach((lines, i) => {
      if (!lines.length) return;
      const q = (i + 0.75) / 4;
      pen.beginPath();
      for (const [a, b] of lines) {
        pen.moveTo(points[a][0], points[a][1]);
        pen.lineTo(points[b][0], points[b][1]);
      }
      if (i > 1) {
        pen.strokeStyle = rgba(colour, alpha * q * 0.16);
        pen.lineWidth = weight * 4.2;
        pen.stroke();
      }
      pen.strokeStyle = rgba(colour, alpha * q);
      pen.lineWidth = weight;
      pen.stroke();
    });
    const hot = mix(colour, WHITE, 0.45);
    for (const [a, size] of figure.nodes) {
      const q = brightness(points[a][2]);
      disc(points[a][0], points[a][1], weight * 1.5 * size * (0.6 + q * 0.6), rgba(q > 0.7 ? hot : colour, alpha * q));
    }
  }

  function drawRing(kind, x, y, r, colour, alpha) {
    pen.lineWidth = 1.2;
    pen.strokeStyle = rgba(colour, alpha);
    if (kind === "whole") return arc(x, y, r, 0, TAU);
    if (kind === "broken") {
      for (const i of [0, 1, 2]) arc(x, y, r, (i * TAU) / 3 + 0.25, ((i + 1) * TAU) / 3 - 0.25);
      return;
    }
    const blink = still ? 0.9 : 0.45 + 0.5 * Math.abs(Math.sin(time * 2.6));
    pen.strokeStyle = rgba(colour, alpha * (kind === "blink" ? blink : 0.5));
    pen.setLineDash([4, 5]);
    arc(x, y, r, 0, TAU);
    pen.setLineDash([]);
    if (kind !== "arc") return;
    const from = still ? -0.6 : time * 1.7;
    pen.strokeStyle = rgba(mix(colour, WHITE, 0.4), alpha);
    pen.lineWidth = 1.6;
    arc(x, y, r, from, from + 1.2);
  }

  function drawBody(b, g) {
    const look = LOOK[b.state];
    const size = Math.max(13, Math.min(19, g.r * 0.2)) * (1 + b.depth * 0.14);
    const alpha = look.alpha * b.shown * (0.86 + 0.14 * b.depth);
    const beat = look.beats && !still ? 0.78 + 0.22 * Math.sin(time * 2.4 + b.slot * 3) : 1;
    if (look.halo) glow(b.x, b.y, size * 2.9, b.colour, (look.halo * beat + b.hit * 0.4) * b.shown);
    const spin = still ? 0.5 : b.spin;
    const turn = [0.35, Math.sin(spin * 0.9) * 0.75, b.persona === "sarathi" ? spin * 0.8 : 0];
    drawFigure(FIGURES[b.persona], b.x, b.y, size, turn, b.colour, alpha, 1.15);
    if (look.ring) drawRing(look.ring, b.x, b.y, size * 1.62, b.colour, alpha);
  }

  function drawCentre(g) {
    const breath = still ? 0 : Math.sin(time * (centre.want.heat > 0.6 ? 2.2 : 0.9)) * 0.06;
    const turn = [
      0.16 + lean[1] * 0.8 + (still ? 0 : Math.sin(time * 0.31) * 0.1),
      (still ? -0.42 : Math.sin(time * 0.42) * 0.6) + lean[0] * 0.7,
      still ? 0.1 : roll,
    ];
    glow(g.x, g.y, g.r * 2.25, centre.colour, 0.13 + centre.heat * 0.42 + breath * 0.5 + flash * 0.2);
    const line = mix(centre.colour, WHITE, centre.heat * 0.2 + flash * 0.3);
    drawFigure(FIGURES.mantri, g.x, g.y, g.r, turn, line, 0.95, Math.max(1.1, g.r * 0.016));
    const core = 0.3 + centre.heat * 0.25 + flash * 0.3 + breath;
    glow(g.x, g.y, g.r * 0.62, mix(centre.colour, WHITE, 0.25), core);
    pen.font = `600 ${g.r * 0.5}px "MANTRI Deva"`;
    pen.textAlign = "center";
    pen.textBaseline = "alphabetic";
    pen.fillStyle = rgba(mix(centre.colour, WHITE, 0.86), 1);
    pen.fillText("म", g.x, g.y + g.r * 0.15);
  }

  function drawSpark(spark) {
    for (let i = 0; i < 9; i++) {
      const k = spark.k - i * 0.028;
      if (k < 0) return;
      const p = alongSpark(spark, k);
      if (i === 0) glow(p.x, p.y, 15, spark.colour, 0.75);
      const fill = i === 0 ? rgba(WHITE, 1) : rgba(spark.colour, (1 - i / 9) * 0.6);
      disc(p.x, p.y, i === 0 ? 2.6 : 2 * (1 - i / 10), fill);
    }
  }

  function paint() {
    const g = shape();
    pen.setTransform(scale, 0, 0, scale, 0, 0);
    pen.clearRect(0, 0, width, height);
    const farFirst = [...bodies.values()].sort((a, b) => a.depth - b.depth);
    for (const b of farFirst) if (b.depth < 0) drawBody(b, g);
    drawCentre(g);
    for (const b of farFirst) if (b.depth >= 0) drawBody(b, g);
    sparks.forEach(drawSpark);
    placeLabels();
    moved();
  }

  /** Keeps each name over its body. */
  function placeLabels() {
    for (const b of bodies.values()) {
      if (!b.label?.isConnected) b.label = labels.querySelector(`[data-body="${CSS.escape(b.id)}"]`);
      if (!b.label) continue;
      b.label.style.transform = `translate(${b.x.toFixed(1)}px,${b.y.toFixed(1)}px)`;
      b.label.style.opacity = b.shown.toFixed(2);
    }
  }

  /* ---------- The clock ---------- */

  function frame(now) {
    request = 0;
    if (still || !isSeen()) return;
    const gap = now - lastFrame;
    const isCalm = !centre.busy && !sparks.length;
    if (gap >= (isCalm ? 31 : 15)) {
      lastFrame = now;
      const dt = Math.min(0.05, gap / 1000);
      time += dt;
      step(dt);
      paint();
    }
    request = requestAnimationFrame(frame);
  }

  /** Starts the clock if it is not running. Held still, draws the change once and runs nothing. */
  function wake() {
    if (!canvas || !isSeen()) return;
    if (still) {
      step(1);
      step(1);
      paint();
    } else if (!request) {
      lastFrame = performance.now();
      request = requestAnimationFrame(frame);
    }
  }
  document.addEventListener("visibilitychange", wake);

  return {
    start(onCanvas, under, onMove) {
      canvas = onCanvas;
      pen = canvas.getContext("2d");
      labels = under;
      moved = onMove;
      wake();
    },
    size(w, h, room) {
      const density = Math.min(2, devicePixelRatio || 1);
      area = room;
      if (w !== width || h !== height || density !== scale) {
        [width, height, scale] = [w, h, density];
        canvas.width = w * density;
        canvas.height = h * density;
        canvas.style.width = w + "px";
        canvas.style.height = h + "px";
      }
      wake();
    },
    /** who: [{id, persona, state}] in order round the path, `state` one of LOOK. centreState: one of CENTRE. */
    set(centreState, who) {
      centre.want = CENTRE[centreState];
      centre.busy = centreState === "work" || who.some((w) => w.state === "work");
      who.forEach(({ id, persona, state }, i) => {
        const slot = (i / who.length) * TAU;
        const known = bodies.get(id);
        if (known) Object.assign(known, { persona, state, slot, gone: false });
        else {
          const colour = [...LOOK[state].colour];
          bodies.set(id, { id, persona, state, slot, angle: slot, spin: i * 1.3, colour, shown: 0, hit: 0, x: 0, y: 0, depth: 0 });
        }
      });
      for (const b of bodies.values()) {
        if (who.some((w) => w.id === b.id)) continue;
        // Out of sight nobody sees it leave, and nothing would ever clear it away.
        if (isSeen()) b.gone = true;
        else bodies.delete(b.id);
      }
      wake();
    },
    /** Gives a resting member's body to the task it has just been handed, or back. */
    rename(from, to) {
      const b = bodies.get(from);
      if (!b || bodies.has(to)) return;
      bodies.delete(from);
      bodies.set(to, Object.assign(b, { id: to, label: null }));
    },
    /** Sends a spark from one place to another: "mid", "box" or a body's id. */
    spark(from, to, isWarm) {
      if (still || !isSeen()) return;
      sparks.push({ from, to, k: 0, colour: isWarm ? COLOUR.warm : COLOUR.cyan });
      wake();
    },
    hold(isHeld) {
      held = isHeld;
    },
    still(isStill) {
      still = isStill;
      sparks.length = 0;
      cancelAnimationFrame(request);
      request = 0;
      wake();
    },
    cover(isCovered) {
      if (covered === isCovered) return;
      covered = isCovered;
      wake();
    },
    find: (id) => bodies.get(id) || null,
    placeLabels,
    redraw: wake,
    get area() {
      return area;
    },
    get shape() {
      return shape();
    },
    get isStill() {
      return still;
    },
  };
})();
