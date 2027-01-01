"use strict";
/* The moving court.

   Draws FIGURES on one canvas: the minister at the centre, a body for each task
   or resting member on a tilted path round it, and a spark for each thing that
   really passes between them. It knows nothing of orders: draw.js and window.js
   tell it who is there, in what state, and what has just happened. The names
   are ordinary buttons laid over it.

   It must not use the battery for nothing. It draws 60 pictures a second while
   something moves with purpose and 30 at rest, and none at all while the window
   is hidden, while something covers the court, or while the court is held
   still. Held still, by the King or by reduced motion, nothing moves at all: a
   change is drawn once, in its final place.

   Where each one sits follows one rule, so a crowded court stays readable (see
   `seating`): a few sit on the path, the rest on a second, wider path round
   it, and a court too large for both sits close in still rows, each figure
   with only its name under it. The court is drawn as large as the room lets
   it be, and the King can drag it about and draw it larger or smaller. */
const Scene = (() => {
  const TAU = Math.PI * 2;
  const WHITE = [255, 255, 255];
  const COLOUR = {
    cyan: [124, 217, 255],
    violet: [201, 164, 255],
    warm: [247, 162, 94],
    red: [255, 127, 110],
    grey: [141, 148, 171],
    dim: [112, 170, 200],
  };
  /* How the court moves. The pull request that set these says where each comes from. */
  const MOTION = {
    orbit: { work: 0.12, rest: 0.06 }, // radians a second: a turn in about 52 s at work, 105 s at rest
    orbitEase: 1.6, // how quickly the path takes up a new speed: most of the way in about a second
    colourEase: 2.6, // the centre's colour and glow: most of the way in 0.4 s, all of it by about 1.2 s
    beat: 2.4, // a working member's glow: one beat in about 2.6 s
    breath: { rest: 0.9, work: 2.2 }, // the centre's glow: about 7 s at rest, 2.9 s while it thinks
    spark: 1.05, // seconds from one end to the other
    ripple: { seconds: 2.4, rings: 3, gap: 0.3 }, // rings out from the centre when work is first handed out
    pulse: 1.6, // seconds the centre takes to cool after an order fails or is stopped
    depth: 0.18, // near figures are this much larger, far ones this much smaller
    asks: 1.96, // a figure that waits on the King breathes: one breath in about 3.2 s, as its row's dot does
  };
  /* How much room a seat takes round its figure, in the court's own size: as wide as the words under it may
     be, and from the top of the name over it to the foot of the last line under it. A figure's name and
     words are cut to its seat's width (window.css), so two seats that do not meet have words that do not meet. */
  const SEATS = {
    path: { w: 132, up: 51, down: 50, more: 17 }, // more: the second line under it, when the window is tall enough to show it
    rings: { w: 124, up: 51, down: 50, more: 0 },
    rows: { w: 88, up: 44, down: 28, more: 0 },
  };
  const ZOOM = { least: 0.5, most: 3, step: 1.25 };
  /** The least a court on its path, or on two, is drawn at before it sits in rows instead: smaller, its words are hard to read. */
  const READABLE = 0.72;
  /** Pictures a second, by mood. Every other mood draws none. */
  const PICTURES = { busy: 60, calm: 30 };
  /* turn: how fast the figure spins. ring: what is drawn round it. halo: how far it glows. */
  const LOOK = {
    idle: { colour: COLOUR.dim, alpha: 0.95, turn: 0.35 },
    work: { colour: COLOUR.warm, alpha: 1, turn: 1.5, halo: 0.5, beats: true },
    wait: { colour: COLOUR.cyan, alpha: 0.95, turn: 0.3, ring: "arc", halo: 0.16 },
    ask: { colour: COLOUR.violet, alpha: 1, turn: 0.2, ring: "breath", halo: 0.22 },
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
  /* What the centre does when an order ends badly: a colour that fades, and how far the path slows. */
  const PULSE = {
    fail: { colour: COLOUR.red, slows: 0.6 },
    stop: { colour: COLOUR.grey, slows: 0.2 },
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
  let speed = MOTION.orbit.rest; // how fast it moves round, now
  let pace = 1; // how freely the figures turn: none while held
  let roll = 0;
  let lean = [0, 0];
  let flash = 0;
  let pulse = { kind: null, colour: COLOUR.red, k: 0 };
  let anchor = null; // where the centre is drawn, and how large the court: it glides when the room changes
  let view = { zoom: 1, x: 0, y: 0 }; // what the King has done: drawn larger or smaller, and dragged
  let order = []; // the ids round the court, in their order
  let plan = null; // where each seat is: see `seating`
  let isTall = true; // the window is tall enough for a second line under a figure
  const bodies = new Map();
  let lines = []; // [{from, to, isDropped}]: a waiting step to a task it waits for
  let pointed = null; // the body the King points at: its lines are drawn brighter
  const sparks = [];
  const ripples = [];
  const centre = { colour: [...COLOUR.cyan], heat: 0.2, name: "idle", want: CENTRE.idle, busy: false };

  const mix = (a, b, k) => a.map((x, i) => x + (b[i] - x) * k);
  const rgba = (c, alpha) => `rgba(${c[0] | 0},${c[1] | 0},${c[2] | 0},${alpha})`;
  const isSeen = () => !covered && !document.hidden;
  const wantedSpeed = () => (held || still ? 0 : centre.busy ? MOTION.orbit.work : MOTION.orbit.rest);
  const isSettling = () => Math.abs(speed - wantedSpeed()) > 0.004 || pulse.k > 0 || flash > 0.05;

  /** busy, calm, still, covered, hidden or off: what the court is doing, and so how often it is drawn. */
  function mood() {
    if (!canvas) return "off";
    if (covered) return "covered";
    if (document.hidden) return "hidden";
    if (still) return "still";
    return centre.busy || sparks.length || ripples.length || isSettling() ? "busy" : "calm";
  }

  /* ---------- Where things are ---------- */

  /** The path, in the court's own size, round MANTRI at the centre (0, 0). */
  function shape() {
    const r = Math.min(area.h * 0.185, area.w * 0.15, 110);
    return { r, x: 0, y: 0, rx: Math.min(area.w * 0.42, r * 3.3), ry: Math.min(area.h * 0.35, r * 1.88), tilt: -0.17 };
  }

  /* ---------- Who sits where ---------- */

  /** A seat's box round its figure at (x, y). */
  const boxOf = (x, y, seat) => ({ left: x - seat.w / 2, right: x + seat.w / 2, top: y - seat.up, bottom: y + seat.down });
  const meet = (a, b) => a.left < b.right && b.left < a.right && a.top < b.bottom && b.top < a.bottom;
  /** MANTRI's own box: its button. */
  const centreBox = (g) => boxOf(0, 0, { w: g.r * 1.9, up: g.r * 0.95, down: g.r * 0.95 });
  /** The seat's full height, with a second line under the figure when the window shows one. */
  const seatOf = (kind) => {
    const seat = SEATS[kind];
    return { ...seat, down: seat.down + (isTall ? seat.more : 0) };
  };

  /** Whether `counts[i]` seats, evenly round each path `rings[i]`, keep clear of each other and of MANTRI
      however far round the court has turned. Every path turns together, so it is enough to try it at many turns. */
  function isClear(rings, counts, seat, g) {
    const middle = centreBox(g);
    for (let turn = 0; turn < 96; turn++) {
      const at = (turn / 96) * TAU;
      const boxes = rings.flatMap((ring, i) =>
        Array.from({ length: counts[i] }, (_, j) => {
          const p = onPath(at + ring.offset + (j / counts[i]) * TAU, ring);
          return boxOf(p.x, p.y, seat);
        }),
      );
      for (let a = 0; a < boxes.length; a++) {
        if (meet(boxes[a], middle)) return false;
        for (let b = a + 1; b < boxes.length; b++) if (meet(boxes[a], boxes[b])) return false;
      }
    }
    return true;
  }
  /** The most seats one path holds on its own. */
  function holds(ring, seat, g) {
    let most = 0;
    while (most < 64 && isClear([ring], [most + 1], seat, g)) most++;
    return most;
  }

  /** Where `count` seats go, round MANTRI at (0, 0):
      - "path": all on the one path, turning round the centre, each with its words under it;
      - "rings": the path full, the rest on a second, wider path round it, turning with it;
      - "rows": both paths full, every seat close in rows round the centre, held still, with only a name.
      Each seat is {ring, angle} on a path, or {x, y} in the rows. `box` holds every seat however the court turns. */
  function seating(count) {
    const g = shape();
    // The path widens a little for a few more, while the court can still be drawn large enough to read.
    const roomy = seatOf("path");
    for (const wider of [1, 1.15, 1.3, 1.45]) {
      const path = { ...g, rx: g.rx * wider, ry: g.ry * wider, offset: 0 };
      if (!isClear([path], [count], roomy, g)) continue;
      const plan = ringPlan("path", [path], [count], roomy, g);
      if (scaleOf(plan) >= READABLE) return plan;
      break;
    }
    const seat = seatOf("rings");
    const first = { ...g, offset: 0 };
    const inner = holds(first, seat, g);
    for (const apart of [1.45, 1.6, 1.75]) {
      const outer = { ...g, offset: Math.PI / Math.max(1, count - inner), rx: g.rx + seat.w * apart, ry: g.ry + (seat.up + seat.down) * apart };
      if (!isClear([first, outer], [inner, count - inner], seat, g)) continue;
      const plan = ringPlan("rings", [first, outer], [inner, count - inner], seat, g);
      if (scaleOf(plan) >= READABLE) return plan;
      break;
    }
    return rowPlan(count, seatOf("rows"), g);
  }
  /** How large a plan is drawn when every seat is in the room, up to its own size. */
  const scaleOf = ({ box }) => Math.min(1, area.w / (box.right - box.left), area.h / (box.bottom - box.top));
  function ringPlan(kind, rings, counts, seat, g) {
    const seats = rings.flatMap((ring, i) => Array.from({ length: counts[i] }, (_, j) => ({ ring: i, angle: ring.offset + (j / counts[i]) * TAU })));
    // A tilted path's own box, and a seat's box round each end of it.
    const box = centreBox(g);
    for (const ring of rings) {
      const [c, s] = [Math.cos(ring.tilt), Math.sin(ring.tilt)];
      const across = Math.hypot(ring.rx * c, ring.ry * s);
      const down = Math.hypot(ring.rx * s, ring.ry * c);
      grow(box, boxOf(0, 0, { w: across * 2 + seat.w, up: down + seat.up, down: down + seat.down }));
    }
    return { kind, rings, seats, seat, box };
  }
  /** Rows round the centre, each half a seat along from the one above, filled from the middle out in the
      shape of the room; MANTRI's own place is left empty. They are taken round the centre in order, as on the path. */
  function rowPlan(count, seat, g) {
    const w = seat.w + 4;
    const h = seat.up + seat.down + 4;
    const middle = centreBox(g);
    const spots = [];
    // Enough rows and columns round the centre for any number of seats.
    const reach = Math.ceil(Math.sqrt(count)) + 2;
    const [rows, cols] = [Math.max(12, reach), Math.max(16, reach)];
    for (let row = -rows; row <= rows; row++) {
      for (let col = -cols; col <= cols; col++) {
        const x = (col + (row % 2 ? 0.5 : 0)) * w;
        const y = row * h;
        if (meet(boxOf(x, y, seat), middle)) continue;
        spots.push({ x, y, far: (x / area.w) ** 2 + (y / area.h) ** 2 });
      }
    }
    const taken = spots.sort((a, b) => a.far - b.far).slice(0, count);
    // Round the centre as the path goes: its near side from left to right.
    const round = (p) => (Math.atan2(p.y, -p.x) + TAU) % TAU;
    const seats = taken.sort((a, b) => round(a) - round(b)).map(({ x, y }) => ({ x, y }));
    const box = centreBox(g);
    for (const { x, y } of seats) grow(box, boxOf(x, y, seat));
    return { kind: "rows", rings: [], seats, seat, box };
  }
  const grow = (box, more) => {
    box.left = Math.min(box.left, more.left);
    box.right = Math.max(box.right, more.right);
    box.top = Math.min(box.top, more.top);
    box.bottom = Math.max(box.bottom, more.bottom);
  };

  /** Seats everyone again: when someone comes or goes, or the room changes. */
  function reseat() {
    plan = seating(order.length);
    labels?.classList.toggle("close", plan.kind === "rows");
    labels?.classList.toggle("crowded", plan.kind !== "path");
    labels?.style.setProperty("--seat", `${plan.seat.w}px`);
    order.forEach((id, i) => {
      const b = bodies.get(id);
      if (b) b.place = plan.seats[i];
    });
  }

  /* ---------- How large the court is drawn, and where ---------- */

  /** As large as fits every seat in the room, up to its own size, then as the King has made it. */
  const fitted = () => (plan ? scaleOf(plan) : 1);
  /** Where the centre is drawn and how large, with everything in its place: in the middle of the room, as dragged. */
  function wantedAnchor() {
    const k = fitted() * view.zoom;
    const box = plan?.box || { left: 0, right: 0, top: 0, bottom: 0 };
    return {
      x: area.x + area.w / 2 - ((box.left + box.right) / 2) * k + view.x,
      y: area.y + area.h / 2 - ((box.top + box.bottom) / 2) * k + view.y,
      k,
    };
  }
  /** A point of the court on the screen, and back. */
  const onScreen = (p) => ({ x: anchor.x + p.x * anchor.k, y: anchor.y + p.y * anchor.k });
  const inCourt = (p) => ({ x: (p.x - anchor.x) / anchor.k, y: (p.y - anchor.y) / anchor.k });

  /** Keeps some of the court in the room however far it is dragged. */
  function keepInRoom() {
    const k = fitted() * view.zoom;
    const box = plan?.box || { left: 0, right: 0, top: 0, bottom: 0 };
    const slackX = ((box.right - box.left) * k + area.w) / 2 - 60;
    const slackY = ((box.bottom - box.top) * k + area.h) / 2 - 60;
    view.x = Math.max(-slackX, Math.min(slackX, view.x));
    view.y = Math.max(-slackY, Math.min(slackY, view.y));
  }

  /** A point on the path. Its angle grows towards the near side's left, so the near side moves left to right. */
  function onPath(angle, g) {
    const x = g.rx * Math.cos(angle);
    const y = g.ry * Math.sin(angle);
    const c = Math.cos(g.tilt);
    const s = Math.sin(g.tilt);
    return { x: g.x + x * c - y * s, y: g.y + x * s + y * c, depth: Math.sin(angle) };
  }

  /** Where a spark starts or ends, in the court's own size: "mid", "box" (the order box) or a body's id. */
  function whereIs(end) {
    if (end === "box") return inCourt({ x: area.x + area.w / 2, y: area.y + area.h + 30 });
    const b = bodies.get(end);
    return b ? { x: b.cx, y: b.cy } : { x: 0, y: 0 };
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
    // Held for reading, the path stops at once; otherwise it takes up its new speed gently.
    speed += (wantedSpeed() - speed) * ease(held ? 6 : MOTION.orbitEase);
    path -= dt * speed;
    roll += dt * pace * (0.07 + centre.want.heat * 0.3);

    const wanted = wantedAnchor();
    if (!anchor || still) anchor = { ...wanted };
    for (const part of ["x", "y", "k"]) anchor[part] += (wanted[part] - anchor[part]) * ease(6);
    centre.colour = mix(centre.colour, centre.want.colour, ease(MOTION.colourEase));
    centre.heat += (centre.want.heat - centre.heat) * ease(MOTION.colourEase);
    flash *= still ? 0 : Math.exp(-dt * 1.4);
    pulse.k = still ? 0 : Math.max(0, pulse.k - dt / MOTION.pulse);

    const g = shape();
    for (const b of bodies.values()) {
      const look = LOOK[b.state];
      const place = b.place || { ring: 0, angle: b.angle };
      if (place.ring !== undefined) {
        const gap = ((place.angle - b.angle + TAU * 1.5) % TAU) - TAU / 2;
        b.angle += gap * ease(2.4);
      }
      b.shown += ((b.gone ? 0 : 1) - b.shown) * ease(3.4);
      b.spin += dt * pace * look.turn;
      b.colour = mix(b.colour, look.colour, ease(4));
      b.hit *= still ? 0 : Math.exp(-dt * 3.7);
      // On a path, a seat goes round with it; in the rows it stays where it is.
      const p = place.ring !== undefined ? onPath(path + b.angle, plan?.rings[place.ring] || g) : { ...place, depth: 0 };
      const out = 0.35 + 0.65 * b.shown;
      const [x, y] = [p.x * out, p.y * out];
      // Moving from a path to the rows, or back, it glides there; going round, it keeps its seat exactly.
      b.cx = b.cx === undefined || still ? x : b.cx + (x - b.cx) * ease(place.ring !== undefined && b.onPath ? 60 : 4);
      b.cy = b.cy === undefined || still ? y : b.cy + (y - b.cy) * ease(place.ring !== undefined && b.onPath ? 60 : 4);
      b.onPath = place.ring !== undefined && Math.hypot(x - b.cx, y - b.cy) < 2;
      b.depth = p.depth;
      ({ x: b.x, y: b.y } = onScreen({ x: b.cx, y: b.cy }));
      if (b.gone && b.shown < 0.03) bodies.delete(b.id);
    }

    for (let i = sparks.length - 1; i >= 0; i--) {
      const spark = sparks[i];
      spark.k += dt / MOTION.spark;
      if (spark.k < 1) continue;
      if (spark.to === "mid") flash = Math.max(flash, 0.8);
      else if (bodies.has(spark.to)) bodies.get(spark.to).hit = 1;
      sparks.splice(i, 1);
    }
    for (let i = ripples.length - 1; i >= 0; i--) {
      ripples[i].k += dt / MOTION.ripple.seconds;
      if (ripples[i].k >= 1) ripples.splice(i, 1);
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
    if (kind === "breath") {
      // Swells and fades, slowly, while the King is waited on; held still, it rests at half a breath.
      const k = still ? 0.5 : 0.5 + 0.5 * Math.sin(time * MOTION.asks);
      pen.strokeStyle = rgba(colour, alpha * (0.4 + 0.55 * k));
      pen.lineWidth = 1.2 + k;
      return arc(x, y, r * (0.92 + 0.16 * k), 0, TAU);
    }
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
    const base = plan?.kind === "rows" ? 12 : Math.max(13, Math.min(19, g.r * 0.2));
    const size = base * (1 + b.depth * MOTION.depth);
    const alpha = look.alpha * b.shown * (0.82 + 0.18 * b.depth);
    const beat = look.beats && !still ? 0.78 + 0.22 * Math.sin(time * MOTION.beat + b.seed * 3) : 1;
    // The figure the King points at, or whose row in the Orders panel is pointed at, glows brighter.
    const lit = (pointed === b.id ? 0.45 : 0) + b.hit * 0.4;
    if (look.halo) glow(b.cx, b.cy, size * 2.9, b.colour, (look.halo * beat + lit) * b.shown);
    else if (lit > 0.02) glow(b.cx, b.cy, size * 2.9, b.colour, lit * b.shown);
    const spin = still ? 0.5 : b.spin;
    const turn = [0.35, Math.sin(spin * 0.9) * 0.75, b.persona === "sarathi" ? spin * 0.8 : 0];
    drawFigure(FIGURES[b.persona], b.cx, b.cy, size, turn, b.colour, alpha, 1.15);
    if (look.ring) drawRing(look.ring, b.cx, b.cy, size * 1.62, b.colour, alpha);
  }

  function drawCentre(g) {
    const isThinking = centre.want.heat > 0.6;
    const breath = still ? 0 : Math.sin(time * (isThinking ? MOTION.breath.work : MOTION.breath.rest)) * (0.04 + centre.heat * 0.05);
    const turn = [
      0.16 + lean[1] * 0.8 + (still ? 0 : Math.sin(time * 0.31) * 0.1),
      (still ? -0.42 : Math.sin(time * 0.42) * 0.6) + lean[0] * 0.7,
      still ? 0.1 : roll,
    ];
    const colour = mix(centre.colour, pulse.colour, pulse.k * 0.85);
    // The glow reaches further while MANTRI thinks.
    glow(g.x, g.y, g.r * (2.05 + centre.heat * 0.5), colour, 0.13 + centre.heat * 0.42 + breath * 0.5 + flash * 0.2 + pulse.k * 0.3);
    const line = mix(colour, WHITE, centre.heat * 0.2 + flash * 0.3);
    drawFigure(FIGURES.mantri, g.x, g.y, g.r, turn, line, 0.95, Math.max(1.1, g.r * 0.016));
    const core = 0.3 + centre.heat * 0.25 + flash * 0.3 + breath + pulse.k * 0.2;
    glow(g.x, g.y, g.r * 0.62, mix(colour, WHITE, 0.25), core);
    pen.font = `600 ${g.r * 0.5}px "MANTRI Deva"`;
    pen.textAlign = "center";
    pen.textBaseline = "alphabetic";
    pen.fillStyle = rgba(mix(colour, WHITE, 0.86), 1);
    pen.fillText("म", g.x, g.y + g.r * 0.15);
  }

  /** A ring that runs out from the centre past the path, fading, with a few short rays riding on it. */
  function drawRipple(ripple, g) {
    if (ripple.k <= 0) return;
    const out = 1 - (1 - ripple.k) ** 3;
    const from = g.r * 0.75;
    const r = from + (Math.max(g.rx, g.ry) * 1.2 - from) * out;
    const alpha = 0.34 * (1 - ripple.k) ** 1.6;
    pen.lineWidth = 1.1;
    pen.strokeStyle = rgba(ripple.colour, alpha);
    arc(g.x, g.y, r, 0, TAU);
    if (!ripple.rays) return;
    pen.strokeStyle = rgba(mix(ripple.colour, WHITE, 0.5), alpha * 0.8);
    pen.beginPath();
    for (const angle of ripple.rays) {
      const [c, s] = [Math.cos(angle), Math.sin(angle)];
      pen.moveTo(g.x + c * r * 0.93, g.y + s * r * 0.93);
      pen.lineTo(g.x + c * r * 1.02, g.y + s * r * 1.02);
    }
    pen.stroke();
  }

  /** A line from a step that waits to start to a task it waits for: dotted, with a mark where it meets
      the task waited for. Brighter and whole while the King points at either end; red when that task
      will never be merged. */
  function drawLine(line) {
    const a = bodies.get(line.from);
    const b = bodies.get(line.to);
    if (!a || !b) return;
    const dx = b.cx - a.cx;
    const dy = b.cy - a.cy;
    const length = Math.hypot(dx, dy);
    const gap = 26;
    if (length < gap * 2.4) return;
    const [ux, uy] = [dx / length, dy / length];
    const [x1, y1] = [a.cx + ux * gap, a.cy + uy * gap];
    const [x2, y2] = [b.cx - ux * gap, b.cy - uy * gap];
    const isLit = pointed === line.from || pointed === line.to;
    const colour = line.isDropped ? COLOUR.red : COLOUR.cyan;
    const alpha = Math.min(a.shown, b.shown) * (isLit ? 0.95 : 0.5);
    pen.strokeStyle = rgba(colour, alpha);
    pen.lineWidth = isLit ? 1.6 : 1.1;
    pen.lineCap = "round";
    if (!isLit) pen.setLineDash([2, 5]);
    pen.beginPath();
    pen.moveTo(x1, y1);
    pen.lineTo(x2, y2);
    pen.stroke();
    pen.setLineDash([]);
    // Two short strokes where it meets the task waited for.
    const [nx, ny] = [-uy, ux];
    pen.beginPath();
    pen.moveTo(x2 - ux * 7 + nx * 4.5, y2 - uy * 7 + ny * 4.5);
    pen.lineTo(x2, y2);
    pen.lineTo(x2 - ux * 7 - nx * 4.5, y2 - uy * 7 - ny * 4.5);
    pen.stroke();
  }

  /** A bright head with three fading dots behind it. */
  function drawSpark(spark) {
    for (let i = 0; i < 4; i++) {
      const k = spark.k - i * 0.065;
      if (k < 0) return;
      const p = alongSpark(spark, k);
      if (i === 0) {
        glow(p.x, p.y, 15, spark.colour, 0.75);
        disc(p.x, p.y, 2.6, rgba(WHITE, 1));
      } else disc(p.x, p.y, 2.1 - i * 0.4, rgba(mix(spark.colour, WHITE, 0.3), 0.75 - i * 0.2));
    }
  }

  function paint() {
    const g = shape();
    pen.setTransform(scale, 0, 0, scale, 0, 0);
    pen.clearRect(0, 0, width, height);
    // Everything below is drawn in the court's own size, round the centre: the court is placed and sized here.
    const k = scale * anchor.k;
    pen.setTransform(k, 0, 0, k, scale * anchor.x, scale * anchor.y);
    ripples.forEach((ripple) => drawRipple(ripple, g));
    lines.forEach(drawLine);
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
    if (!anchor) return;
    for (const b of bodies.values()) {
      if (!b.label?.isConnected) b.label = labels.querySelector(`[data-body="${CSS.escape(b.id)}"]`);
      if (!b.label) continue;
      b.label.style.transform = `translate(${b.x.toFixed(1)}px,${b.y.toFixed(1)}px) scale(${anchor.k.toFixed(3)})`;
      b.label.style.opacity = b.shown.toFixed(2);
    }
  }

  /* ---------- The clock ---------- */

  function frame(now) {
    request = 0;
    const pictures = PICTURES[mood()];
    if (!pictures) return;
    const gap = now - lastFrame;
    if (gap >= 1000 / pictures - 1.5) {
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
    if (!plan) reseat();
    if (still) {
      step(1);
      step(1);
      paint();
    } else if (!request) {
      lastFrame = performance.now();
      request = requestAnimationFrame(frame);
    }
  }
  document.addEventListener("visibilitychange", () => {
    if (document.hidden) endMoments();
    wake();
  });

  /** True when a moment's motion would be seen: not when hidden, covered or held still. */
  const isShown = () => !!canvas && !still && isSeen();
  /** Ends every spark, ripple and pulse at once. */
  function endMoments() {
    sparks.length = 0;
    ripples.length = 0;
    pulse.k = 0;
    flash = 0;
  }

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
      const tall = h > 660;
      const isMoved = ["x", "y", "w", "h"].some((part) => room[part] !== area[part]) || tall !== isTall;
      area = room;
      isTall = tall;
      if (isMoved) {
        keepInRoom();
        reseat();
      }
      if (w !== width || h !== height || density !== scale) {
        [width, height, scale] = [w, h, density];
        canvas.width = w * density;
        canvas.height = h * density;
        canvas.style.width = w + "px";
        canvas.style.height = h + "px";
      }
      wake();
    },
    /** who: [{id, persona, state}] in order round the path, `state` one of LOOK. centreState: one of CENTRE.
        joins: [{from, to, isDropped}], a line from each step that waits to start to each task it waits for. */
    set(centreState, who, joins = []) {
      lines = joins.map(({ from, to, isDropped }) => ({ from, to, isDropped: !!isDropped }));
      centre.name = centreState;
      centre.want = CENTRE[centreState];
      centre.busy = centreState === "work" || who.some((w) => w.state === "work");
      const isNewCast = who.length !== order.length || who.some((w, i) => w.id !== order[i]);
      order = who.map((w) => w.id);
      if (isNewCast || !plan) reseat();
      who.forEach(({ id, persona, state }, i) => {
        const place = plan.seats[i];
        const known = bodies.get(id);
        if (known) Object.assign(known, { persona, state, place, gone: false });
        else {
          const colour = [...LOOK[state].colour];
          const angle = place.angle ?? (Math.atan2(place.y, place.x) + TAU) % TAU;
          bodies.set(id, { id, persona, state, place, angle, seed: (i / who.length) * TAU, spin: i * 1.3, colour, shown: 0, hit: 0, x: 0, y: 0, depth: 0 });
        }
      });
      for (const b of bodies.values()) {
        if (who.some((w) => w.id === b.id)) continue;
        // Out of sight nobody sees it leave, and nothing would ever clear it away.
        if (isSeen() && !still) b.gone = true;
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
      if (!isShown()) return;
      sparks.push({ from, to, k: 0, colour: isWarm ? COLOUR.warm : COLOUR.cyan });
      wake();
    },
    /** Sends rings out from the centre: the court has been given its work. */
    ripple() {
      if (!isShown()) return;
      const { seconds, rings, gap } = MOTION.ripple;
      for (let i = 0; i < rings; i++) {
        const rays = i ? null : Array.from({ length: 14 }, (_, j) => (j / 14) * TAU + Math.sin(j * 12.9898) * 0.18);
        ripples.push({ k: (-i * gap) / seconds, colour: COLOUR.cyan, rays });
      }
      wake();
    },
    /** The centre burns another colour for a moment and the path slows: "fail" or "stop". */
    pulse(kind) {
      if (!isShown() || !PULSE[kind]) return;
      pulse = { kind, colour: PULSE[kind].colour, k: 1 };
      speed *= PULSE[kind].slows;
      wake();
    },
    hold(isHeld) {
      held = isHeld;
    },
    /** The body the King points at, or null: the lines that meet it are drawn brighter. */
    point(id) {
      if (pointed === id) return;
      pointed = id;
      wake();
    },
    still(isStill) {
      still = isStill;
      endMoments();
      cancelAnimationFrame(request);
      request = 0;
      wake();
    },
    cover(isCovered) {
      if (covered === isCovered) return;
      covered = isCovered;
      // What passed behind a report was not seen, and is not played late when it closes.
      if (covered) endMoments();
      wake();
    },
    /** Draws the court larger (more than 1) or smaller (less than 1), keeping `at` (a point on the screen) where it is. */
    zoomBy(factor, at = null) {
      const before = fitted() * view.zoom;
      view.zoom = Math.max(ZOOM.least, Math.min(ZOOM.most, view.zoom * factor));
      const k = fitted() * view.zoom;
      if (at && anchor) {
        // The point under the pointer stays under it.
        view.x += (at.x - anchor.x) * (1 - k / before);
        view.y += (at.y - anchor.y) * (1 - k / before);
      }
      keepInRoom();
      wake();
    },
    zoomIn() {
      this.zoomBy(ZOOM.step);
    },
    zoomOut() {
      this.zoomBy(1 / ZOOM.step);
    },
    /** Moves the court by (dx, dy) on the screen. */
    panBy(dx, dy) {
      view.x += dx;
      view.y += dy;
      keepInRoom();
      wake();
    },
    /** Back to the court as it came: every seat in the room, in the middle. */
    resetView() {
      view = { zoom: 1, x: 0, y: 0 };
      wake();
    },
    find: (id) => bodies.get(id) || null,
    placeLabels,
    redraw: wake,
    get area() {
      return area;
    },
    /** The path on the screen: its centre, and its sizes as drawn. */
    get shape() {
      const g = shape();
      const at = anchor || wantedAnchor();
      return { ...g, x: at.x, y: at.y, r: g.r * at.k, rx: g.rx * at.k, ry: g.ry * at.k };
    },
    /** How the court is drawn: the rule its seats follow, how large it is drawn, and what the King has done. */
    get view() {
      return { seating: plan?.kind || "path", scale: +(anchor?.k ?? 1).toFixed(3), fits: +fitted().toFixed(3), ...view };
    },
    get isStill() {
      return still;
    },
    /** What the court is showing now, in words and numbers: for the tests, and for anyone checking by hand. */
    get look() {
      const now = mood();
      return {
        mood: now,
        picturesPerSecond: PICTURES[now] || 0,
        centre: centre.name,
        heat: +centre.heat.toFixed(3),
        orbitSpeed: +speed.toFixed(4),
        pulse: pulse.k > 0 ? pulse.kind : null,
        sparks: sparks.map(({ from, to }) => `${from}>${to}`),
        ripples: ripples.length,
        lines: lines.map(({ from, to, isDropped }) => `${from}>${to}${isDropped ? " dropped" : ""}`),
        pointed,
        bodies: [...bodies.values()].map(({ id, persona, state, shown, gone }) => ({ id, persona, state, shown: +shown.toFixed(3), isLeaving: !!gone })),
      };
    },
  };
})();
