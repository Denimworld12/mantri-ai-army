"use strict";
/* The allowance of each account: how much of its session and of its week is
   used, when each starts over, and when it would run out at the pace it is
   going. Drawn in three places: the panel at the top right of the court, the
   Accounts page of the settings, and the card that comes up when a member's
   work stops because every account of its tool is spent.

   Each tool reports a session window (five hours on Claude Code and Codex) and
   a week. What it last said is all the court knows: a window whose time to
   start over has passed is shown as started over, with nothing used. */

const allowance = {
  isOpen: true, // the panel on the court shows a line per account, not only its heading
  isOpenedNarrow: false, // the King opened it with no room for it beside the court, which then sits below it
  isShownOpen: false, // as last drawn: open only while the court has room beside it, or the King opened it anyway
  out: null, // {persona, backend, orderID, taskID, summary, orderText}: the card about spent work
};

/* ---------- Reading a window ---------- */

const WINDOW_NAMES = { session: "Session", week: "Week" };

/** A window as it stands at `now`. One that has started over since it was
    reported is moved on by its length, with nothing used; one that has
    started over and has no known length is no longer known. */
function windowNow(window, now = new Date()) {
  if (!window) return null;
  let resetsAt = toDate(window.resetsAt);
  if (!resetsAt || resetsAt > now) return { used: window.used, resetsAt, length: window.length ?? null, isFresh: false };
  if (!window.length) return null;
  const length = window.length * 1000;
  resetsAt = new Date(+resetsAt + Math.ceil((now - resetsAt + 1) / length) * length);
  return { used: 0, resetsAt, length: window.length, isFresh: true };
}

/** When a window is used up at the pace it has gone since it started, if
    that comes before it starts over. Too early in a window to judge, or with
    its start not known, there is none. */
function emptiesAt(window, now = new Date()) {
  if (!window || window.isFresh || !window.resetsAt || !window.length || window.used <= 0) return null;
  if (window.used >= 1) return now;
  const spent = now - (+window.resetsAt - window.length * 1000);
  if (spent < 10 * 60 * 1000) return null;
  const at = new Date(+now + ((1 - window.used) / window.used) * spent);
  return at < window.resetsAt ? at : null;
}

/** How a window is going: spent, going too fast to last until it starts over, or steady. */
function pace(window, account, now = new Date()) {
  if (!window) return "unknown";
  if (window.used >= 1 || (isResting(account) && window.used >= 0.95)) return "out";
  return emptiesAt(window, now) ? "fast" : "steady";
}
const PACE_COLOURS = { out: "red", fast: "warm", steady: "cyan", unknown: "mute" };

/** A stretch of time in a few letters: "45m", "8h 15m", "2d 4h". */
function span(ms) {
  const minutes = Math.max(1, Math.round(ms / 60000));
  if (minutes < 60) return `${minutes}m`;
  const hours = Math.floor(minutes / 60);
  if (hours < 48) return `${hours}h${minutes % 60 ? ` ${minutes % 60}m` : ""}`;
  return `${Math.floor(hours / 24)}d${hours % 24 ? ` ${hours % 24}h` : ""}`;
}
const whenWords = (date) => (isToday(date) ? clock(date) : dayAndClock(date));
const percent = (share) => `${Math.round(share * 100)}%`;

/** One window in words: how much is used, when it starts over, and when it runs out at this pace. */
function windowWords(window, now = new Date()) {
  if (!window) return "Not reported yet";
  const parts = [window.isFresh ? "Started over; nothing used since, as far as is known" : `${percent(window.used)} used`];
  if (window.resetsAt) parts.push(`starts over at ${whenWords(window.resetsAt)} (in ${span(window.resetsAt - now)})`);
  const empty = emptiesAt(window, now);
  if (empty && window.used < 1) parts.push(`runs out in about ${span(empty - now)} at this pace`);
  return parts.join(" · ");
}

/** The two windows of an account at `now`. */
const windowsOf = (account, now = new Date()) => ({ session: windowNow(account.session, now), week: windowNow(account.week, now) });
const hasWindows = (account) => !!(account.session || account.week);

/** A thin bar for one window. Read aloud as a meter, with its words. */
function meter(name, window, account, now = new Date()) {
  const used = window ? Math.round(window.used * 100) : 0;
  const colour = PACE_COLOURS[pace(window, account, now)];
  const words = `${WINDOW_NAMES[name]}: ${windowWords(window, now)}`;
  return `<span class="meter ${colour}" role="meter" aria-label="${escape(WINDOW_NAMES[name])}" aria-valuemin="0" aria-valuemax="100" aria-valuenow="${used}" aria-valuetext="${escape(words)}"><i style="width:${used}%"></i></span>`;
}

/* ---------- The Accounts page of the settings ---------- */

/** Both windows of an account, each with its bar and its words. Empty when the tool never reported them. */
function allowanceRows(account, now = new Date()) {
  if (!account.readiness.ready || !hasWindows(account)) return "";
  const windows = windowsOf(account, now);
  const rows = Object.keys(WINDOW_NAMES).map(
    (name) =>
      `<div class="window-row"><span class="label">${WINDOW_NAMES[name]}</span>${meter(name, windows[name], account, now)}<span class="note">${escape(windowWords(windows[name], now))}</span></div>`,
  );
  const measured = toDate(account.roomMeasuredAt);
  const notes = [
    account.onExtraUsage ? "Going on past its allowance on paid extra use." : "",
    measured ? `Last reported at ${whenWords(measured)}.` : "",
  ].filter(Boolean);
  return `<div class="windows">${rows.join("")}${notes.length ? `<p class="note">${notes.join(" ")}</p>` : ""}</div>`;
}

/* ---------- The panel on the court ---------- */

/** The accounts the panel tells of: every one that is signed in. */
const signedInAccounts = () =>
  court.backends.flatMap((tool) => tool.accounts.filter((a) => a.readiness.ready).map((account) => ({ tool, account })));

/** The one thing to know of an account at a glance, if there is one. */
function accountFact(account, windows, now = new Date()) {
  if (isResting(account)) return { words: `out until ${whenWords(toDate(account.coolingUntil))}`, colour: "red" };
  const soonest = Object.values(windows)
    .map((w) => emptiesAt(w, now))
    .filter(Boolean)
    .sort((a, b) => a - b)[0];
  if (soonest) return { words: `lasts ${span(soonest - now)}`, colour: "warm" };
  if (!hasWindows(account)) {
    return account.room == null ? { words: "not reported yet", colour: "mute" } : { words: `${percent(account.room)} left`, colour: "mute" };
  }
  return null;
}

function allowanceLine({ tool, account }, now) {
  const windows = windowsOf(account, now);
  const fact = accountFact(account, windows, now);
  const said = [
    `${tool.displayName}, ${account.label}`,
    `session ${windowWords(windows.session, now)}`,
    `week ${windowWords(windows.week, now)}`,
    fact && !hasWindows(account) ? fact.words : "",
    isResting(account) ? `At its limit until ${whenWords(toDate(account.coolingUntil))}` : "",
  ].filter(Boolean);
  const cell = (name) =>
    `<td>${hasWindows(account) ? meter(name, windows[name], account, now) : '<span class="meter" aria-hidden="true"></span>'}</td>`;
  return `<tr class="allowance-line" tabindex="0" aria-label="${escape(said.join(". "))}" data-tip="${escape(said.join(". "))}"><th scope="row" class="name">${escape(account.label)}</th>${cell("session")}${cell("week")}<td class="mono ${fact?.colour || ""}">${fact ? escape(fact.words) : ""}</td></tr>`;
}

/** The panel at the top right of the court: one line per signed-in account, under its tool. */
function drawAllowancePanel(now = new Date()) {
  const el = $("#allowance");
  const lines = signedInAccounts();
  el.hidden = !showsCourt() || !!ui.page || !lines.length;
  if (el.hidden) {
    put(el, "");
    return fit();
  }
  // Like the corner panels, it folds to its heading when the court has no room beside it, and opens again by itself
  // when the room comes back. Folded or open, the court keeps clear of it (fit, draw.js).
  const isOpen = allowance.isOpen && (allowance.isOpenedNarrow || hasRoomBesideAllowance());
  allowance.isShownOpen = isOpen;
  const spent = lines.filter(({ account }) => isResting(account)).length;
  const summary = spent ? `<span class="mono red">${plural(spent, "account")} spent</span>` : `<span class="mono">${plural(lines.length, "account")}</span>`;
  const head = button(
    "toggleAllowance",
    "",
    `<span class="caps" id="allowance-title">Allowance</span>${summary}<span class="spacer"></span>${isOpen ? ICONS.up : ICONS.down}`,
    { look: "panel-head", more: `aria-expanded="${isOpen}"` },
  );
  const rows = court.backends
    .filter((tool) => lines.some((l) => l.tool === tool))
    .map(
      (tool) =>
        `<tbody><tr class="tool"><th colspan="4" scope="colgroup">${escape(tool.displayName)}</th></tr>${lines
          .filter((l) => l.tool === tool)
          .map((l) => allowanceLine(l, now))
          .join("")}</tbody>`,
    );
  const columns = '<thead><tr><td></td><th scope="col">Session</th><th scope="col">Week</th><td></td></tr></thead>';
  const body = isOpen ? `<table aria-labelledby="allowance-title">${columns}${rows.join("")}</table>` : "";
  put(el, head + body);
  fit();
}

/* ---------- The card when work stops because the allowance is spent ---------- */

/** Whether every signed-in account of a tool is resting at its limit. */
function isSpent(toolID) {
  const signedIn = (toolWithID(toolID)?.accounts || []).filter((a) => a.readiness.ready);
  return signedIn.length > 0 && signedIn.every(isResting);
}

/** The tool a member's work in an order last ran on: its last recorded use, or the one chosen for it. */
function toolRanOn(record, persona, taskID) {
  const use = (record?.toolUses || []).findLast((u) => u.persona === persona && (u.delegationID ?? null) === (taskID ?? null));
  return use?.backend || toolIDOf(persona);
}

/** A task, or MANTRI's own turn when `task` is null, has failed. If the
    tool it ran on has every signed-in account at its limit, that is why,
    and the King is shown the card. A card about a task is not replaced by
    the order failing after it. */
function workFailed(record, task) {
  if (!record) return;
  const persona = task ? task.persona : "mantri";
  const backend = toolRanOn(record, persona, task?.id);
  if (!isSpent(backend)) return;
  if (!task && allowance.out?.orderID === record.order.id) return;
  allowance.out = { persona, backend, orderID: record.order.id, taskID: task?.id || null, summary: task?.summary || null, orderText: record.order.text };
  // After what was said of the work itself, so it is what is left to be heard.
  const { title, what } = outWords(allowance.out);
  tell(`${title}. ${what}`);
}

/** Other tools the member can go on on now: signed in, with room, and able to run it (the court's own rules). */
function toolsToMoveTo(out) {
  const changesFiles = out.persona === "senapati";
  return court.backends.filter(
    (b) =>
      b.id !== out.backend &&
      hasRoom(b) &&
      (out.persona !== "mantri" || b.abilities.canRemoveBuiltInTools) &&
      (!changesFiles || b.abilities.commandConfinement !== "none"),
  );
}

/** When the spent tool's first account frees up, if it is still spent. */
function freesUpAt(toolID) {
  if (!isSpent(toolID)) return null;
  const times = toolWithID(toolID).accounts.filter((a) => a.readiness.ready).map((a) => +toDate(a.coolingUntil));
  return new Date(Math.min(...times));
}

function outWords(out, now = new Date()) {
  const tool = toolName(out.backend);
  const who = nameOf(out.persona);
  const what = out.taskID
    ? `${who}'s task stopped before it handed its work back: “${out.summary}”`
    : `The order stopped, because ${who} could not go on with it: “${out.orderText}”`;
  const freeAt = freesUpAt(out.backend);
  const when = freeAt
    ? `The first ${tool} account frees up at ${whenWords(freeAt)} (in ${span(freeAt - now)}).`
    : `${tool} has room again. Give the order again to carry on.`;
  return { title: `${tool}'s allowance is spent`, what, when };
}

function drawAllowanceOut(now = new Date()) {
  const el = $("#allowance-out");
  const out = allowance.out;
  const isShown = !!out && showsCourt() && !ui.page && !!recordOf(out.orderID);
  if (!isShown && out && !recordOf(out.orderID)) allowance.out = null;
  el.hidden = !isShown;
  el.inert = !!ui.dialog;
  $("#app").classList.toggle("has-out", isShown);
  if (!isShown) {
    put(el, "");
    $("#app").style.setProperty("--out", "0px");
    return;
  }
  const { title, what, when } = outWords(out, now);
  const who = nameOf(out.persona);
  const moves = toolsToMoveTo(out)
    .map((b) => button("moveToTool", b.id, `Run ${escape(who)} on ${escape(b.displayName)}`, { look: "button small main" }))
    .join("");
  const lookAgain = button("recheckAllowance", "", isChecking() ? "Checking…" : "Look again", {
    look: "button small",
    name: isChecking() ? "Checking the accounts" : `Look again at the ${toolName(out.backend)} accounts`,
    more: isChecking() ? "disabled" : "",
  });
  const open = ui.card === out.orderID ? "" : button("openCard", out.orderID, "Open the order", { look: "button small ghost" });
  put(
    el,
    `<article class="out-card" role="region" aria-labelledby="out-title"><header>${ICONS.warning}<h2 id="out-title">${escape(title)}</h2><span class="spacer"></span>${iconButton("closeAllowanceOut", "", "Close this", "remove")}</header>
    <p>${escape(what)}</p><p class="note">${escape(when)}</p><div class="actions">${moves}${lookAgain}${open}</div></article>`,
  );
  $("#app").style.setProperty("--out", `${el.offsetHeight + 8}px`);
}

/** The buttons of the panel and the card. window.js adds them to its ACTIONS. */
const ALLOWANCE_ACTIONS = {
  toggleAllowance() {
    const isOpening = !allowance.isShownOpen;
    allowance.isOpen = isOpening;
    allowance.isOpenedNarrow = isOpening && !hasRoomBesideAllowance();
  },
  closeAllowanceOut() {
    allowance.out = null;
  },
  recheckAllowance() {
    send({ checkBackendsAgain: {} });
  },
  moveToTool(backend) {
    const { persona } = allowance.out;
    send({ chooseBackend: { persona, backend } });
    allowance.out = null;
    toast(`${nameOf(persona)} now runs on ${toolName(backend)}`);
  },
};

function drawAllowance() {
  const now = new Date();
  drawAllowancePanel(now);
  drawAllowanceOut(now);
}

// Times to start over and to run out move with the clock, with no event to say so.
setInterval(() => {
  if (!court.isLoaded || document.hidden) return;
  drawAllowance();
  if (ui.page === "accounts") drawPage();
}, 15000);
