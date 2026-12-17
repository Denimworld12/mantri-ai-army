"use strict";
/* What waits on the King, and the cards it is answered on.

   A court member can put a question (with options) or a plan to the King in
   the middle of its task, and its session waits for the answer while every
   other task goes on. The question is shown as a Decision card at the top of
   its order's card: option tiles with the member's Recommended and Default
   marked, "Something else" for an answer in the King's own words, a counter
   of what is picked, and for a plan Approve, Critique and Abandon. The answer
   goes straight back into that task's session (answerQuestion).

   Everything waiting on the King makes one stack, the "Waiting on you" list:
   Decisions, Attention (a task gone quiet, an order that failed) and Notes
   (a report not yet read). The card in front shows where it is in the stack
   ("‹ 1 / 3 ›") and how many came since the King last looked ("2 NEW").
   Something put aside leaves the stack until it changes. */

/* ---------- Questions ---------- */

/** Every question waiting on the King, oldest first. */
const openQuestions = () =>
  court.records.flatMap((r) => r.questions || []).filter((q) => q.status === "open").sort((a, b) => a.askedAt - b.askedAt);
/** The question task `taskID` waits on, if it waits on one. */
const questionOf = (taskID) => openQuestions().find((q) => q.delegationID === taskID) || null;
const shownOrder = (item) => {
  const order = item.options.map((_, o) => o);
  const top = item.options.findIndex((o) => o.isRecommended);
  return top > 0 ? [top, ...order.filter((o) => o !== top)] : order;
};
const defaultOf = (item) => item.options.findIndex((o) => o.isDefault);
const kindWord = (q) => (q.kind === "plan" ? "Plan" : "Decision");

/** What the King has chosen so far on a question's card, kept while the card is put aside.
    `picks` holds an option's index, "other", or null for each question; `touched` says which
    the King chose, as against the member's default. */
function draftOf(q) {
  if (!ui.answers[q.id]) {
    ui.answers[q.id] = {
      picks: q.items.map((item) => (defaultOf(item) >= 0 ? defaultOf(item) : null)),
      others: q.items.map(() => ""),
      touched: q.items.map(() => false),
      active: 0,
    };
  }
  return ui.answers[q.id];
}

/** "2 of 3 picked · 1 default · 1 changed" */
function pickedWords(q) {
  const d = draftOf(q);
  const picked = d.picks.filter((p) => p != null).length;
  const defaults = d.picks.filter((p, i) => p != null && p === defaultOf(q.items[i])).length;
  const changed = picked - defaults;
  return `${picked} of ${q.items.length} picked · ${plural(defaults, "default")} · ${changed} changed`;
}

/** The answer as the court takes it, or the reason it cannot be sent yet. */
function choicesOf(q) {
  const d = draftOf(q);
  const choices = [];
  for (const [i, pick] of d.picks.entries()) {
    if (pick === "other") {
      const words = d.others[i].trim();
      if (!words) return { reason: `Write your own answer to question ${i + 1}, or choose one of its options.` };
      choices.push({ other: words });
    } else if (pick != null) choices.push({ option: pick });
    else return { reason: `Question ${i + 1} has no answer yet.` };
  }
  return { choices };
}

/** The answer in one line, as the thread shows it. The same words as CourtCore.answerLine. */
function answerLine(q) {
  const answer = q.answer || {};
  if (q.kind === "plan") {
    const note = answer.note ? `. ${answer.note}` : "";
    if (answer.verdict === "critique") return `Critiqued the plan: ${answer.note || ""}`;
    return `${answer.verdict === "abandon" ? "Abandoned" : "Approved"} the plan${note}`;
  }
  const picks = q.items.map((item, i) => {
    const c = (answer.choices || [])[i] || {};
    return c.option != null && item.options[c.option] ? `“${item.options[c.option].label}”` : `“${c.other || ""}” (your own words)`;
  });
  return `Chose ${picks.join(", ")}${answer.note ? `. ${answer.note}` : ""}`;
}

function deliverAnswer(q, answer) {
  ui.sentAnswers[q.id] = answer.note ?? "";
  ui.answerError = null;
  send({ answerQuestion: { questionID: q.id, choices: answer.choices || [], ...(answer.verdict ? { verdict: answer.verdict } : {}), ...(answer.note ? { note: answer.note } : {}) } });
  tell(`Sent to ${nameOf(q.persona)}.`);
}

/** Sends a choice card's answer as it stands. */
function sendChoices(q, note = null) {
  if (ui.sentAnswers[q.id] !== undefined) return;
  const { choices, reason } = choicesOf(q);
  if (reason) {
    ui.answerError = { questionID: q.id, reason };
    tell(reason);
    return;
  }
  deliverAnswer(q, { choices, note });
}

/** Approves, critiques or abandons a plan. A critique takes its words from the reply box. */
function judgePlan(q, verdict) {
  if (ui.sentAnswers[q.id] !== undefined) return;
  const key = `answer:${q.id}`;
  const note = (ui.replies[key] || "").trim();
  if (verdict === "critique" && !note) {
    ui.answerError = { questionID: q.id, reason: "Say in the box below what should change, then critique." };
    tell(ui.answerError.reason);
    setTimeout(() => $("#reply-text")?.focus(), 0);
    return;
  }
  if (verdict === "critique") ui.replies[key] = "";
  deliverAnswer(q, { verdict, note: verdict === "critique" ? note : null });
}

/** What the King wrote in the reply box, as an answer: for a plan, its critique; for a choice
    card, the answer in the King's own words to every question the King has not chosen for,
    or a note with the answer when every one is chosen. */
function answerFromReply(q, text) {
  if (q.kind === "plan") {
    ui.replies[`answer:${q.id}`] = text;
    judgePlan(q, "critique");
    return;
  }
  const d = draftOf(q);
  let isWords = false;
  d.picks.forEach((pick, i) => {
    if (d.touched[i] && pick !== "other") return;
    if (pick === "other" && d.others[i].trim()) return;
    d.picks[i] = "other";
    d.others[i] = text;
    isWords = true;
  });
  sendChoices(q, isWords ? null : text);
}

/** A question changed: it was asked, answered or withdrawn. */
function questionChanged(q, wasOpen) {
  if (q.status !== "open") {
    const said = ui.sentAnswers[q.id];
    delete ui.answers[q.id];
    delete ui.sentAnswers[q.id];
    if (ui.answerError?.questionID === q.id) ui.answerError = null;
    if (q.status === "answered" && said !== undefined) toast(`${nameOf(q.persona)} has your answer`);
    if (q.status === "withdrawn") tell(`${nameOf(q.persona)}'s question was withdrawn: ${q.withdrawnBecause || ""}`);
    return;
  }
  if (wasOpen) return;
  fly(q.delegationID, "mid");
  tell(`${nameOf(q.persona)} ${q.kind === "plan" ? "proposes a plan" : "asks you"}: ${q.title}`);
  // Opened in front, unless the King is in the middle of something; then it waits in the list.
  const isBusy = ui.card || ui.draft || ui.page || ui.dialog || ui.member;
  if (!isBusy) Object.assign(ui, { card: q.orderID, cardOpener: null, cardTask: null });
}

/** The court would not take an answer: the words go back where they were written. */
function answerRefused({ questionID, reason }) {
  const said = ui.sentAnswers[questionID];
  delete ui.sentAnswers[questionID];
  if (said) {
    const key = `answer:${questionID}`;
    ui.replies[key] = ui.replies[key] ? `${said}\n${ui.replies[key]}` : said;
  }
  ui.answerError = { questionID, reason };
  if (!openQuestions().some((q) => q.id === questionID && q.orderID === ui.card)) addNotice(reason);
  tell(reason);
}

/* ---------- What waits on the King ---------- */

/** Everything waiting on the King, in the order the stack goes: decisions, then what needs
    attention, then reports not yet read; each oldest first. Each has a `key` that stays while
    it waits and a `stamp` that changes when it does, which brings it back if it was put aside. */
function waitingItems() {
  const decisions = openQuestions().map((q) => ({
    key: `task:${q.delegationID}`,
    stamp: q.id,
    kind: "decision",
    orderID: q.orderID,
    taskID: q.delegationID,
    persona: q.persona,
    title: q.title,
    pill: kindWord(q),
    at: toDate(q.askedAt),
  }));
  const attention = court.stalls
    .filter((s) => recordOf(s.orderID))
    .map((s) => ({
      key: `stall:${s.delegationID || s.orderID}`,
      stamp: String(s.flaggedAt),
      kind: "attention",
      orderID: s.orderID,
      taskID: s.delegationID || null,
      persona: s.persona,
      title: stallWords([s]),
      pill: "Attention",
      at: toDate(s.flaggedAt),
    }));
  const reports = ui.unread
    .map(recordOf)
    .filter(Boolean)
    .map((r) => {
      const hasFailed = r.order.status === "failed";
      const asks = !hasFailed && !!closingAsk(r);
      return {
        key: `order:${r.order.id}`,
        stamp: `${r.order.status}:${r.report?.id || ""}`,
        kind: hasFailed ? "attention" : "note",
        orderID: r.order.id,
        taskID: null,
        persona: "mantri",
        title: r.order.text,
        pill: hasFailed ? "Attention" : asks ? "Asks you" : "Note",
        at: toDate(r.order.endedAt) || toDate(r.order.createdAt),
      };
    });
  return [...decisions, ...attention.concat(reports.filter((i) => i.kind === "attention")), ...reports.filter((i) => i.kind === "note")];
}

const isAside = (item) => ui.aside[item.key] === item.stamp;
const isSeen = (item) => ui.seen[item.key] === item.stamp;
/** The stack: what waits on the King and was not put aside. */
const stack = () => waitingItems().filter((i) => !isAside(i));

/** Where the card in front is in the stack, or -1 when it is not in it. */
function frontIndex(items) {
  if (!ui.card) return -1;
  const view = (i) => i.orderID === ui.card || isInThreadOf(ui.card, i.orderID);
  const front = items.findIndex((i) => i.key === ui.front && view(i));
  return front >= 0 ? front : items.findIndex(view);
}

/** What the open card shows is seen. */
function markSeen() {
  if (!ui.card) return;
  for (const item of waitingItems()) if (item.orderID === ui.card || isInThreadOf(ui.card, item.orderID)) ui.seen[item.key] = item.stamp;
}

/** Whether other work of the item's order goes on meanwhile. */
function othersWork(item) {
  const record = recordOf(item.orderID);
  return !!record && record.order.status === "running" && record.delegations.some((t) => t.status === "running" && t.id !== item.taskID && !questionOf(t.id));
}

/** One row of the list: unread or working mark, kind, who, what, its key and its time. */
function waitingRow(item, index) {
  const mark = !isSeen(item) ? dot("cyan unread") : othersWork(item) ? dot("warm working") : dot("mute");
  const key = index < 4 && !ui.card && !ui.page ? `<kbd>⌘${index + 1}</kbd>` : "";
  const state = !isSeen(item) ? "new" : othersWork(item) ? "the rest of its order is at work" : "seen";
  return button(
    "openWaiting",
    item.key,
    `${mark}<span class="kind for-${item.kind}">${item.pill}</span> <b>${escape(nameOf(item.persona))}</b> <span class="clip">${escape(item.title)}</span><span class="spacer"></span> ${key} <time class="mono">${clock(item.at)}</time>`,
    { look: `wait-row is-${item.kind}`, name: `${item.pill}, ${state}: ${nameOf(item.persona)}, ${item.title}. Open it` },
  );
}

/** The "Waiting on you" list: decisions and what needs attention, and the fold of what was put aside.
    Reports not yet read keep their own rows (unreadRow); a stall is told of by MANTRI's line, except over a card. */
function waitingList({ isCovered }) {
  const items = stack();
  const shown = items.filter((i) => i.kind === "decision" || (isCovered && i.kind === "attention" && i.key.startsWith("stall:")));
  const front = frontIndex(items);
  const rows = shown.filter((i) => items.indexOf(i) !== front);
  const aside = waitingItems().filter(isAside);
  if (!rows.length && !aside.length) return "";
  const fresh = items.filter((i, n) => n !== front && !isSeen(i)).length;
  const head = `<div class="wait-head"><span class="caps">Waiting on you</span> <span class="mono mute">${items.length}</span> ${
    fresh ? button("showNew", "", `${fresh} NEW`, { look: "new-pill", name: `${fresh} new. Open the first` }) : ""
  }<span class="spacer"></span>${aside.length ? button("toggleAside", "", `${aside.length} put aside`, { look: "text-button", more: `aria-expanded="${!!ui.showsAside}"` }) : ""}</div>`;
  const asideRows = ui.showsAside
    ? aside.map(
        (i) =>
          `<div class="aside-row"><span class="kind for-${i.kind}">${i.pill}</span> <span class="clip">${escape(i.title)}</span>${button("bringBack", i.key, "Bring back", { look: "text-button", name: `Bring back: ${i.title}` })}</div>`,
      )
    : [];
  return `<div class="waiting" role="group" aria-label="Waiting on you">${head}${rows.map((i) => waitingRow(i, items.indexOf(i))).join("")}${asideRows.join("")}</div>`;
}

/** The kind of the open card, the pager through the stack and the "N NEW" pill, for its head. */
function cardStackParts(record) {
  const items = stack();
  const front = frontIndex(items);
  const asks = threadQuestions(record).length;
  const kind = asks
    ? `<span class="kind for-decision">${kindWord(threadQuestions(record)[0])}</span>`
    : court.stalls.some((s) => s.orderID === record.order.id) || record.order.status === "failed"
      ? '<span class="kind for-attention">Attention</span>'
      : closingAsk(record)
        ? '<span class="kind for-decision">Asks you</span>'
        : record.report
          ? '<span class="kind for-note">Note</span>'
          : "";
  const fresh = items.filter((i, n) => n !== front && !isSeen(i)).length;
  const pill = fresh ? button("showNew", "", `${fresh} NEW`, { look: "new-pill", name: `${fresh} new. Open the first` }) : "";
  let pager = "";
  if (front >= 0 && items.length > 1) {
    pager = `<span class="pager">${iconButton("pageCards", "-1", "Previous card (⇧⌘[)", "back")}<span class="mono">${front + 1} / ${items.length}</span>${iconButton("pageCards", "1", "Next card (⇧⌘])", "next")}</span>`;
  } else if (front < 0 && items.length) {
    pager = button("openWaiting", items[0].key, `${items.length} waiting`, { look: "text-button", name: `${plural(items.length, "card")} waiting on you. Open the first` });
  }
  return { kind, pager: pager + pill, isStacked: items.length > 1 && front >= 0 };
}

/* ---------- The decision card ---------- */

/** The open questions shown on an order's card: its own and those of the orders that follow it up. */
const threadQuestions = (record) =>
  [record, ...followUpsOf(record.order.id)].flatMap((r) => r.questions || []).filter((q) => q.status === "open").sort((a, b) => a.askedAt - b.askedAt);

/** The question the card's keys act on: the open task's, or the one the King last worked on, or the oldest. */
function activeQuestion(record) {
  const asks = threadQuestions(record);
  if (ui.cardTask) return asks.find((q) => q.delegationID === ui.cardTask) || null;
  return asks.find((q) => q.id === ui.activeQuestion) || asks[0] || null;
}

/** The decision cards at the top of an order's card, or of the open task's work. */
function askCards(record, task) {
  const asks = threadQuestions(record).filter((q) => !task || q.delegationID === task.id);
  return asks.map((q) => (q.kind === "plan" ? planCard(q, asks.length > 1) : choiceCard(q, asks.length > 1))).join("");
}

function askTop(q) {
  const verb = q.kind === "plan" ? "proposes a plan" : "asks you";
  return `<div class="decision-top"><span class="kind for-decision">${kindWord(q)}</span> <span class="emblem cyan">${emblem(q.persona, 0.1)}</span><b>${escape(nameOf(q.persona))}</b> <span class="mute">${verb}</span><span class="spacer"></span> <span class="mono mute">${clock(toDate(q.askedAt))}</span></div>
  <h3 id="ask-${escape(q.id)}">${escape(q.title)}</h3>${q.context ? `<div class="prose context">${markdown(q.context)}</div>` : ""}`;
}

function askError(q) {
  return ui.answerError?.questionID === q.id ? `<p class="red" role="alert">${escape(ui.answerError.reason)}</p>` : "";
}

function choiceCard(q, isOneOfMany) {
  const d = draftOf(q);
  const isActive = activeQuestionID() === q.id;
  const isSent = ui.sentAnswers[q.id] !== undefined;
  const items = q.items
    .map((item, i) => {
      const isItemActive = isActive && d.active === i;
      const tiles = shownOrder(item).map((o, position) => {
        const option = item.options[o];
        const isPicked = d.picks[i] === o;
        const tags =
          [option.isRecommended ? '<span class="tag recommended">Recommended</span>' : "", option.isDefault ? '<span class="tag">Default</span>' : ""].filter(Boolean).join(" ");
        const key = isItemActive && position < 4 ? `<kbd>⌘${position + 1}</kbd>` : "";
        return button(
          "pickOption",
          `${q.id}|${i}|${o}`,
          `<span class="tile-top"><b>${escape(option.label)}</b> ${key}</span>${tags ? ` <span class="tags">${tags}</span>` : ""}${option.detail ? ` <span class="tile-detail">${escape(option.detail)}</span>` : ""}`,
          {
            look: `tile${isPicked ? " picked" : ""}${option.isRecommended ? " recommended" : ""}`,
            name: `${option.label}${option.isRecommended ? ", recommended" : ""}${option.isDefault ? ", default" : ""}${option.detail ? `: ${option.detail}` : ""}`,
            more: `role="radio" aria-checked="${isPicked}"${isSent ? " disabled" : ""}`,
          },
        );
      });
      const isOther = d.picks[i] === "other";
      tiles.push(
        button("pickOther", `${q.id}|${i}`, `<span class="tile-top"><b>Something else…</b></span> <span class="tile-detail">Answer in your own words</span>`, {
          look: `tile other${isOther ? " picked" : ""}`,
          name: "Something else: answer in your own words",
          more: `role="radio" aria-checked="${isOther}"${isSent ? " disabled" : ""}`,
        }),
      );
      const other = isOther
        ? `<input class="other-text" type="text" data-key="other:${escape(q.id)}:${i}" data-other="${escape(q.id)}|${i}" aria-label="Your own answer to: ${escape(item.prompt)}" placeholder="Your own answer"${isSent ? " disabled" : ""}>`
        : "";
      const table = item.tradeoff ? tradeoffTable(q, i, item.tradeoff) : "";
      const number = q.items.length > 1 ? `<span class="mono mute">${i + 1}/${q.items.length}</span> ` : "";
      return `<li class="ask-item${isItemActive ? " active" : ""}"><p class="prompt" id="prompt-${escape(q.id)}-${i}">${number}${escape(item.prompt)}</p><div class="tiles" role="radiogroup" aria-labelledby="prompt-${escape(q.id)}-${i}">${tiles.join("")}</div>${other}${table}</li>`;
    })
    .join("");
  const send = button("sendAnswer", q.id, isSent ? "Sending…" : `Send answer${isActive ? " <kbd>⌘⏎</kbd>" : ""}`, {
    look: "button main",
    name: `Send your answer to ${nameOf(q.persona)}`,
    more: isSent ? "disabled" : "",
  });
  const aside = button("putAside", `task:${q.delegationID}`, `Put aside${isActive ? " <kbd>⇧⌘M</kbd>" : ""}`, { look: "button ghost", name: "Put aside: it comes back if it changes" });
  return `<section class="decision${isActive && isOneOfMany ? " active" : ""}" data-question="${escape(q.id)}" aria-labelledby="ask-${escape(q.id)}">${askTop(q)}<ol class="ask-items">${items}</ol>${askError(q)}
  <footer class="decision-foot"><span class="mono mute count">${pickedWords(q)}</span><span class="spacer"></span>${aside}${send}</footer></section>`;
}

function tradeoffTable(q, i, { columns, rows }) {
  const id = `tradeoff:${q.id}:${i}`;
  const head = columns.map((c) => `<th scope="col">${escape(c)}</th>`).join("");
  const body = rows.map((row) => `<tr>${row.map((cell, n) => (n === 0 ? `<th scope="row">${escape(cell)}</th>` : `<td>${escape(cell)}</td>`)).join("")}</tr>`).join("");
  return `<details class="tradeoff" data-opens="${escape(id)}" ${ui.opened[id] ? "open" : ""}><summary data-key="${escape(id)}">The trade-offs</summary><table>${columns.length ? `<thead><tr>${head}</tr></thead>` : ""}<tbody>${body}</tbody></table></details>`;
}

function planCard(q, isOneOfMany) {
  const isActive = activeQuestionID() === q.id;
  const isSent = ui.sentAnswers[q.id] !== undefined;
  const k = (n) => (isActive ? ` <kbd>⌘${n}</kbd>` : "");
  const steps = q.steps.map((s) => `<li><b>${escape(s.title)}</b>${s.detail ? `<p class="note">${escape(s.detail)}</p>` : ""}</li>`).join("");
  const off = isSent ? "disabled" : "";
  const buttons =
    button("judgePlan", `${q.id}|abandon`, `Abandon${k(3)}`, { look: "button bad", name: "Abandon the plan", more: off }) +
    button("putAside", `task:${q.delegationID}`, `Save and defer${k(4)}`, { look: "button ghost", name: "Save and defer: put the plan aside until it changes" }) +
    button("judgePlan", `${q.id}|critique`, `Critique${k(2)}`, { name: "Critique: send what is written in the box below", more: off }) +
    button("judgePlan", `${q.id}|approve`, isSent ? "Sending…" : `Approve and carry out${k(1)}`, { look: "button main", name: "Approve the plan and carry it out", more: off });
  return `<section class="decision plan${isActive && isOneOfMany ? " active" : ""}" data-question="${escape(q.id)}" aria-labelledby="ask-${escape(q.id)}">${askTop(q)}<ol class="plan-steps">${steps}</ol>
  <p class="note">To critique it, write what should change in the box below the thread.</p>${askError(q)}
  <footer class="decision-foot"><span class="mono mute count">${plural(q.steps.length, "step")}</span><span class="spacer"></span>${buttons}</footer></section>`;
}

const activeQuestionID = () => {
  const record = recordOf(ui.card);
  return record ? activeQuestion(record)?.id : null;
};

/** After the card is drawn: what is typed in its own-words boxes stays as the King left it. */
function fillAskInputs() {
  for (const input of document.querySelectorAll("#card-room [data-other]")) {
    const [id, i] = input.dataset.other.split("|");
    const words = ui.answers[id]?.others[Number(i)] ?? "";
    if (input.value !== words) input.value = words;
  }
}

/* ---------- What MANTRI's report asks ---------- */

/** The question a thread waits on: the one its newest report ends on (Report.asks), while that
    order has ended with nothing said after it. Bound to that report, and to no other. */
function closingAsk(record) {
  const latest = [record, ...followUpsOf(record.order.id)].at(-1);
  const { order, report } = latest;
  if (!report?.asks || order.status !== "reported" || report.orderID !== order.id) return null;
  return { orderID: order.id, reportID: report.id, words: report.asks, isYesNo: report.asksYesNo === true };
}

/** MANTRI's question with quick answers, bound to the very order that asked. Go ahead and No only for a
    question a yes or no answers (Report.asksYesNo); Type a reply for every question, and alone for one that
    asks to choose or to name something. `inCard` says whether the card's own box takes a typed reply. */
function closingAskBlock(ask, { inCard }) {
  const value = `${ask.orderID}|${ask.reportID}`;
  const sent = ui.askSent[ask.orderID];
  const off = sent ? "disabled" : "";
  const type = button("answerAsk", `${value}|type`, "Type a reply", {
    look: ask.isYesNo ? "button small ghost" : "button small main",
    name: inCard ? "Type a reply to MANTRI in the box below" : "Type a reply to MANTRI in the order box",
  });
  if (!ask.isYesNo) {
    return `<section class="ask closing" aria-label="MANTRI asks you" data-key="closing:${escape(ask.reportID)}" data-report="${escape(ask.reportID)}">
    <div class="ask-top">${emblem("mantri", 0.08)}<b>MANTRI</b> <span class="note">asks you</span></div>
    <p class="ask-what">${escape(ask.words)}</p>
    <div class="actions"><span class="spacer"></span>${type}</div></section>`;
  }
  const no = button("answerAsk", `${value}|no`, "No", { look: "button small", name: `No: ${ask.words}`, more: off });
  const yes = button("answerAsk", `${value}|yes`, sent ? "Sending…" : "Go ahead", { look: "button small main", name: `Go ahead: ${ask.words}`, more: off });
  return `<section class="ask closing" aria-label="MANTRI asks you" data-key="closing:${escape(ask.reportID)}" data-report="${escape(ask.reportID)}">
    <div class="ask-top">${emblem("mantri", 0.08)}<b>MANTRI</b> <span class="note">asks you</span></div>
    <p class="ask-what">${escape(ask.words)}</p>
    <div class="actions">${type}<span class="spacer"></span>${no}${yes}</div></section>`;
}

/** The words a quick answer gives MANTRI. */
const ASK_ANSWERS = { yes: "Go ahead.", no: "No, don't go ahead." };

/** A quick answer to MANTRI's question. It goes only if that question is still the one waiting:
    an answer is never given to a newer or older question than the one it was pressed on. */
function answerAsk(value) {
  const [orderID, reportID, choice] = value.split("|");
  const record = recordOf(orderID);
  const ask = record && closingAsk(record);
  if (!ask || ask.orderID !== orderID || ask.reportID !== reportID) {
    const why = "That question is no longer the one waiting, so nothing was sent. Answer the newest one.";
    addNotice(why);
    tell(why);
    return;
  }
  if (choice === "type") {
    const box = ui.card && recordOf(ui.card) && closingAsk(recordOf(ui.card))?.reportID === reportID ? $("#reply-text") : $("#order-text");
    setTimeout(() => box?.focus(), 0);
    tell("Type your answer to MANTRI, then give it.");
    return;
  }
  // Go ahead and No answer only a yes/no question; any other is answered in the King's own words.
  const text = ask.isYesNo ? ASK_ANSWERS[choice] : null;
  if (!text || ui.askSent[orderID]) return;
  ui.askSent[orderID] = text;
  send({ followUp: { orderID, text } });
  echo(text, recordOf(ui.card) || record, { kind: "followUp" });
  tell("Sent to MANTRI as a follow-up.");
}

/* ---------- Thread rows ---------- */

/** What was asked of the King on an order, and answered, as rows of its thread. */
function questionRows(record, taskID = null) {
  const rows = [];
  for (const q of record.questions || []) {
    if (taskID && q.delegationID !== taskID) continue;
    rows.push({
      id: `asked:${q.id}`,
      kind: "ask",
      who: nameOf(q.persona),
      at: toDate(q.askedAt),
      html: `<p><span class="kind for-decision">${kindWord(q)}</span> ${escape(q.title)}</p>${
        q.status === "open" ? `<p class="note">Waiting on you. Answer on the card${q.kind === "plan" ? ", or write a critique below" : ", or in your own words below"}.</p>` : ""
      }`,
    });
    if (q.status === "answered" && q.answer) {
      rows.push({ id: `answered:${q.id}`, kind: "you", who: "King", at: toDate(q.answer.answeredAt), to: nameOf(q.persona), text: answerLine(q) });
    } else if (q.status === "withdrawn") {
      rows.push({ id: `withdrawn:${q.id}`, kind: "app", who: "court", at: toDate(q.endedAt), text: `Not answered: ${q.withdrawnBecause || "withdrawn."}` });
    }
  }
  return rows;
}

/* ---------- What its buttons and keys do ---------- */

/** Opens what waits on the King: its order's card, and for a task gone quiet, its work. */
function openWaiting(key) {
  const item = waitingItems().find((i) => i.key === key);
  if (!item) return;
  ACTIONS.openCard(item.orderID);
  ui.front = item.key;
  if (item.kind === "decision") {
    const q = questionOf(item.taskID);
    ui.activeQuestion = q?.id || null;
    ui.cardTask = null;
  } else if (item.taskID && item.key.startsWith("stall:")) Object.assign(ui, { cardTask: item.taskID, cardTaskIsInner: false });
}

const CARD_ACTIONS = {
  openWaiting,
  answerAsk,
  pickOption(value) {
    const [id, i, o] = value.split("|");
    const q = openQuestions().find((x) => x.id === id);
    if (!q || ui.sentAnswers[id] !== undefined) return;
    const d = draftOf(q);
    const n = Number(i);
    d.picks[n] = Number(o);
    d.touched[n] = true;
    // On to the next question with nothing chosen, if there is one.
    const next = d.picks.findIndex((p, j) => j > n && !d.touched[j]);
    d.active = next >= 0 ? next : n;
    ui.activeQuestion = id;
    if (ui.answerError?.questionID === id) ui.answerError = null;
  },
  pickOther(value) {
    const [id, i] = value.split("|");
    const q = openQuestions().find((x) => x.id === id);
    if (!q || ui.sentAnswers[id] !== undefined) return;
    const d = draftOf(q);
    d.picks[Number(i)] = "other";
    d.touched[Number(i)] = true;
    d.active = Number(i);
    ui.activeQuestion = id;
    setTimeout(() => withKey(`other:${id}:${i}`)?.focus(), 0);
  },
  sendAnswer(id) {
    const q = openQuestions().find((x) => x.id === id);
    if (q) sendChoices(q);
  },
  judgePlan(value) {
    const [id, verdict] = value.split("|");
    const q = openQuestions().find((x) => x.id === id);
    if (q) judgePlan(q, verdict);
  },
  putAside(key) {
    const item = waitingItems().find((i) => i.key === key);
    if (!item) return;
    if (item.kind === "note" || key.startsWith("order:")) ui.unread = ui.unread.filter((id) => `order:${id}` !== key);
    else ui.aside[key] = item.stamp;
    toast("Put aside. It comes back if it changes.");
    // The next card comes to the front, if there is one.
    if (ui.card === item.orderID || isInThreadOf(ui.card, item.orderID)) {
      const next = stack()[0];
      if (next) openWaiting(next.key);
      else ACTIONS.closeCard();
    }
  },
  bringBack(key) {
    delete ui.aside[key];
  },
  toggleAside() {
    ui.showsAside = !ui.showsAside;
  },
  showNew() {
    const items = stack();
    const front = frontIndex(items);
    const fresh = items.find((i, n) => n !== front && !isSeen(i));
    if (fresh) pageTo(fresh, items.indexOf(fresh) > front ? 1 : -1);
  },
  pageCards(step) {
    const items = stack();
    if (!items.length) return;
    const front = frontIndex(items);
    const n = Number(step);
    const next = front < 0 ? (n > 0 ? 0 : items.length - 1) : (front + n + items.length) % items.length;
    if (next !== front) pageTo(items[next], n);
  },
  gotIt(orderID) {
    ui.unread = ui.unread.filter((id) => id !== orderID);
    ACTIONS.closeCard();
    const next = stack()[0];
    if (next) openWaiting(next.key);
  },
};

/** Brings another card of the stack to the front, sliding in from the side it is on. */
function pageTo(item, direction) {
  ui.slide = direction > 0 ? "next" : "previous";
  openWaiting(item.key);
}

/** ⌘1 to ⌘4: on a decision card, its options (for a plan: Approve, Critique, Abandon, Save and defer);
    on a report, Got it; with no card open, the first four things waiting. */
function numberKey(n) {
  if (ui.page || ui.dialog) return false;
  const record = recordOf(ui.card);
  if (!record) {
    const item = stack()[n - 1];
    if (!item || !showsCourt()) return false;
    openWaiting(item.key);
    return true;
  }
  const q = activeQuestion(record);
  if (q?.kind === "plan") {
    if (n === 4) CARD_ACTIONS.putAside(`task:${q.delegationID}`);
    else judgePlan(q, ["approve", "critique", "abandon"][n - 1]);
    return true;
  }
  if (q) {
    const d = draftOf(q);
    const item = q.items[d.active];
    const o = item && shownOrder(item)[n - 1];
    if (o === undefined) return false;
    CARD_ACTIONS.pickOption(`${q.id}|${d.active}|${o}`);
    return true;
  }
  if (n === 1 && record.report && record.order.status !== "running" && !ui.cardTask) {
    CARD_ACTIONS.gotIt(record.order.id);
    return true;
  }
  return false;
}

/** The card keys: ⌘1–⌘4, ⌘Return to send, ⌘J for the next question, ⇧⌘[ ⇧⌘] to page, ⇧⌘M to put aside.
    Returns whether the key was one of them. */
function cardKey({ code, key, metaKey, shiftKey, altKey }) {
  if (!metaKey || altKey || ui.dialog || ui.page || !showsCourt()) return false;
  const record = recordOf(ui.card);
  const q = record && activeQuestion(record);
  if (!shiftKey && /^Digit[1-4]$/.test(code)) return numberKey(Number(code.slice(5)));
  if (shiftKey && (code === "BracketLeft" || code === "BracketRight")) {
    if (!stack().length) return false;
    CARD_ACTIONS.pageCards(code === "BracketRight" ? 1 : -1);
    return true;
  }
  if (shiftKey && code === "KeyM" && record) {
    const items = stack();
    const front = frontIndex(items);
    if (front < 0) return false;
    CARD_ACTIONS.putAside(items[front].key);
    return true;
  }
  if (!shiftKey && key === "Enter" && q?.kind === "choice") {
    sendChoices(q);
    return true;
  }
  if (!shiftKey && code === "KeyJ" && q?.kind === "choice" && q.items.length > 1) {
    const d = draftOf(q);
    d.active = (d.active + 1) % q.items.length;
    return true;
  }
  return false;
}

document.addEventListener("input", ({ target }) => {
  if (!target.dataset?.other) return;
  const [id, i] = target.dataset.other.split("|");
  const d = ui.answers[id];
  if (!d) return;
  d.others[Number(i)] = target.value;
  if (ui.answerError?.questionID === id) {
    ui.answerError = null;
    target.closest(".decision")?.querySelector("[role=alert]")?.remove();
  }
});
document.addEventListener("keydown", (event) => {
  // Return in an own-words box sends the answer; ⌘Return is the card's key.
  if (!event.target.dataset?.other || event.key !== "Enter" || event.metaKey || event.isComposing || event.keyCode === 229) return;
  event.preventDefault();
  const q = openQuestions().find((x) => x.id === event.target.dataset.other.split("|")[0]);
  if (q) sendChoices(q);
  draw();
});
document.addEventListener("focusin", ({ target }) => {
  const id = target.closest?.(".decision")?.dataset.question;
  if (id && ui.activeQuestion !== id) {
    ui.activeQuestion = id;
    drawSoon();
  }
});
