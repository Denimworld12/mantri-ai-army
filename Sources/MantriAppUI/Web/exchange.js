"use strict";
/* The last exchange above the order box, and where an order's card came from.

   Above the box, the King's last orders read as a short talk: each order on
   the right in a soft bubble, and MANTRI's word on it on the left, beside its
   mark. An order stays there after it ends, with the first line of MANTRI's
   report or why it ended. Those that have ended rest dim until the pointer or
   the focus comes to them, and the older one dimmer still. MANTRI's line on an
   order that has ended opens, when pressed, to the whole of it: the report or
   why the order ended, under the line, in front of the court.

   For a few seconds after it is given, while no court member has work for it,
   the King's newest order can be taken back, or taken back to be changed, its
   words and files going back into the box. Then the way goes, and for a few
   seconds more the line says why.

   Under a card's title, a grey bubble says when the King gave the order, or, for
   a follow-up written on another card, which card that was. */

/** How many of the King's orders are shown above the order box. */
const SHOWN_ROUNDS = 2;

/** The orders shown above the box, oldest first. Those at work come before those that
    have ended: the one MANTRI is on, then the newest. A report waiting to be read has
    its own row above them, so its order is not shown twice. */
function lastRounds() {
  const shown = court.records.filter((r) => !ui.unread.includes(r.order.id));
  const isRunning = (r) => r.order.status === "running";
  const byNeed = [
    ...shown.filter((r) => isRunning(r) && !isWaiting(r)),
    ...shown.filter((r) => isRunning(r) && isWaiting(r)).reverse(),
    ...shown.filter((r) => !isRunning(r)).reverse(),
  ];
  // The question MANTRI's newest word ends on stays in sight, after the order MANTRI is on, until it is
  // answered or a newer order has ended (its card still has it).
  const newest = shown.filter((r) => !isRunning(r)).at(-1);
  if (newest && closingAsk(newest)?.orderID === newest.order.id) byNeed.splice(Math.min(1, byNeed.indexOf(newest)), 0, newest);
  const picked = [...new Set(byNeed)].slice(0, SHOWN_ROUNDS);
  return shown.filter((r) => picked.includes(r));
}

/** The first line of a report, as plain words: no heading, list or quote marks, and a link as its words. */
function firstLine(text) {
  const line = (text || "").split("\n").map((l) => l.trim()).find((l) => l && !/^(```|~~~|---|\*\*\*|\|)/.test(l)) || "";
  return plainText(
    line
      .replace(/^(#{1,6}\s+|>\s*|[-*+]\s+(\[[ xX]\]\s+)?|\d+[.)]\s+)/, "")
      .replace(/!?\[([^\]]*)\]\([^)]*\)/g, "$1")
      .replace(/(^|[^\w*])[*_]([^*_\n]+)[*_](?![\w*])/g, "$1$2"),
  ).trim();
}

/** How many characters of a reply being written the line above the box shows: its newest words. */
const WRITING_SHOWN = 160;

/** The newest words of a reply being written, as plain words on one line: its last line, from its end. */
function newestWords(text) {
  const last = text.split("\n").filter((l) => l.trim()).at(-1) || "";
  const words = firstLine(last) || last.trim();
  return words.length > WRITING_SHOWN ? `…${words.slice(-(WRITING_SHOWN - 1))}` : words;
}

/** MANTRI's word on one order: {words, colour, isWriting}. MANTRI's live line is shown only on the order its turn is on,
    and while MANTRI writes there, its newest words; another order whose tasks are at work says who has them. */
function answerOf(record) {
  const { order, report } = record;
  if (order.status === "running") {
    if (isWaiting(record)) return { words: "Waiting for MANTRI, who hears one order at a time.", colour: "mute" };
    const writing = isMantrisTurnOn(order) && writingOf(order.id);
    if (writing) return { words: newestWords(writing), colour: "warm", isWriting: true };
    const { status, detail } = personaState("mantri");
    if (isMantrisTurnOn(order) && status !== "idle" && detail) {
      const isWorking = status === "working";
      return { words: `${detail}${isWorking ? "…" : ""}`, colour: isWorking ? "warm" : "" };
    }
    const atWork = [...new Set(record.delegations.filter((d) => d.status === "running").map((d) => nameOf(d.persona)))];
    if (atWork.length) return { words: `With ${atWork.join(", ")}`, colour: "" };
    return { words: "MANTRI has the order", colour: "" };
  }
  if (order.status === "reported") {
    // A report that ends on a question is told by its question, which is what waits on the King.
    if (report?.asks) return { words: `Asks: ${report.asks}`, colour: "" };
    return { words: (report && firstLine(report.text)) || "MANTRI reported.", colour: "" };
  }
  if (order.status === "failed") return { words: order.failure || "The order failed.", colour: "red" };
  return { words: order.failure || "Stopped by you.", colour: "mute" };
}

/** The whole of MANTRI's word on an ended order, as HTML, when there is more of it than its line; or "". */
function wholeAnswer(record) {
  const { order, report } = record;
  if (order.status === "running") return "";
  if (report) return proseOrPlain(report.text, { folder: order.workspacePath });
  return order.failure ? `<p>${escape(order.failure)}</p>` : "";
}

/** MANTRI's line on an order, and the whole of it under the line when the King has opened it.
    On an ended order with more to say, the line is a button that opens and folds the whole. */
function answerParts(record, answer) {
  const { order } = record;
  const whole = wholeAnswer(record);
  if (!whole) {
    const line = `<p class="clip" tabindex="0" role="note" data-key="answer:${escape(order.id)}" data-tip="${escape(answer.words)}">${escape(answer.words)}</p>`;
    return { line, whole: "" };
  }
  const isOpen = ui.readsWhole === order.id;
  const line = button("readWhole", order.id, escape(answer.words), {
    look: "clip answer-line",
    name: `MANTRI: ${answer.words}. ${isOpen ? "Fold it away" : "Read the whole of it"}`,
    tip: answer.words,
    more: `aria-expanded="${isOpen}" aria-controls="whole-${escape(order.id)}"`,
  });
  const shown = isOpen
    ? `<div class="whole" id="whole-${escape(order.id)}" role="region" aria-label="MANTRI's whole word on: ${escape(order.text)}" tabindex="0" data-key="whole:${escape(order.id)}" data-scroll="whole">${whole}</div>`
    : "";
  return { line, whole: shown };
}

/** One order and MANTRI's word on it. `asking` is the order shown whose question waits on the King. */
function roundRow(record, { isOlder, asking }) {
  const { order } = record;
  const isRunning = order.status === "running";
  const created = toDate(order.createdAt);
  const when = isRunning ? (isWaiting(record) ? "waiting" : running(created)) : isToday(created) ? clock(created) : dayAndClock(created);
  const stop = isRunning ? button("stopOrder", order.id, "Stop order", { look: "text-button", name: `Stop order: ${order.text}` }) : "";
  const answer = answerOf(record);
  // MANTRI's answer to talk is read here, in full, not on a card; the newest one is not dimmed, and it has
  // nothing more to open. Any other ended order's line opens to the whole of its word (answerParts).
  const isTalkAnswer = !isOlder && order.status === "reported" && !!record.report && isTalk(record);
  const { line, whole } = isTalkAnswer ? { line: "", whole: "" } : answerParts(record, answer);
  const readsWhole = !!whole;
  const looks = ["round", isRunning ? "" : "ended", isOlder ? "older" : "", isTalkAnswer ? "talk" : "", readsWhole ? "reads-whole" : ""]
    .filter(Boolean)
    .join(" ");
  // While MANTRI writes, its line carries the newest words with a caret (a running order has no whole to open).
  const says = ["says", "answer", answer.colour, answer.isWriting ? "writing" : ""].filter(Boolean).join(" ");
  const said = isTalkAnswer
    ? `<div class="says answer talk">${emblem("mantri")}${proseOrPlain(record.report.text, { folder: order.workspacePath, attrs: ` tabindex="0" role="note" data-key="answer:${escape(order.id)}"` })}</div>`
    : `<div class="${says}">${emblem("mantri")}${line}</div>${whole}`;
  // The question MANTRI's newest asking word ends on, with its quick answers, bound to this order's report:
  // after the whole of the word, when the King has opened it.
  const ask = asking === record && closingAsk(record);
  const asks = ask && ask.orderID === order.id ? askingPart(() => closingAskBlock(ask, { inCard: false })) : "";
  return `<div class="${looks}" data-round="${escape(order.id)}"><div class="asked">${stop}<span class="mono mute">${when}</span>${button(
    "openCard",
    order.id,
    escape(order.text),
    // When it was given, to the second, for the keyboard as for the pointer (access.js).
    { look: "bubble clip", name: `${order.text} (your order, given ${exactTime(created)}; open it)`, tip: `${order.text}\ngiven ${exactTime(created)}` },
  )}</div>${takeBackPart(record)}${sentStrip(record, { limit: SENT.SHOWN_ABOVE_BOX, where: "round" })}${said}${asks}</div>`;
}

/* ---------- Taking an order back ---------- */

/** How long after it is given an order may be taken back: `CourtContract.takeBackSeconds`, which the court keeps to. */
const TAKE_BACK_SECONDS = 10;
/** How long after that the line says why it can no longer be. */
const TAKE_BACK_WHY_SECONDS = 10;
/** Orders the King is taking back, by id: true when their words go back into the box to be changed. */
const takingBack = new Map();

/** Whether an order given from the box can be taken back now: {left} seconds; {why} not, for a while
    after the time is up; or null, with nothing to say. An order MANTRI answered at once has ended, and its answer says enough. */
function takeBackState(record) {
  const { order } = record;
  if (order.followUpOf || order.status !== "running") return null;
  const age = (Date.now() - toDate(order.createdAt).getTime()) / 1000;
  if (age > TAKE_BACK_SECONDS + TAKE_BACK_WHY_SECONDS) return null;
  if (record.delegations.length) return { why: "MANTRI has given out work for it" };
  if (age > TAKE_BACK_SECONDS) return { why: `it was given more than ${TAKE_BACK_SECONDS} seconds ago` };
  return { left: Math.max(1, Math.ceil(TAKE_BACK_SECONDS - age)) };
}

/** The line under an order with the way to take it back, or why there is none now; or "". */
function takeBackPart(record) {
  const state = takeBackState(record);
  if (!state) return "";
  const { id, text } = record.order;
  if (state.why) return `<p class="take-back gone mute">Too late to take back: ${escape(state.why)}. Stop it instead.</p>`;
  if (takingBack.has(id)) return '<p class="take-back mute" role="status">Taking it back…</p>';
  // The names stay the same while the seconds go by, so the line is not drawn again under the focus;
  // the seconds are filled in place (tick in words.js), for the eye only.
  const until = toDate(record.order.createdAt).getTime() + TAKE_BACK_SECONDS * 1000;
  const within = `for ${TAKE_BACK_SECONDS} seconds after giving it`;
  return `<p class="take-back">${button("takeBack", id, "Take back", { look: "text-button", name: `Take back your order: ${text} (${within})` })}${button(
    "changeOrder",
    id,
    "Change",
    { look: "text-button", name: `Take back your order to change it in the box: ${text} (${within})` },
  )}<span class="mono mute" aria-hidden="true" data-until="${until}"></span></p>`;
}

/** When the way to take an order back goes while one of its buttons has the focus, what to say of it; else null.
    Asked before the window draws again: the focus then goes to the order box, not to nothing (draw in window.js). */
function takeBackGoneUnderFocus() {
  const el = document.activeElement;
  if (!el?.matches?.("[data-action=takeBack], [data-action=changeOrder]")) return null;
  const record = recordOf(el.dataset.value);
  const state = record && takeBackState(record);
  if (state?.left) return null;
  return state?.why ? `Too late to take back: ${state.why}.` : "The order can no longer be taken back.";
}

/** Whether the line under an order moves with the clock now, or has just stopped: the window draws again each second while it does. */
let takeBackWasShown = false;
function takeBackMoves() {
  const isShown = court.records.some((r) => takeBackState(r));
  const moves = isShown || takeBackWasShown;
  takeBackWasShown = isShown;
  return moves;
}

function takeBack(orderID, isChange) {
  if (!recordOf(orderID) || !takeBackState(recordOf(orderID))?.left) return;
  takingBack.set(orderID, isChange);
  send({ takeBackOrder: { orderID } });
  // Its buttons give way to a line saying it is being taken back: the focus waits in the box.
  $("#order-text").focus();
  tell("Taking your order back.");
}

/** The court let a taken-back order go: to change it, its words and files are back in the box, before anything written since. */
function orderTakenBack(record) {
  const id = record?.order.id;
  if (!takingBack.has(id)) return;
  const isChange = takingBack.get(id);
  takingBack.delete(id);
  const files = takeGivenFiles(id);
  if (!isChange) return toast("Order taken back");
  const { text } = record.order;
  filesBack(files);
  // As one edit of the box's own, which ⌘Z takes back (orderbox.js).
  const box = $("#order-text");
  box.focus();
  putInBox(ui.draft.trim() ? `${text}\n${ui.draft}` : text, text.length);
  tell("Order taken back. Its words are in the box to change.");
}

const EXCHANGE_ACTIONS = {
  readWhole(orderID) {
    ui.readsWhole = ui.readsWhole === orderID ? null : orderID;
  },
  takeBack(orderID) {
    takeBack(orderID, false);
  },
  changeOrder(orderID) {
    takeBack(orderID, true);
  },
};

/** The rows of the last exchange, after a count of the orders at work not among them; and the orders it shows. */
function exchangeRows() {
  const rounds = lastRounds();
  const hidden = runningRecords().filter((r) => !rounds.includes(r)).length;
  const rows = hidden ? [`<div class="asked">${button("toggleOrders", "", `${hidden} more under way`, { look: "text-button" })}</div>`] : [];
  // The newest of them that has ended carries its question, if it ends on one (see lastRounds).
  const ended = rounds.filter((r) => r.order.status !== "running").at(-1);
  const asking = ended && closingAsk(ended)?.orderID === ended.order.id ? ended : null;
  rounds.forEach((record, i) => rows.push(roundRow(record, { isOlder: i < rounds.length - 1, asking })));
  return { rows, rounds };
}

/** The grey bubble under a card's title: when the King gave the order, or which card it was a follow-up on. */
function askedOn(record) {
  const { order } = record;
  const at = `<span class="mono"> · ${clock(toDate(order.createdAt))}</span>`;
  if (!order.followUpOf) return `<p class="asked-on" id="card-asked">Your order${at}</p>`;
  const earlier = recordOf(order.followUpOf);
  const on = earlier
    ? button("openCard", earlier.order.id, escape(earlier.order.text), { look: "link-button clip", name: `A follow-up on: ${earlier.order.text}. Open it` })
    : '<span class="clip">an order since deleted</span>';
  return `<p class="asked-on" id="card-asked"><span class="from">A follow-up on</span> ${on}${at}</p>`;
}
