"use strict";
/* What waits on the King, and the cards it is answered on.

   A court member can put a question (with options) or a plan to the King in
   the middle of its task, and its session waits for the answer while every
   other task goes on. The question is shown as a Decision card at the top of
   its order's card: option tiles with the member's Recommended and Default
   marked, a "Your own answer" tile for an answer in the King's own words, a
   counter of what is picked, and for a plan Approve, Send back and Let it go. The answer
   goes straight back into that task's session (answerQuestion).

   Everything waiting on the King makes one stack, the "Awaits your word" list:
   Decisions, Attention (a task gone quiet, an order that failed) and Notes
   (a report not yet read). The card in front shows where it is in the stack
   and how many the King has not yet seen ("2 unseen").
   Something kept for later leaves the stack until it changes; a card put to
   sleep leaves it until its time, and comes back marked Back (sleep.js). */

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

/** What the King has chosen so far on a question's card, kept while the card is kept for later.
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

/** "2 of 3 chosen, 1 as the member set it, 1 changed" */
function pickedWords(q) {
  const d = draftOf(q);
  const picked = d.picks.filter((p) => p != null).length;
  const defaults = d.picks.filter((p, i) => p != null && p === defaultOf(q.items[i])).length;
  const changed = picked - defaults;
  return `${picked} of ${q.items.length} chosen, ${defaults} as the member set it, ${changed} changed`;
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
    if (answer.verdict === "critique") return `Sent the plan back: ${answer.note || ""}`;
    return `${answer.verdict === "abandon" ? "Let the plan go" : "Approved the plan"}${note}`;
  }
  const picks = q.items.map((item, i) => {
    const c = (answer.choices || [])[i] || {};
    return c.option != null && item.options[c.option] ? `“${item.options[c.option].label}”` : `“${c.other || ""}” (your own words)`;
  });
  const who = answer.byItself ? "Took the recommended answer by itself: " : "Picked ";
  return `${who}${picks.join(", ")}${answer.note ? `. ${answer.note}` : ""}`;
}

function deliverAnswer(q, answer) {
  ui.sentAnswers[q.id] = answer.note ?? "";
  ui.answerError = null;
  send({ answerQuestion: { questionID: q.id, choices: answer.choices || [], ...(answer.verdict ? { verdict: answer.verdict } : {}), ...(answer.note ? { note: answer.note } : {}) } });
  tell(`Sent to ${nameOf(q.persona)}.`);
}

/** Sends a choice card's answer as it stands. */
function sendChoices(q, note = null) {
  if (ui.sentAnswers[q.id] !== undefined) return tell(onItsWay(q));
  const { choices, reason } = choicesOf(q);
  if (reason) {
    ui.answerError = { questionID: q.id, reason };
    tell(reason);
    return;
  }
  deliverAnswer(q, { choices, note });
}

/** Approves a plan, sends it back (verdict "critique") or lets it go (verdict "abandon").
    Sending it back takes its words from the reply box. */
function judgePlan(q, verdict) {
  if (ui.sentAnswers[q.id] !== undefined) return tell(onItsWay(q));
  const key = `answer:${q.id}`;
  const note = (ui.replies[key] || "").trim();
  if (verdict === "critique" && !note) {
    ui.answerError = { questionID: q.id, reason: "Say in the box below what should change, then send it back." };
    tell(ui.answerError.reason);
    setTimeout(() => $("#reply-text")?.focus(), 0);
    return;
  }
  if (verdict === "critique") ui.replies[key] = "";
  deliverAnswer(q, { verdict, note: verdict === "critique" ? note : null });
}

/** What the King wrote in the reply box, as an answer: for a plan, what should change; for a choice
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
    // A card withdrawn while it waited stays where it was, ended, until the King dismisses it.
    if (q.status === "withdrawn" && wasOpen) ui.ended[q.id] = true;
    return;
  }
  if (wasOpen) return;
  fly(q.delegationID, "mid");
  tell(`${nameOf(q.persona)} ${q.kind === "plan" ? "proposes a plan" : "asks you"}: ${q.title}`);
  caption(`${nameOf(q.persona)} ${q.kind === "plan" ? "has a plan for you" : "has a question for you"}`);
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
    it waits and a `stamp` that changes when it does, which brings it back if it was kept for later. */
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
  // A task waiting for a sign-in needs the King as much as a question does (waits.js).
  const signIns = court.signInWaits
    .filter((w) => recordOf(w.orderID))
    .map((w) => ({
      key: `signin:${w.delegationID}`,
      stamp: String(w.since),
      kind: "attention",
      orderID: w.orderID,
      taskID: w.delegationID,
      persona: w.persona,
      title: `needs a sign-in to ${toolName(w.backend)}`,
      pill: "Sign-in",
      at: toDate(w.since),
    }));
  // So does a task the court stopped trying (waits.js).
  const held = court.stuckTasks
    .filter((s) => recordOf(s.orderID))
    .map((s) => ({
      key: `held:${s.delegationID}`,
      stamp: `${s.since}|${s.triesAgainAt ?? ""}`,
      kind: "attention",
      orderID: s.orderID,
      taskID: s.delegationID,
      persona: s.persona,
      title: isCrashLoop(s) ? `keeps crashing on ${toolName(s.backend)}` : `is held: ${toolName(s.backend)} keeps failing`,
      pill: "Held",
      at: toDate(s.since),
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
        pill: hasFailed ? "Attention" : asks ? "MANTRI asks" : "Note",
        at: toDate(r.order.endedAt) || toDate(r.order.createdAt),
      };
    });
  return [...decisions, ...signIns, ...held, ...attention.concat(reports.filter((i) => i.kind === "attention")), ...reports.filter((i) => i.kind === "note")];
}

const isAside = (item) => ui.aside[item.key] === item.stamp;
const isSeen = (item) => ui.seen[item.key] === item.stamp;
/** Asleep until its time, unless it changed meanwhile (sleep.js). */
const isAsleep = (item) => ui.sleeping[item.key]?.stamp === item.stamp;
/** Back from sleep, and not yet seen. */
const isBack = (item) => ui.back[item.key] === item.stamp && !isSeen(item);
/** The stack: what waits on the King and was neither kept for later nor put to sleep. */
const stack = () => waitingItems().filter((i) => !isAside(i) && !isAsleep(i));

/** Where the card in front is in the stack, or -1 when it is not in it. */
function frontIndex(items) {
  if (!ui.card) return -1;
  const view = (i) => i.orderID === ui.card || isInThreadOf(ui.card, i.orderID);
  const front = items.findIndex((i) => i.key === ui.front && view(i));
  return front >= 0 ? front : items.findIndex(view);
}

/** What the open card shows is seen, unless the King is away (notify.js). A card that shows something
    new is marked New while it stays in front. */
function markSeen() {
  if (!ui.card || ui.isAway) return;
  for (const item of waitingItems()) {
    if (item.orderID !== ui.card && !isInThreadOf(ui.card, item.orderID)) continue;
    if (!isSeen(item)) ui.freshCard = ui.card;
    ui.seen[item.key] = item.stamp;
  }
}

/** Whether other work of the item's order goes on meanwhile. */
function othersWork(item) {
  const record = recordOf(item.orderID);
  return !!record && record.order.status === "running" && record.delegations.some((t) => t.status === "running" && t.id !== item.taskID && !questionOf(t.id));
}

/** One row of the list: unread or working mark, kind, who, what, its key and its time. */
function waitingRow(item, index) {
  // A decision's dot breathes as the figure that waits on it does (scene.js); the others keep still.
  const breathes = item.kind === "decision" ? " breathes" : "";
  const mark = !isSeen(item) ? dot(`cyan unread${breathes}`) : breathes ? dot("cyan breathes") : othersWork(item) ? dot("warm working") : dot("mute");
  const key = index < 4 && !ui.card && !ui.page ? `<kbd>⌘${index + 1}</kbd>` : "";
  const state = isBack(item) ? "back from sleep" : !isSeen(item) ? "new" : othersWork(item) ? "the rest of its order is at work" : "seen";
  const back = isBack(item) ? '<span class="back-tag">Back</span> ' : "";
  return button(
    "openWaiting",
    item.key,
    `${mark}${back}<span class="kind for-${item.kind}">${item.pill}</span> <b>${escape(nameOf(item.persona))}</b> <span class="clip">${escape(item.title)}</span><span class="spacer"></span> ${key} <time class="mono">${clock(item.at)}</time>`,
    { look: `wait-row is-${item.kind}`, name: `${item.pill}, ${state}: ${nameOf(item.persona)}, ${item.title}. Open it` },
  );
}

/** The "Awaits your word" list: decisions and what needs attention, and the folds of what was kept for later and what sleeps.
    Reports not yet read keep their own rows (unreadRow); a stall is told of by MANTRI's line, except over a card. */
function waitingList({ isCovered }) {
  const items = stack();
  const shown = items.filter((i) => i.kind === "decision" || i.key.startsWith("signin:") || i.key.startsWith("held:") || (isCovered && i.kind === "attention" && i.key.startsWith("stall:")));
  const front = frontIndex(items);
  const rows = shown.filter((i) => items.indexOf(i) !== front);
  const aside = waitingItems().filter(isAside);
  const asleep = sleepingNow();
  const ended = endedRows();
  if (!rows.length && !aside.length && !ended.length && !asleep.length) return "";
  const fresh = items.filter((i, n) => n !== front && !isSeen(i)).length;
  const head = `<div class="wait-head"><span class="caps">Awaits your word</span> <span class="mono mute">${items.length}</span> ${
    fresh ? button("showNew", "", `${fresh} unseen`, { look: "new-pill", name: `${fresh} unseen. Open the first` }) : ""
  }<span class="spacer"></span>${asleep.length ? button("toggleAsleep", "", `${asleep.length} asleep`, { look: "text-button", name: `${plural(asleep.length, "card")} asleep`, more: `aria-expanded="${!!ui.showsAsleep}"` }) : ""}${
    aside.length ? button("toggleAside", "", `${aside.length} set aside for later`, { look: "text-button", more: `aria-expanded="${!!ui.showsAside}"` }) : ""
  }</div>`;
  const asideRows = ui.showsAside
    ? aside.map(
        (i) =>
          `<div class="aside-row"><span class="kind for-${i.kind}">${i.pill}</span> <span class="clip">${escape(i.title)}</span>${button("bringBack", i.key, "Bring back", { look: "text-button", name: `Bring back: ${i.title}` })}</div>`,
      )
    : [];
  // What sleeps, soonest to wake first, each with when it wakes and a way to wake it now.
  const asleepRows = ui.showsAsleep
    ? asleep.map((s) => {
        const when = sleepWhen(new Date(s.until));
        return `<div class="aside-row asleep-row"><span class="kind for-${escape(s.kind)}">${escape(s.pill)}</span> <span class="clip">${escape(s.title)}</span> <span class="mono wakes">wakes ${escape(when)}</span>${button("wakeNow", s.key, "Wake it now", { look: "text-button", name: `Wake it now: ${s.title}, which wakes ${when}` })}</div>`;
      })
    : [];
  return `<div class="waiting" role="group" aria-label="Awaits your word">${head}${rows.map((i) => waitingRow(i, items.indexOf(i))).join("")}${ended.join("")}${asleepRows.join("")}${asideRows.join("")}</div>`;
}

/** The kind of the open card, the pager through the stack and the "N unseen" pill, for its head. */
function cardStackParts(record) {
  const items = stack();
  const front = frontIndex(items);
  const asks = threadQuestions(record).length;
  const kind = asks
    ? `<span class="kind for-decision">${kindWord(threadQuestions(record)[0])}</span>`
    : court.stalls.some((s) => s.orderID === record.order.id) || court.signInWaits.some((w) => w.orderID === record.order.id) || court.stuckTasks.some((s) => s.orderID === record.order.id) || record.order.status === "failed"
      ? '<span class="kind for-attention">Attention</span>'
      : closingAsk(record)
        ? '<span class="kind for-decision">MANTRI asks</span>'
        : record.report
          ? '<span class="kind for-note">Note</span>'
          : "";
  const fresh = items.filter((i, n) => n !== front && !isSeen(i)).length;
  const pill = fresh ? button("showNew", "", `${fresh} unseen`, { look: "new-pill", name: `${fresh} unseen. Open the first` }) : "";
  let pager = "";
  if (front >= 0 && items.length > 1) {
    pager = `<span class="pager">${iconButton("pageCards", "-1", withKeys("Previous card", "previousCard"), "back")}<span class="mono">${front + 1} / ${items.length}</span>${iconButton("pageCards", "1", withKeys("Next card", "nextCard"), "next")}</span>`;
  } else if (front < 0 && items.length) {
    pager = button("openWaiting", items[0].key, `${items.length} waiting`, { look: "text-button", name: `${plural(items.length, "card")} awaiting your word. Open the first` });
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

/** The decision cards at the top of an order's card, or of the open task's work, and under them its ended cards. */
function askCards(record, task) {
  const asks = threadQuestions(record).filter((q) => !task || q.delegationID === task.id);
  const ended = endedCards(record).filter((q) => !task || q.delegationID === task.id);
  return asks.map((q) => (q.kind === "plan" ? planCard(q, asks.length > 1) : choiceCard(q, asks.length > 1))).join("") + ended.map(endedCard).join("");
}

/* ---------- Ended cards: withdrawn by the member, or because its task ended ---------- */

/** The ended cards still in view, oldest first: of an order's thread, or of every order. A card its member
    asked again in place of is gone: the new one stands where it was. */
function endedCards(record = null) {
  const records = record ? [record, ...followUpsOf(record.order.id)] : court.records;
  // A task waits on one question at a time: an open one of the same task was asked after this one ended.
  const isAskedAgain = (q) => openQuestions().some((o) => o.delegationID === q.delegationID);
  return records
    .flatMap((r) => r.questions || [])
    .filter((q) => q.status === "withdrawn" && ui.ended[q.id] && !isAskedAgain(q))
    .sort((a, b) => a.askedAt - b.askedAt);
}

/** A card that can no longer be answered: dimmed, marked Ended, with whose it was and why it ended. */
function endedCard(q) {
  const who = nameOf(q.persona);
  const what = q.kind === "plan" ? "plan" : "question";
  const why = q.withdrawnBecause || "It was withdrawn.";
  const dismiss = button("dismissEnded", q.id, "Dismiss", { look: "button small", name: `Dismiss the ended card: ${q.title}` });
  return `<section class="decision ended" data-ended="${escape(q.id)}" aria-labelledby="ended-${escape(q.id)}" aria-describedby="ended-why-${escape(q.id)}">
  <div class="decision-top"><span class="kind for-ended">Ended</span> <span class="emblem">${emblem(q.persona, 0.1)}</span><b>${escape(who)}</b> <span class="mute">withdrew this ${what}</span><span class="spacer"></span> <span class="mono mute">${clock(toDate(q.endedAt || q.askedAt))}</span></div>
  <h3 id="ended-${escape(q.id)}">${escape(q.title)}</h3>
  <p class="ended-why" id="ended-why-${escape(q.id)}">${escape(why)}</p>
  <footer class="decision-foot"><span class="mono mute count">It can no longer be answered</span><span class="spacer"></span>${dismiss}</footer></section>`;
}

/** The ended cards of orders not on show, as rows of the "Awaits your word" list, each with a way to it and Dismiss. */
function endedRows() {
  return endedCards()
    .filter((q) => q.orderID !== ui.card && !isInThreadOf(ui.card, q.orderID))
    .map((q) => {
      const open = button("openEnded", q.id, `<span class="kind for-ended">Ended</span> <b>${escape(nameOf(q.persona))}</b> <span class="clip">${escape(q.title)}</span>`, {
        look: "wait-row is-ended",
        name: `Ended: ${nameOf(q.persona)} withdrew ${q.title}. ${q.withdrawnBecause || ""} Open its card`,
      });
      return `<div class="ended-row">${open}${button("dismissEnded", q.id, "Dismiss", { look: "text-button", name: `Dismiss the ended card: ${q.title}` })}</div>`;
    });
}

/** The card's top: who asks, when, and what about. `context` is the member's words, drawn already when questions sit among them. */
function askTop(q, context = q.context ? laidOutOrPlain(() => `<div class="prose context">${markdown(q.context)}</div>`, q.context) : "") {
  const verb = q.kind === "plan" ? "proposes a plan" : "asks you";
  return `<div class="decision-top"><span class="kind for-decision">${kindWord(q)}</span> <span class="emblem cyan">${emblem(q.persona, 0.1)}</span><b>${escape(nameOf(q.persona))}</b> <span class="mute">${verb}</span><span class="spacer"></span> <span class="mono mute">${clock(toDate(q.askedAt))}</span></div>
  <h3 id="ask-${escape(q.id)}">${escape(q.title)}</h3>${context}`;
}

/* ---------- Questions among the parts of a long card ---------- */

/** A heading as the member may name it: its marks, case and spacing aside (KingsQuestion.sectionKey). */
const sectionKey = (heading) => heading.replace(/^#+\s*/, "").replace(/[*_`]/g, "").split(/\s+/).filter(Boolean).join(" ").toLowerCase();

/** The member's words with each question about one part of them drawn at the end of that part, before the
    next heading as high; `items` holds each question's HTML. Returns that, and which questions it placed:
    the rest follow the words, as every question did before questions named a part. */
function contextWithQuestions(q, items) {
  const placed = new Set();
  const plain = { html: q.context ? laidOutOrPlain(() => `<div class="prose context">${markdown(q.context)}</div>`, q.context) : "", placed };
  if (!q.context || q.context.length > LAYOUT_LIMIT || !q.items.some((item) => item.section)) return plain;
  const words = document.createElement("template");
  try {
    words.innerHTML = markdown(q.context);
  } catch (error) {
    console.error(error);
    return plain; // laid out plain, with its note, as any card whose words fail to be
  }
  const parts = [...words.content.children];
  const levelOf = (el) => (/^H[3-6]$/.test(el.tagName) ? Number(/\bh(\d)\b/.exec(el.className)?.[1] || 6) : 0);
  const after = new Map(); // the element a part ends at, and the questions drawn there
  q.items.forEach((item, i) => {
    if (!item.section) return;
    const at = parts.findIndex((el) => levelOf(el) && sectionKey(el.textContent) === sectionKey(item.section));
    if (at < 0) return;
    let end = at + 1;
    while (end < parts.length && !(levelOf(parts[end]) && levelOf(parts[end]) <= levelOf(parts[at]))) end++;
    after.set(end - 1, [...(after.get(end - 1) || []), i]);
    placed.add(i);
  });
  if (!placed.size) return plain;
  let html = "";
  let run = "";
  parts.forEach((el, n) => {
    run += el.outerHTML;
    if (!after.has(n)) return;
    html += `<div class="prose context">${run}</div><ol class="ask-items in-part">${after.get(n).map((i) => items[i]).join("")}</ol>`;
    run = "";
  });
  return { html: html + (run ? `<div class="prose context">${run}</div>` : ""), placed };
}

/* ---------- New wording: what goes struck through, what comes marked ---------- */

/** The words and the spaces between them, each a piece the change is reckoned in. */
const wordPieces = (text) => text.match(/\s+|[^\s]+/g) || [];
/** Pieces beyond this many on each side are not compared one by one: the old words are struck as a whole. */
const REWORDING_LIMIT = 600;

/** The pieces of `before` and `after` in reading order, each kept, taken out or put in: [kind, text]. */
function rewordingPieces(before, after) {
  const a = wordPieces(before);
  const b = wordPieces(after);
  if (a.length > REWORDING_LIMIT || b.length > REWORDING_LIMIT) return [["out", before], ["in", after]];
  // The longest run of pieces both share, counted from the end of each.
  const shared = Array.from({ length: a.length + 1 }, () => new Uint16Array(b.length + 1));
  for (let i = a.length - 1; i >= 0; i--) {
    for (let j = b.length - 1; j >= 0; j--) shared[i][j] = a[i] === b[j] ? shared[i + 1][j + 1] + 1 : Math.max(shared[i + 1][j], shared[i][j + 1]);
  }
  const steps = []; // [kind, piece], in reading order
  let i = 0;
  let j = 0;
  while (i < a.length || j < b.length) {
    if (i < a.length && j < b.length && a[i] === b[j]) {
      steps.push(["kept", a[i++]]);
      j++;
    } else if (j >= b.length || (i < a.length && shared[i + 1][j] >= shared[i][j + 1])) steps.push(["out", a[i++]]);
    else steps.push(["in", b[j++]]);
  }
  // Each change is read as all that goes, then all that comes; a lone space between two changes is part of them.
  const pieces = [];
  let out = "";
  let put = "";
  const endChange = () => {
    if (out) pieces.push(["out", out]);
    if (put) pieces.push(["in", put]);
    out = put = "";
  };
  steps.forEach(([kind, piece], n) => {
    const isBetween = kind === "kept" && !piece.trim() && (out || put) && steps[n + 1] && steps[n + 1][0] !== "kept";
    if (kind === "out" || isBetween) out += piece;
    if (kind === "in" || isBetween) put += piece;
    if (kind !== "kept" || isBetween) return;
    endChange();
    if (pieces.at(-1)?.[0] === "kept") pieces.at(-1)[1] += piece;
    else pieces.push(["kept", piece]);
  });
  endChange();
  return pieces;
}

/** The new wording a question is about: the words taken out struck through, those put in marked, and both
    said to a screen reader, which reads neither mark. */
function rewordingView({ current, proposed }) {
  const words = rewordingPieces(current, proposed)
    .map(([kind, text]) =>
      kind === "out"
        ? `<del><span class="spoken">[taken out: </span>${escape(text)}<span class="spoken">]</span></del>`
        : kind === "in"
          ? `<ins><span class="spoken">[put in: </span>${escape(text)}<span class="spoken">]</span></ins>`
          : escape(text),
    )
    .join("");
  return `<figure class="rewording"><figcaption class="label">The words, changed as proposed</figcaption><p>${words}</p></figure>`;
}

/** Why a card's buttons are off once its answer is sent, until the court takes it. */
const onItsWay = (q) => `Your answer is on its way to ${nameOf(q.persona)}.`;

function askError(q) {
  return ui.answerError?.questionID === q.id ? `<p class="red" role="alert">${escape(ui.answerError.reason)}</p>` : "";
}

function choiceCard(q, isOneOfMany) {
  const d = draftOf(q);
  const isActive = activeQuestionID() === q.id;
  const isSent = ui.sentAnswers[q.id] !== undefined;
  const off = isSent ? onItsWay(q) : "";
  const items = q.items.map((item, i) => {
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
          more: `role="radio" aria-checked="${isPicked}"`,
          off,
        },
      );
    });
    const isOther = d.picks[i] === "other";
    tiles.push(
      button("pickOther", `${q.id}|${i}`, `<span class="tile-top"><b>Your own answer…</b></span> <span class="tile-detail">Say it in your own words</span>`, {
        look: `tile other${isOther ? " picked" : ""}`,
        name: "Your own answer: say it in your own words",
        more: `role="radio" aria-checked="${isOther}"`,
        off,
      }),
    );
    const other = isOther
      ? `<input class="other-text" type="text" data-key="other:${escape(q.id)}:${i}" data-other="${escape(q.id)}|${i}" aria-label="Your own answer to: ${escape(item.prompt)}" placeholder="Your own answer"${isSent ? " disabled" : ""}>`
      : "";
    const table = item.tradeoff ? tradeoffTable(q, i, item.tradeoff) : "";
    const number = q.items.length > 1 ? `<span class="mono mute">${i + 1}/${q.items.length}</span> ` : "";
    const reworded = item.rewording ? rewordingView(item.rewording) : "";
    return `<li class="ask-item${isItemActive ? " active" : ""}"><p class="prompt" id="prompt-${escape(q.id)}-${i}">${number}${escape(item.prompt)}</p>${reworded}<div class="tiles" role="radiogroup" aria-labelledby="prompt-${escape(q.id)}-${i}">${tiles.join("")}</div>${other}${table}</li>`;
  });
  const context = contextWithQuestions(q, items);
  const rest = items.filter((_, i) => !context.placed.has(i)).join("");
  const send = button("sendAnswer", q.id, isSent ? "Sending…" : `Send answer${isActive ? " <kbd>⌘⏎</kbd>" : ""}`, {
    look: "button main",
    name: `Send your answer to ${nameOf(q.persona)}`,
    off,
  });
  const aside = button("putAside", `task:${q.delegationID}`, `Set aside for later${isActive ? keyCap("putAside") : ""}`, { look: "button ghost", name: "Set aside for later: it returns when it changes" });
  return `<section class="decision${isActive && isOneOfMany ? " active" : ""}" data-question="${escape(q.id)}" aria-labelledby="ask-${escape(q.id)}">${askTop(q, context.html)}${rest ? `<ol class="ask-items">${rest}</ol>` : ""}${askError(q)}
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
  const steps = q.steps.map((s) => `<li><b>${escape(s.title)}</b>${stepMarks(s)}${s.detail ? `<p class="note">${escape(s.detail)}</p>` : ""}</li>`).join("");
  const yours = q.steps.filter((s) => s.byKing).length;
  const off = isSent ? onItsWay(q) : "";
  const buttons =
    button("judgePlan", `${q.id}|abandon`, `Let it go${k(3)}`, { look: "button bad", name: "Let the plan go", off }) +
    button("putAside", `task:${q.delegationID}`, `Set aside for later${k(4)}`, { look: "button ghost", name: "Set aside for later: the plan returns when it changes" }) +
    button("judgePlan", `${q.id}|critique`, `Send back${k(2)}`, { name: "Send back, with what is written in the box below", off }) +
    button("judgePlan", `${q.id}|approve`, isSent ? "Sending…" : `Approve and carry out${k(1)}`, { look: "button main", name: "Approve the plan and carry it out", off });
  return `<section class="decision plan${isActive && isOneOfMany ? " active" : ""}" data-question="${escape(q.id)}" aria-labelledby="ask-${escape(q.id)}">${askTop(q)}<ol class="plan-steps">${steps}</ol>${startChart(q.steps)}${splitsNote(q.steps)}
  ${yours ? `<p class="note">${yours === 1 ? "One step is yours" : `${yours} steps are yours`}: ${escape(nameOf(q.persona))} leaves ${yours === 1 ? "it" : "them"} for you, and you are asked to do ${yours === 1 ? "it" : "them"} once the work is merged.</p>` : ""}
  <p class="note">To send it back, write what should change in the box below the thread.</p>${askError(q)}
  <footer class="decision-foot"><span class="mono mute count">${plural(q.steps.length, "step")}${yours ? ` · ${yours} yours` : ""}</span><span class="spacer"></span>${buttons}</footer></section>`;
}

/* ---------- A plan's steps: whose they are, when each starts ---------- */

/** What marks a step: only the King can do it, or its work is to be looked at closely before it is merged. */
function stepMarks(s) {
  const marks = [];
  if (s.byKing) marks.push('<span class="chip step-mark yours">Yours to do</span>');
  if (s.careful) marks.push('<span class="chip step-mark careful">Look closely before merging</span>');
  return marks.length ? ` ${marks.join(" ")}` : "";
}

/** The steps a step waits for, by number: those it names, or else the one before it. */
const waitsOf = (s, i) => s.after ?? (i ? [i] : []);

/** For each step, how many waits come before it starts: 0 starts at once. Steps wait only for steps before them. */
function startColumns(steps) {
  const columns = [];
  steps.forEach((s, i) => {
    const waits = waitsOf(s, i).filter((n) => n >= 1 && n <= i);
    columns.push(waits.length ? Math.max(...waits.map((n) => columns[n - 1])) + 1 : 0);
  });
  return columns;
}

function startWords(s, i) {
  const waits = waitsOf(s, i);
  if (!waits.length) return "Starts at once";
  return waits.length === 1 ? `Starts when step ${waits[0]} is done` : `Starts when steps ${listWords(waits.map(String))} are done`;
}

/** Whether approving gives each step a task of its own, as the court decides it: the member said what some step
    waits for, and more than one step is not the King's. */
const planSplits = (steps) => steps.some((s) => s.after !== undefined && s.after !== null) && steps.filter((s) => !s.byKing).length > 1;

function splitsNote(steps) {
  if (!planSplits(steps)) return "";
  const count = steps.filter((s) => !s.byKing).length;
  return `<p class="note splits">Approved, its ${count} steps${steps.some((s) => s.byKing) ? " that are not yours" : ""} each go to a task of their own, and each starts by itself once the steps it waits for are merged.</p>`;
}

/** When each step starts, as a chart: steps in one column start together. Drawn only when the member said
    which steps wait for which; a plan of steps one after another is its list. */
function startChart(steps) {
  if (!steps.some((s) => s.after !== undefined && s.after !== null)) return "";
  const columns = startColumns(steps);
  const count = Math.max(...columns) + 1;
  const rows = steps
    .map((s, i) => {
      const bar = `<span class="bar${s.byKing ? " yours" : ""}${s.careful ? " careful" : ""}" style="grid-column: ${columns[i] + 2} / -1">${escape(s.title)}${s.byKing ? " · yours" : ""}${s.careful ? " · look closely" : ""}</span>`;
      return `<li style="grid-template-columns: 26px repeat(${count}, minmax(0, 1fr))"><span class="num">${i + 1}</span>${bar}<span class="when">${startWords(s, i)}</span></li>`;
    })
    .join("");
  const together = count < steps.length ? ` Steps in one column start together: ${plural(count, "round")} in all.` : "";
  return `<figure class="start-chart"><figcaption class="label">When each step starts</figcaption><ol>${rows}</ol><p class="note">Each step starts once the steps it waits for are done.${together}</p></figure>`;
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
  return { orderID: order.id, reportID: report.id, words: report.asks };
}

/** MANTRI's question, bound to the very order that asked, with Type a reply. It is read from MANTRI's own
    words, so nothing guesses an answer for it: no Go ahead, no No. Quick answers come only from a court
    member's ask, whose options are its buttons. `inCard` says whether the card's own box takes the reply. */
function closingAskBlock(ask, { inCard }) {
  const type = button("answerAsk", `${ask.orderID}|${ask.reportID}|type`, "Type a reply", {
    look: "button small main",
    name: inCard ? "Type a reply to MANTRI in the box below" : "Type a reply to MANTRI in the order box",
  });
  return `<section class="ask closing" aria-label="MANTRI asks you" data-key="closing:${escape(ask.reportID)}" data-report="${escape(ask.reportID)}">
    <div class="ask-top">${emblem("mantri", 0.08)}<b>MANTRI</b> <span class="note">asks you</span></div>
    <p class="ask-what">${escape(ask.words)}</p>
    <div class="actions"><span class="spacer"></span>${type}</div></section>`;
}

/** Type a reply: the box that answers MANTRI's question takes the focus. It acts only while that question
    is still the one waiting: the King is never sent to answer a newer or older question than the one pressed on. */
function answerAsk(value) {
  const [orderID, reportID, choice] = value.split("|");
  const record = recordOf(orderID);
  const ask = record && closingAsk(record);
  if (!ask || ask.orderID !== orderID || ask.reportID !== reportID) {
    const why = "That question is no longer the one waiting. Answer the newest one.";
    addNotice(why);
    tell(why);
    return;
  }
  // A question read from a report never takes a quick answer: quick answers come only from an ask's options.
  if (choice !== "type") return;
  const box = ui.card && recordOf(ui.card) && closingAsk(recordOf(ui.card))?.reportID === reportID ? $("#reply-text") : $("#order-text");
  setTimeout(() => box?.focus(), 0);
  tell("Type your answer to MANTRI, then give it.");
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
        q.status === "open"
          ? `<p class="note">Awaits your word. Answer on the card${q.kind === "plan" ? ", or write below what should change" : ", or in your own words below"}.</p>`
          : button("openPastCard", `ask:${q.id}`, "Read the card", { look: "text-button", name: `Read the past card: ${q.title}` })
      }`,
    });
    if (q.status === "answered" && q.answer) {
      // In a folder that takes the recommended answer, the court answered, not the King.
      const byCourt = !!q.answer.byItself;
      rows.push({ id: `answered:${q.id}`, kind: byCourt ? "app" : "you", who: byCourt ? "court" : "King", at: toDate(q.answer.answeredAt), to: nameOf(q.persona), text: answerLine(q) });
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
  else if (item.key.startsWith("signin:") || item.key.startsWith("held:")) ui.cardTask = null;
}

const CARD_ACTIONS = {
  openWaiting,
  answerAsk,
  pickOption(value) {
    const [id, i, o] = value.split("|");
    const q = openQuestions().find((x) => x.id === id);
    if (!q) return;
    if (ui.sentAnswers[id] !== undefined) return tell(onItsWay(q));
    const d = draftOf(q);
    const n = Number(i);
    d.picks[n] = Number(o);
    d.touched[n] = true;
    // On to the following question with nothing chosen, if there is one.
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
    toast("Set aside for later. It returns when it changes.");
    // The next card comes to the front, if there is one.
    if (ui.card === item.orderID || isInThreadOf(ui.card, item.orderID)) {
      const next = stack()[0];
      if (next) openWaiting(next.key);
      // What was chosen on it is kept with it, so closing asks nothing.
      else ACTIONS.shutCard();
    }
  },
  dismissEnded(id) {
    const hadFocus = !!pressed?.closest(".decision.ended");
    delete ui.ended[id];
    // From the card itself, the focus stays on the card.
    if (hadFocus) setTimeout(() => mainPlace()?.focus({ preventScroll: true }), 0);
  },
  openEnded(id) {
    const q = endedCards().find((x) => x.id === id);
    if (!q) return;
    ACTIONS.openCard(q.orderID);
    ui.cardTask = null;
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
  /** Closes the card and forgets what was chosen on it and not sent. */
  dropChoices() {
    const { id } = ui.dialog || {};
    ui.dialog = null;
    if (id !== ui.card) return;
    for (const q of unsentChoices()) delete ui.answers[q.id];
    ACTIONS.shutCard();
    tell("Your choices were not sent.");
  },
  gotIt(orderID) {
    ui.unread = ui.unread.filter((id) => id !== orderID);
    ACTIONS.closeCard();
    const next = stack()[0];
    if (next) openWaiting(next.key);
  },
};

/* ---------- Closing a card with choices not yet sent ---------- */

/** The questions on the open card that the King has chosen on, or written an answer to, and not sent. */
function unsentChoices() {
  const record = recordOf(ui.card);
  if (!record) return [];
  return threadQuestions(record).filter((q) => {
    const d = ui.answers[q.id];
    if (q.kind !== "choice" || !d || ui.sentAnswers[q.id] !== undefined) return false;
    return d.touched.some(Boolean) || d.others.some((words) => words.trim());
  });
}

/** Closing a card with choices on it not yet sent asks first: send them, drop them, or stay.
    Returns whether it asked. */
function asksBeforeClosing() {
  if (!unsentChoices().length) return false;
  ui.dialog = { kind: "unsentChoices", id: ui.card };
  // Asked from a key as well as a button: the focus comes back to where it was.
  ui.dialogOpener = placeOf(pressed || document.activeElement);
  return true;
}

function unsentWords() {
  const asks = unsentChoices();
  const names = [...new Set(asks.map((q) => nameOf(q.persona)))];
  const waits = `${listWords(names)} ${names.length === 1 ? "is" : "are"} still waiting for your ${asks.length === 1 ? "answer" : "answers"}`;
  return {
    title: asks.length === 1 ? "Send what you chose?" : `Send what you chose on ${asks.length} questions?`,
    text: `You chose on this card but have not sent it, and ${waits}. Send it now, drop what you chose, or stay on the card.`,
    yes: "Send and close",
    drop: "Drop and close",
    stay: "Stay on the card",
  };
}

/** Send and close: each answer goes as it stands. One that cannot go yet keeps the card open, with why. */
function sendBeforeClosing(orderID) {
  if (orderID !== ui.card) return;
  const asks = unsentChoices();
  const notReady = asks.find((q) => choicesOf(q).reason);
  if (notReady) return sendChoices(notReady);
  for (const q of asks) sendChoices(q);
  ACTIONS.shutCard();
}

/** Brings another card of the stack to the front, sliding in from the side it is on. */
function pageTo(item, direction) {
  ui.slide = direction > 0 ? "next" : "previous";
  openWaiting(item.key);
}

/** ⌘1 to ⌘4: on a decision card, its options (for a plan: Approve, Send back, Let it go, Set aside for later);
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
  // A Sign-in or Stuck card (waits.js).
  if (waitKey(record, n)) return true;
  if (n === 1 && record.report && record.order.status !== "running" && !ui.cardTask) {
    CARD_ACTIONS.gotIt(record.order.id);
    return true;
  }
  return false;
}

/** The card keys that stay as they are: ⌘1–⌘4, and ⌘Return to send. Returns whether the key was one of them. */
function cardKey({ code, key, metaKey, shiftKey, altKey, ctrlKey }) {
  if (!metaKey || altKey || ctrlKey || shiftKey || ui.dialog || ui.page || !showsCourt()) return false;
  const record = recordOf(ui.card);
  // A past card is read, never answered: no key answers the question it covers (reading.js).
  if (record && pastCardOnShow(record)) return false;
  const q = record && activeQuestion(record);
  if (/^Digit[1-4]$/.test(code)) return numberKey(Number(code.slice(5)));
  if (key === "Enter" && q?.kind === "choice") {
    sendChoices(q);
    return true;
  }
  return false;
}

/** The card commands whose keys the King can change (keys.js): the previous and next card, set the card aside for later,
    and moving the › on to its following question. Returns whether it did anything. */
function cardCommand(command) {
  if (ui.dialog || ui.page || !showsCourt()) return false;
  const record = recordOf(ui.card);
  const q = record && activeQuestion(record);
  if (command === "previousCard" || command === "nextCard") {
    if (!stack().length) return false;
    CARD_ACTIONS.pageCards(command === "nextCard" ? 1 : -1);
    return true;
  }
  if (command === "putAside" && record) {
    const items = stack();
    const front = frontIndex(items);
    if (front < 0) return false;
    CARD_ACTIONS.putAside(items[front].key);
    return true;
  }
  if (command === "nextQuestion" && q?.kind === "choice" && q.items.length > 1) {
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
