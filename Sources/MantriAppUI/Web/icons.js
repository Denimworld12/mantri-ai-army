"use strict";
/* Small pictures: plain line icons, and the figures drawn flat. */

const icon = (shapes, weight = 1.35) =>
  `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="${weight}" stroke-linecap="round" ` +
  `stroke-linejoin="round" aria-hidden="true">${shapes}</svg>`;

const ICONS = {
  up: icon('<path d="M4 12.5l6-6 6 6"/>'),
  down: icon('<path d="M4 7.5l6 6 6-6"/>'),
  back: icon('<path d="M12.5 4l-6 6 6 6"/>'),
  next: icon('<path d="M7.5 4l6 6-6 6"/>'),
  grow: icon('<path d="M11.5 3.5h5v5M16.5 3.5l-6 6M8.5 16.5h-5v-5M3.5 16.5l6-6"/>'),
  shrink: icon('<path d="M16.5 8.5h-5v-5M11.5 8.5l5.5-5.5M3.5 11.5h5v5M8.5 11.5l-5.5 5.5"/>'),
  close: icon('<path d="M4 10h12"/>'),
  give: icon('<path d="M10 16V4.5M5 9.5l5-5 5 5"/>', 1.7),
  pause: icon('<path d="M7 4.5v11M13 4.5v11"/>', 1.7),
  play: icon('<path d="M6.5 4.5l9 5.5-9 5.5z"/>'),
  folder: icon('<path d="M2.5 5.5h5l1.5 2h8.5v8.5h-15z"/>'),
  settings: icon('<path d="M3 6h8M15 6h2M3 14h2M9 14h8"/><circle cx="13" cy="6" r="2"/><circle cx="7" cy="14" r="2"/>'),
  warning: icon('<path d="M10 3l7.5 13.5h-15zM10 8.5v3.5M10 14.3v.1"/>'),
  info: icon('<circle cx="10" cy="10" r="7"/><path d="M10 9.3v4M10 6.7v.1"/>'),
  remove: icon('<path d="M5 5l10 10M15 5L5 15"/>', 1.8),
  chest: icon('<path d="M3.5 9h13v7.5h-13zM3.5 9c0-2.8 2.9-4.5 6.5-4.5s6.5 1.7 6.5 4.5M9 11.5h2v2H9z"/>'),
  tray: icon('<path d="M10 3v8M7 8.5l3 3 3-3M3.5 12v4.5h13V12"/>'),
  search: icon('<circle cx="8.5" cy="8.5" r="5"/><path d="M12.2 12.2l4.3 4.3"/>'),
  clock: icon('<circle cx="10" cy="10" r="7"/><path d="M10 6v4l2.5 2"/>'),
  terminal: icon('<path d="M2.5 4h15v12h-15z"/><path d="M5.5 8l2.5 2-2.5 2M10 12.5h4"/>'),
  restart: icon('<path d="M15.5 10a5.5 5.5 0 1 1-1.7-4M14.5 3v3.5H11"/>'),
  tools: icon('<path d="M3.5 16.5l7-7M12 3.5l4.5 4.5M10.5 5l4.5 4.5M13.5 6.5l-3 3"/>'),
  person: icon('<circle cx="10" cy="7" r="3"/><path d="M4 16.5c.8-2.8 3.2-4.3 6-4.3s5.2 1.5 6 4.3"/>'),
  list: icon('<path d="M7.5 5.5h9M7.5 10h9M7.5 14.5h9M3.5 5.5h.5M3.5 10h.5M3.5 14.5h.5"/>'),
  plug: icon('<path d="M7 3v4M13 3v4M5 7h10v2.5a5 5 0 0 1-10 0zM10 14.5V17"/>'),
  keyboard: icon('<rect x="2.5" y="5" width="15" height="10" rx="1.5"/><path d="M5.5 8h.1M8.5 8h.1M11.5 8h.1M14.5 8h.1M5.5 11h.1M14.5 11h.1M8 12h4"/>', 1.5),
  find: icon('<circle cx="8.5" cy="8.5" r="5"/><path d="M12.3 12.3l4.2 4.2"/>'),
  watch: icon('<path d="M2.5 10c1.8-3.4 4.3-5.2 7.5-5.2s5.7 1.8 7.5 5.2c-1.8 3.4-4.3 5.2-7.5 5.2S4.3 13.4 2.5 10z"/><circle cx="10" cy="10" r="2.4"/>'),
  looks: icon('<path d="M3 16l4.5-12 4.5 12M4.8 11.5h5.4"/><circle cx="15" cy="13.5" r="2.5"/>'),
  aside: icon('<path d="M3.5 6h8M3.5 10h5M3.5 14h5M12 9.5l4 3-4 3"/>'),
  sleep: icon('<path d="M13.5 13.8A6 6 0 0 1 7.2 4a6.3 6.3 0 1 0 8.6 8.2 6 6 0 0 1-2.3 1.6z"/><path d="M13 3.5h3l-3 3h3"/>'),
};

/** One of the FIGURES, held still and drawn as a small picture. */
function emblem(persona, weight = 0.075) {
  const figure = FIGURES[persona];
  const [cy, sy] = [Math.cos(-0.45), Math.sin(-0.45)];
  const [cx, sx] = [Math.cos(0.3), Math.sin(0.3)];
  const flat = figure.points.map(([x, y, z]) => {
    const depth = z * cy - x * sy;
    return `${(x * cy + z * sy).toFixed(2)} ${(y * cx - depth * sx).toFixed(2)}`;
  });
  const strong = figure.lines.filter(([, , strength]) => strength >= 0.7);
  const path = strong.map(([a, b]) => `M${flat[a]}L${flat[b]}`).join("");
  return (
    `<svg viewBox="-1.25 -1.25 2.5 2.5" fill="none" stroke="currentColor" stroke-width="${weight}" ` +
    `stroke-linecap="round" aria-hidden="true"><path d="${path}"/></svg>`
  );
}
