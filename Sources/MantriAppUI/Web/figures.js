"use strict";
/* The figures.

   Each one is only points, lines and bright nodes in space, about one unit
   across. The scene turns, lights and colours them, so any figure can be
   swapped by replacing its entry at the end. They are MANTRI's own: the
   minister's seal as a cut jewel in an eight-lobed setting, a palm-leaf book,
   a shield, a chariot wheel and a sealed letter.

   points: [x, y, z]. lines: [point, point, strength]. nodes: [point, size]. */
const FIGURES = (() => {
  const TAU = Math.PI * 2;
  const polar = (r, angle, z = 0) => [r * Math.cos(angle), r * Math.sin(angle), z];
  const eight = [0, 1, 2, 3, 4, 5, 6, 7];

  function sketch() {
    const figure = { points: [], lines: [], nodes: [] };
    return {
      figure,
      point(at, node) {
        const index = figure.points.push(at) - 1;
        if (node) figure.nodes.push([index, node]);
        return index;
      },
      line(a, b, strength = 1) {
        figure.lines.push([a, b, strength]);
      },
      loop(points, strength = 1) {
        points.forEach((p, i) => this.line(p, points[(i + 1) % points.length], strength));
      },
    };
  }

  /** A closed line of eight round lobes, the setting of the seal. Returns the points between the lobes. */
  function lobes(s, r, z, strength, node) {
    const outline = [];
    const half = TAU / 16;
    const radius = r * 0.8 * Math.tan(half) * 1.02;
    const cusps = eight.map((i) => {
      const start = (i / 8) * TAU - TAU / 4;
      const middle = polar(r * 0.8, start + half, z);
      const cusp = s.point(polar((r * 0.8) / Math.cos(half), start, z), node);
      outline.push(cusp);
      for (let k = 1; k < 7; k++) {
        const angle = start + half - TAU * 0.29 + (TAU * 0.58 * k) / 7;
        outline.push(s.point([middle[0] + radius * Math.cos(angle), middle[1] + radius * Math.sin(angle), z]));
      }
      return cusp;
    });
    s.loop(outline, strength);
    return cusps;
  }

  function seal() {
    const s = sketch();
    const front = lobes(s, 1, 0.12, 1, 1.15);
    const back = lobes(s, 0.9, -0.34, 0.55, 0.6);
    front.forEach((p, i) => s.line(p, back[i], 0.5));
    const angle = (i) => (i / 8) * TAU - TAU / 4;
    const star = eight.map((i) => s.point(polar(0.66, angle(i), 0.16), 0.9));
    const table = eight.map((i) => s.point(polar(0.36, angle(i) + TAU / 16, 0.5), 0.75));
    const base = eight.map((i) => s.point(polar(0.34, angle(i) + TAU / 16, -0.55), 0.5));
    for (const i of eight) {
      s.line(star[i], star[(i + 3) % 8], 0.7);
      s.line(star[i], table[i], 0.8);
      s.line(star[i], table[(i + 7) % 8], 0.8);
      s.line(star[i], base[i], 0.3);
    }
    s.loop(table);
    s.loop(base, 0.4);
    return s.figure;
  }

  /** Three long leaves, a little fanned, on one cord. */
  function book() {
    const s = sketch();
    const leaves = [
      { y: -0.46, turn: -0.1 },
      { y: 0, turn: 0.03 },
      { y: 0.46, turn: 0.14 },
    ];
    const holes = leaves.map(({ y, turn }) => {
      const [c, n] = [Math.cos(turn), Math.sin(turn)];
      const at = (x, z, height) => [x * c - z * n, y + height, x * n + z * c];
      const corners = [[-1, -0.3], [1, -0.3], [1, 0.3], [-1, 0.3]];
      const top = corners.map(([x, z]) => s.point(at(x, z, -0.12), 1));
      const under = [-1, 1].map((x) => s.point(at(x, 0.3, 0.12), 0.7));
      s.loop(top);
      s.line(top[3], under[0]);
      s.line(top[2], under[1]);
      s.line(under[0], under[1]);
      return [-0.45, 0.45].map((x) => s.point(at(x, 0, -0.12)));
    });
    for (const i of [0, 1]) {
      s.line(holes[0][i], holes[1][i], 0.8);
      s.line(holes[1][i], holes[2][i], 0.8);
    }
    return s.figure;
  }

  /** A round shield with a boss and four studs. */
  function shield() {
    const s = sketch();
    const rim = [];
    const inner = [];
    for (let i = 0; i < 16; i++) {
      const stud = i % 4 === 2 ? 1 : 0;
      rim.push(s.point(polar(1, (i / 16) * TAU, -0.2), stud));
      if (i % 2 === 0) inner.push(s.point(polar(0.55, (i / 16) * TAU, 0.14), stud));
    }
    s.loop(rim);
    s.loop(inner, 0.7);
    const boss = s.point([0, 0, 0.5], 1.5);
    for (const i of [1, 3, 5, 7]) {
      s.line(inner[i], boss, 0.9);
      s.line(rim[i * 2], inner[i], 0.9);
    }
    return s.figure;
  }

  /** Eight spokes, two rims and a hub. */
  function wheel() {
    const s = sketch();
    const front = [];
    const back = [];
    for (let i = 0; i < 16; i++) {
      front.push(s.point(polar(1, (i / 16) * TAU, 0.14), i % 2 ? 0 : 0.9));
      back.push(s.point(polar(1, (i / 16) * TAU, -0.14)));
    }
    const hub = eight.map((i) => s.point(polar(0.2, (i / 8) * TAU, 0.26)));
    const hubBack = eight.map((i) => s.point(polar(0.2, (i / 8) * TAU, -0.26)));
    s.loop(front);
    s.loop(back, 0.45);
    s.loop(hub, 0.9);
    s.loop(hubBack, 0.4);
    for (const i of eight) {
      s.line(hub[i], front[i * 2], 0.9);
      s.line(front[i * 2], back[i * 2], 0.5);
    }
    return s.figure;
  }

  /** A letter half unrolled between two rods, with its seal hanging below. */
  function letter() {
    const s = sketch();
    const folds = [
      [-0.72, 0.2],
      [-0.3, -0.1],
      [0.2, -0.12],
      [0.62, 0.16],
    ];
    const rows = folds.map(([y, z]) => [s.point([-0.62, y, z]), s.point([0.62, y, z])]);
    for (let i = 1; i < rows.length; i++) {
      s.line(rows[i - 1][0], rows[i][0]);
      s.line(rows[i - 1][1], rows[i][1]);
    }
    s.line(...rows[1], 0.4);
    s.line(...rows[2], 0.4);
    for (const [y, z] of [folds[0], folds[3]]) {
      const near = [-0.95, 0.95].map((x) => s.point([x, y, z], 1));
      const far = [-0.95, 0.95].map((x) => s.point([x, y - 0.16, z + 0.16]));
      s.line(near[0], near[1]);
      s.line(far[0], far[1], 0.6);
      s.line(near[0], far[0], 0.6);
      s.line(near[1], far[1], 0.6);
    }
    const wax = [0, 1, 2, 3, 4, 5].map((i) => {
      const [x, y] = polar(0.2, (i / 6) * TAU);
      return s.point([x, 1 + y, 0.2]);
    });
    s.loop(wax);
    s.line(s.point([0, 0.62, 0.16]), wax[4], 0.8);
    return s.figure;
  }

  return { mantri: seal(), acharya: book(), senapati: shield(), sarathi: wheel(), doot: letter() };
})();
