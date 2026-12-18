"use strict";
/* What the window says when it has nothing to show yet, and when the court or
   the page itself has let it down.

   - An empty court greets the King with a few ways to begin. Each puts the
     start of an order in the box, to be finished there; none gives an order.
   - Until the court first answers, the window says that it is opening the
     court, and once it has waited too long, that the court is not answering,
     with a way to reconnect.
   - When the page stopped and the app loaded it again, the window says so,
     with a way to load it once more.

   The last two are drawn whether or not the court has been heard, in a part
   of the window of their own, so their buttons are handled here and not in
   ACTIONS. This file comes before window.js, so that the app can tell the
   page it was loaded again as soon as the page says it is ready. */

/* ---------- An empty court ---------- */

const STARTERS = [
  { label: "Add a feature", text: "Add a feature that " },
  { label: "Fix a bug", text: "Find and fix the bug where " },
  { label: "Explain the code", text: "Read the code in this folder and explain how it is put together." },
  { label: "Write tests", text: "Write tests for " },
];

/** The line above the order box when nothing is under way. It goes once the King starts to write,
    and while a report waits to be read. */
function greeting() {
  if (ui.draft || ui.unread.length) return "";
  const starters = STARTERS.map(({ label, text }, i) =>
    stateButton("useStarter", i, escape(label), { look: "starter", name: `${label}: puts “${text.trim()}” in the order box` }),
  ).concat(savedStarters());
  return (
    `<div class="greeting"><div class="says first">${emblem("mantri")}<p>The court is assembled. What is your order?</p></div>` +
    `<div class="starters" role="group" aria-label="Ways to begin">${starters.join("")}</div></div>`
  );
}

/* ---------- The court and the page ---------- */

/** How long the window waits for the court before it says that it is opening it, and before it says that the court is not answering. */
const OPENING_SHOWN_AFTER = 1500;
const COURT_PATIENCE = 10000;
const TIMER_SLACK = 50;

const link = {
  /** When the page last asked the court for everything, by `performance.now()`: at its start, or on Reconnect. */
  askedAt: 0,
  /** When the last page stopped, while the King has not put the word of it away. */
  reopenedAt: null,
};

/** Waits again for the court's first answer. The page asks for it at its start, and on Reconnect. */
function waitForTheCourt() {
  link.askedAt = performance.now();
  setTimeout(drawWindowState, OPENING_SHOWN_AFTER + TIMER_SLACK);
  setTimeout(drawWindowState, COURT_PATIENCE + TIMER_SLACK);
}

/** The app loaded this page again because the last one stopped at `at`, in milliseconds since 1970. */
function windowWasReopened(at) {
  link.reopenedAt = new Date(at);
  drawWindowState();
}

function drawWindowState() {
  const el = $("#window-state");
  const parts = [];
  if (link.reopenedAt) parts.push(reopenedNotice(link.reopenedAt));
  // What the Mac is short of: room on a disk, or memory (notify.js).
  parts.push(...machineNotices());
  if (!court.isLoaded) {
    const waited = performance.now() - link.askedAt;
    if (waited >= COURT_PATIENCE) parts.push(silentNotice(new Date(Date.now() - waited)));
    else if (waited >= OPENING_SHOWN_AFTER) parts.push('<p class="opening" role="status">Opening the court…</p>');
  }
  put(el, parts.join(""));
  el.hidden = !parts.length;
  el.inert = !!ui.dialog;
  // The court's own notices go below these.
  $("#app").style.setProperty("--window-state", parts.length ? `${el.offsetHeight + 8}px` : "0px");
}

function silentNotice(since) {
  return (
    `<div class="state-notice red" role="alert">${ICONS.warning}<div><h2>The court is not answering</h2>` +
    `<p>The window asked for the court ${running(since)} ago and has heard nothing back. Orders and records are kept safe; reconnecting asks the court again.</p></div>` +
    `${stateButton("reconnect", "", "Reconnect", { look: "button small main" })}</div>`
  );
}

function reopenedNotice(at) {
  return (
    `<div class="state-notice" role="alert">${ICONS.info}<div><h2>The window was opened again</h2>` +
    `<p>Its page stopped unexpectedly at ${clock(at)}, and the app loaded it again. The court went on with its work. Anything typed in the order box and not given is gone.</p></div>` +
    `${stateButton("reloadWindow", "", "Reload", { look: "button small", name: "Reload the window" })}` +
    `${stateButton("dismissReopened", "", ICONS.remove, { look: "icon-button", name: "Dismiss" })}</div>`
  );
}

/* ---------- Their buttons ---------- */

/** A button of this file: as `button` makes them, but done here rather than through ACTIONS. */
function stateButton(action, value, label, { look = "button", name } = {}) {
  const v = escape(value ?? "");
  const spoken = name ? ` aria-label="${escape(name)}" data-tip="${escape(name)}"` : "";
  return `<button class="${look}" data-state="${action}" data-value="${v}" data-key="${action}:${v}"${spoken}>${label}</button>`;
}

const STATE_ACTIONS = {
  useStarter(index) {
    ui.draft = STARTERS[Number(index)].text;
    draw();
    // The King goes on writing where the starter ends.
    const box = $("#order-text");
    box.focus();
    box.setSelectionRange(box.value.length, box.value.length);
  },
  reconnect() {
    post("reconnect");
    waitForTheCourt();
  },
  reloadWindow() {
    post("reloadWindow");
  },
  dismissReopened() {
    link.reopenedAt = null;
  },
};

document.addEventListener("click", (event) => {
  const pressed = event.target.closest("[data-state]");
  if (!pressed) return;
  STATE_ACTIONS[pressed.dataset.state](pressed.dataset.value);
  drawWindowState();
  // A button that did its work and went away hands the focus on.
  if (!pressed.isConnected && (!document.activeElement || document.activeElement === document.body)) {
    (court.isLoaded ? mainPlace() : $("#order-text"))?.focus({ preventScroll: true });
  }
});

// The greeting goes when the King starts to write, and comes back when the box is empty again.
// Heard on the document, so after window.js has taken what was typed.
document.addEventListener("input", ({ target }) => {
  if (target.id === "order-text" && court.isLoaded) drawTalk();
});

waitForTheCourt();
