"use strict";
/* The last exchange above the order box, and where an order's card came from.

   Above the box, the King's last orders read as a short talk: each order on
   the right in a soft bubble, and MANTRI's word on it on the left, beside its
   mark. An order stays there after it ends, with the first line of MANTRI's
   report or why it ended. Those that have ended rest dim until the pointer or
   the focus comes to them, and the older one dimmer still. MANTRI's line on an
   order that has ended opens, when pressed, to the whole of it: the report or
   why the order ended, under the line, in front of the court.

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
  const picked = byNeed.slice(0, SHOWN_ROUNDS);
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

/** MANTRI's word on one order: {words, colour}. MANTRI's live line is shown only on the order its turn is on;
    another order whose tasks are at work says who has them. */
function answerOf(record) {
  const { order, report } = record;
  if (order.status === "running") {
    if (isWaiting(record)) return { words: "Waiting for MANTRI, who hears one order at a time.", colour: "mute" };
    const { status, detail } = personaState("mantri");
    if (isMantrisTurnOn(order) && status !== "idle" && detail) {
      const isWorking = status === "working";
      return { words: `${detail}${isWorking ? "…" : ""}`, colour: isWorking ? "warm" : "" };
    }
    const atWork = [...new Set(record.delegations.filter((d) => d.status === "running").map((d) => nameOf(d.persona)))];
    if (atWork.length) return { words: `With ${atWork.join(", ")}`, colour: "" };
    return { words: "MANTRI has the order", colour: "" };
  }
  if (order.status === "reported") return { words: (report && firstLine(report.text)) || "MANTRI reported.", colour: "" };
  if (order.status === "failed") return { words: order.failure || "The order failed.", colour: "red" };
  return { words: order.failure || "Stopped by you.", colour: "mute" };
}

/** The whole of MANTRI's word on an ended order, as HTML, when there is more of it than its line; or "". */
function wholeAnswer(record) {
  const { order, report } = record;
  if (order.status === "running") return "";
  if (report) return `<div class="prose">${markdown(report.text)}</div>`;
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

/** One order and MANTRI's word on it. */
function roundRow(record, { isOlder }) {
  const { order } = record;
  const isRunning = order.status === "running";
  const created = toDate(order.createdAt);
  const when = isRunning ? (isWaiting(record) ? "waiting" : running(created)) : isToday(created) ? clock(created) : dayAndClock(created);
  const stop = isRunning ? button("stopOrder", order.id, "Stop order", { look: "text-button", name: `Stop order: ${order.text}` }) : "";
  const answer = answerOf(record);
  const { line, whole } = answerParts(record, answer);
  const looks = ["round", isRunning ? "" : "ended", isOlder ? "older" : "", ui.readsWhole === order.id ? "reads-whole" : ""].filter(Boolean).join(" ");
  return `<div class="${looks}" data-round="${escape(order.id)}"><div class="asked">${stop}<span class="mono mute">${when}</span>${button(
    "openCard",
    order.id,
    escape(order.text),
    // When it was given, to the second, for the keyboard as for the pointer (access.js).
    { look: "bubble clip", name: `${order.text} (your order, given ${exactTime(created)}; open it)`, tip: `${order.text}\ngiven ${exactTime(created)}` },
  )}</div><div class="says answer ${answer.colour}">${emblem("mantri")}${line}</div>${whole}</div>`;
}

const EXCHANGE_ACTIONS = {
  readWhole(orderID) {
    ui.readsWhole = ui.readsWhole === orderID ? null : orderID;
  },
};

/** The rows of the last exchange, after a count of the orders at work not among them; and the orders it shows. */
function exchangeRows() {
  const rounds = lastRounds();
  const hidden = runningRecords().filter((r) => !rounds.includes(r)).length;
  const rows = hidden ? [`<div class="asked">${button("toggleOrders", "", `${hidden} more under way`, { look: "text-button" })}</div>`] : [];
  rounds.forEach((record, i) => rows.push(roundRow(record, { isOlder: i < rounds.length - 1 })));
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
