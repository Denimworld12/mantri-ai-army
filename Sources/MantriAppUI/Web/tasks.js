"use strict";
/* The Orders panel's list, in groups: what needs the King, what is at work,
   what is waiting and why, and what ended in the last week. Each row carries a
   mark whose shape, not only its colour, says how the order stands, and an
   order that is held says what holds it and since when.

   Everything here is read from `court` (state.js) and `ui` (window.js); the
   court has no word for a wait of its own, so each reason is worked out from
   what it does send: the queue for MANTRI, SARATHI's flags, the accounts'
   rests and sign-ins, and a member waiting to try again. Loaded after
   window.js, so its one action joins the rest. */

/** The groups, in the order they are listed. Ended orders are kept to the last week; the rest are on the Orders page. */
const ORDER_GROUPS = [
  { id: "needs", title: "Needs you" },
  { id: "work", title: "At work" },
  { id: "waiting", title: "Waiting" },
  { id: "done", title: "Done", within: "last 7 days" },
  { id: "dropped", title: "Stopped or failed", within: "last 7 days" },
];
const RECENT_DAYS = 7;

/** Groups the King has folded away, by id. Kept while the window is open. */
const foldedGroups = new Set();

/* ---------- Marks ---------- */

/** One small drawing per state, each a different shape, so a state is never told by colour alone. */
/* access.js has marks of its own for an order's state; these are the panel's groups'. */
const GROUP_MARK_SHAPES = {
  needs: '<path d="M6 .8 11.2 6 6 11.2.8 6Z" fill="currentColor"/>',
  work: '<circle cx="6" cy="6" r="4.6" fill="none" stroke="currentColor" stroke-width="1.4"/><path d="M6 1.4a4.6 4.6 0 0 1 0 9.2Z" fill="currentColor"/>',
  wait: '<circle cx="6" cy="6" r="4.6" fill="none" stroke="currentColor" stroke-width="1.4" stroke-dasharray="2.1 1.5"/>',
  done: '<path d="M1.8 6.4 4.8 9.2 10.2 2.9" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"/>',
  stop: '<rect x="2.2" y="2.2" width="7.6" height="7.6" rx="1.2" fill="currentColor"/>',
  fail: '<path d="M2.6 2.6 9.4 9.4M9.4 2.6 2.6 9.4" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/>',
};
const groupMark = (kind) => `<svg class="mark is-${kind}" data-mark="${kind}" viewBox="0 0 12 12" aria-hidden="true">${GROUP_MARK_SHAPES[kind]}</svg>`;

/* ---------- Why an order waits ---------- */

/** "Next in line", "2nd in line", "23rd in line". */
function inLine(place) {
  if (place === 1) return "Next in line";
  const teen = place % 100 >= 11 && place % 100 <= 13;
  return `${place}${teen ? "th" : { 1: "st", 2: "nd", 3: "rd" }[place % 10] || "th"} in line`;
}
const at = (date) => (isToday(date) ? clock(date) : dayAndClock(date));

/** What stands in the way of a member's tool, when the court cannot take the work on to another tool that has room. */
function toolHold(persona) {
  const id = toolIDOf(persona);
  const tool = toolWithID(id);
  if (!tool) return null;
  if (court.backendChoice.switchesTools && court.backends.some((b) => b.id !== id && b.abilities.canRemoveBuiltInTools && hasRoom(b))) return null;
  const accounts = tool.accounts || [];
  const signedIn = accounts.filter((a) => a.readiness.ready);
  const signedOut = (a) => caseOf(a.readiness) === "notSignedIn";
  // An account still being checked, or not checked yet, is not said to be signed out.
  if (signedOut(tool) || (accounts.length && accounts.every(signedOut))) return { kind: "signIn", tool: tool.displayName };
  if (signedIn.length && signedIn.every(isResting)) {
    return { kind: "allowance", tool: tool.displayName, until: new Date(Math.min(...signedIn.map((a) => toDate(a.coolingUntil)))) };
  }
  return null;
}

/** Why a running order is not simply at work, if it is not: `{kind, words, since?, until?, needsYou?, holds?}`.
    One that needs the King comes first, then one that holds the whole order, then a member's own pause. */
function orderWait(record) {
  const { order } = record;
  if (order.status !== "running") return null;
  const stalls = court.stalls.filter((s) => s.orderID === order.id);
  if (stalls.length) {
    const quietSince = new Date(Math.min(...stalls.map((s) => toDate(s.flaggedAt) - s.quietSeconds * 1000)));
    const words = stalls.length > 1 ? `${stalls.length} sessions have gone quiet` : `${nameOf(stalls[0].persona)} has gone quiet`;
    return { kind: "quiet", words, since: quietSince, needsYou: true };
  }
  const live = record.delegations.filter((t) => t.status === "running");
  // A task waiting on the King's answer to its question or plan (cards.js).
  const asked = live.map((t) => questionOf(t.id)).find(Boolean);
  if (asked) {
    const what = asked.kind === "plan" ? "plan" : "question";
    return { kind: "question", words: `${nameOf(asked.persona)} waits on your answer to its ${what}`, since: toDate(asked.askedAt), needsYou: true };
  }
  // A task the court stopped trying (waits.js).
  const held = court.stuckTasks.find((s) => s.orderID === order.id);
  if (held) {
    const words = isCrashLoop(held) ? `${nameOf(held.persona)} keeps crashing on ${toolName(held.backend)}` : `${nameOf(held.persona)} is held: ${toolName(held.backend)} keeps failing`;
    return { kind: "held", words, since: toDate(held.since), needsYou: !held.triesAgainAt };
  }
  // A step of a plan that waits for work that will never be merged, or for the King to merge it (state.js).
  const parts = record.delegations.filter((t) => t.status === "waiting");
  const stuck = parts.find((t) => droppedWaits(t).length);
  if (stuck) {
    const gone = droppedWaits(stuck);
    return { kind: "dropped", words: `${taskKey(stuck)} waits for ${waitNames(gone)}, which ${gone.length === 1 ? "was" : "were"} not merged`, needsYou: true };
  }
  const forMerge = parts.find((t) => openWaits(t).some((w) => w.standing === "held"));
  if (forMerge) {
    const held = openWaits(forMerge).filter((w) => w.standing === "held");
    return { kind: "mergeFirst", words: `${taskKey(forMerge)} waits for you to merge ${waitNames(held)}`, needsYou: true };
  }
  // A task that stopped for want of a sign-in (waits.js).
  const signing = court.signInWaits.find((w) => w.orderID === order.id);
  if (signing) {
    return { kind: "signIn", words: `${nameOf(signing.persona)} needs a sign-in to ${toolName(signing.backend)}`, since: toDate(signing.since), needsYou: true };
  }
  const personas = [...new Set(live.map((t) => t.persona))];
  for (const persona of personas) {
    const hold = toolHold(persona);
    if (hold?.kind === "signIn") return { kind: "signIn", words: `${nameOf(persona)} needs a sign-in to ${hold.tool}`, needsYou: true };
  }
  if (isWaiting(record)) {
    const freeAt = firstAccountFreeAt();
    if (freeAt) return { kind: "allowance", words: `Waiting for ${toolName(toolIDOf("mantri"))} allowance`, until: freeAt, holds: true };
    const place = court.waitingOrderIDs.indexOf(order.id) + 1;
    return { kind: "queue", words: `${inLine(place)} for MANTRI`, since: toDate(order.createdAt), holds: true };
  }
  for (const persona of personas) {
    const hold = toolHold(persona);
    if (hold?.kind === "allowance") return { kind: "allowance", words: `${nameOf(persona)} is waiting for ${hold.tool} allowance`, until: hold.until };
  }
  const retrying = personas.find((p) => personaState(p).status === "waiting");
  if (retrying) {
    return { kind: "retry", words: `${nameOf(retrying)} is trying again after an error`, since: toDate(personaState(retrying).since) };
  }
  return null;
}

/** Why an order that has ended still needs the King: its report, or its failure, is unread. */
function endedNeed(record) {
  const { order } = record;
  const held = court.waitingMerges.filter((m) => m.orderID === order.id);
  if (held.length) {
    const words = held.some((m) => m.problem) ? "Work could not be merged; review it" : `${plural(held.length, "piece of work waits", "pieces of work wait")} for you to merge`;
    return { kind: "merge", words, since: toDate(held[0].createdAt) };
  }
  const words = order.status === "failed" ? "Ended with an error; read what happened" : "The report is ready to read";
  return { kind: "unread", words, since: toDate(order.endedAt ?? order.createdAt) };
}

/** Where an order is listed. */
function groupOf(record) {
  const { order } = record;
  if (ui.unread.includes(order.id)) return "needs";
  if (order.status !== "running" && court.waitingMerges.some((m) => m.orderID === order.id)) return "needs";
  if (order.status === "running") {
    const wait = orderWait(record);
    return wait?.needsYou ? "needs" : wait?.holds ? "waiting" : "work";
  }
  return order.status === "reported" ? "done" : "dropped";
}

/** The reason under a row, if it has one. */
const reasonOf = (record, group) => (group === "needs" && record.order.status !== "running" ? endedNeed(record) : orderWait(record));

/* ---------- Drawing ---------- */

/** The orders by group, newest first; the waiting in the order they will be heard. Ended orders older than a week are left to the Orders page. */
function groupedOrders() {
  const recent = Date.now() - RECENT_DAYS * 86400000;
  const groups = Object.fromEntries(ORDER_GROUPS.map((g) => [g.id, []]));
  for (const record of [...court.records].reverse()) {
    const group = groupOf(record);
    const ended = toDate(record.order.endedAt ?? record.order.createdAt);
    if ((group === "done" || group === "dropped") && ended < recent) continue;
    groups[group].push(record);
  }
  groups.waiting.reverse();
  return groups;
}

/** What is under way, by group, in words: the panel head's tip and what is read out. */
function ordersSummary(groups) {
  const said = summaryParts(groups).map(([, n, one, many]) => `${n} ${n === 1 ? one : many}`);
  return said.join(" · ") || "Nothing under way";
}
const summaryParts = (groups) =>
  [
    ["needs", groups.needs.length, "needs you", "need you"],
    ["work", groups.work.length, "at work", "at work"],
    ["wait", groups.waiting.length, "waiting", "waiting"],
  ].filter(([, n]) => n);

/** The counts in the panel's head, each beside its group's mark from the rows below, so they fit the head
    in any window. The words are in its tip and read out. */
function ordersSummaryHTML(groups) {
  const words = ordersSummary(groups);
  const counts = summaryParts(groups).map(([kind, n]) => `<span class="count">${groupMark(kind)}${n}</span>`);
  if (!counts.length) return `<span class="mono clip">${words}</span>`;
  return `<span class="mono summary" tabindex="0" role="note" data-key="orders-summary" aria-label="${words}" data-tip="${words}">${counts.join("")}</span>`;
}

function groupedRow(record, group) {
  const { order } = record;
  const state = orderState(record);
  const created = toDate(order.createdAt);
  const given = `Given ${exactTime(created)}`;
  const mark = { needs: "needs", work: "work", waiting: "wait", done: "done", dropped: order.status === "failed" ? "fail" : "stop" }[group];
  const end = order.status === "running" ? running(created) : at(toDate(order.endedAt ?? order.createdAt));
  const wait = reasonOf(record, group);
  const time = !wait ? "" : wait.until ? `until ${at(wait.until)}` : wait.since ? `since ${at(wait.since)}` : "";
  const when = time && ` · <span class="when">${time}</span>`;
  const why = wait ? `<span class="why" data-wait="${wait.kind}">${escape(wait.words)}${when}</span>` : "";
  const row = button(
    "openCard",
    order.id,
    `${groupMark(mark)}<span class="what"><span class="clip">${escape(order.text)}</span>${why}</span><span class="spoken">, ${state.word}, </span><span class="mono">${end}</span><span class="spoken">. ${given}</span>`,
    // Its whole text, when it was given, and how each of its tasks stands are in its summary (record.js).
    { look: `row${why ? " has-why" : ""}`, more: `aria-current="${ui.card === order.id}" aria-describedby="row-facts"` },
  );
  const ways = rowWays(record);
  return ways ? `<div class="order-entry">${row}${ways}</div>` : row;
}

/** Under an order at work: a way into each task's own work (the session view, thread.js), where it can be told
    what to do next or answered; under an order whose work is held, a way to the Merge card. */
function rowWays(record) {
  const { order } = record;
  const chips = [];
  if (order.status === "running") {
    for (const task of record.delegations.filter((t) => t.status === "running")) {
      const who = nameOf(task.persona);
      const asking = questionOf(task.id);
      const look = `task-chip${asking ? " is-asking" : stallOf(task.id) ? " is-quiet" : ""}`;
      chips.push(
        button("openTask", `${order.id}|${task.id}`, `${escape(who)}<span class="key mono">${escape(taskKey(task))}</span><span class="clip">${escape(task.summary)}</span>`, {
          look,
          name: `Open ${who}'s work and talk to it${asking ? ", waiting on your answer" : ""}: ${taskKey(task)}, ${task.summary}`,
          more: 'aria-describedby="row-facts"',
        }),
      );
    }
  }
  for (const merge of court.waitingMerges.filter((m) => m.orderID === order.id)) {
    chips.push(button("openMerge", merge.delegationID, `Review<span class="clip">${escape(merge.summary)}</span>`, { look: "task-chip is-merge", name: `Review the work to merge: ${merge.summary}` }));
  }
  return chips.length ? `<div class="row-ways">${chips.join("")}</div>` : "";
}

/** The panel's list, at most `limit` rows. Under way always shows in full; ended orders fill what room is left. */
function ordersListHTML(groups, limit) {
  drawnWaits = waitsNow();
  let room = Math.max(0, limit - groups.needs.length - groups.work.length - groups.waiting.length);
  let shown = 0;
  const parts = ORDER_GROUPS.map(({ id, title, within }) => {
    let records = groups[id];
    if (id === "done" || id === "dropped") {
      records = records.slice(0, room);
      room -= records.length;
    }
    if (!groups[id].length) return "";
    const isOpen = !foldedGroups.has(id);
    if (isOpen) shown += records.length;
    const head = button(
      "foldGroup",
      id,
      `${ICONS.down}<span>${title}</span><span class="count">${groups[id].length}</span>${within ? `<span class="within">${within}</span>` : ""}`,
      { look: "group-head", name: `${title}, ${groups[id].length}${within ? `, ${within}` : ""}`, more: `aria-expanded="${isOpen}" id="group-${id}"` },
    );
    const rows = isOpen ? records.map((r) => groupedRow(r, id)).join("") : "";
    return `<div class="order-group is-${id}" role="group" aria-labelledby="group-${id}">${head}${rows}</div>`;
  });
  return { html: parts.join(""), shown };
}

Object.assign(ACTIONS, {
  foldGroup(id) {
    if (foldedGroups.has(id)) foldedGroups.delete(id);
    else foldedGroups.add(id);
  },
});

/* A rest ends, and an allowance comes back, by the clock, with no event to say so. */
let drawnWaits = "";
const waitsNow = () => court.records.filter((r) => r.order.status === "running").map((r) => `${r.order.id}:${groupOf(r)}:${orderWait(r)?.kind}`).join();
/** Draws again when the clock alone has moved an order from one group or reason to another. */
function redrawWhenWaitsMove() {
  const now = waitsNow();
  // What was checked is kept, not only what was drawn: with a page open the panel is not drawn, and the window would redraw every tick.
  if (court.isLoaded && now !== drawnWaits) {
    drawnWaits = now;
    draw();
  }
}
setInterval(() => document.hidden || redrawWhenWaitsMove(), 1000);
