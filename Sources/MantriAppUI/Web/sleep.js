"use strict";
/* Cards put to sleep until a chosen time.

   A card the King cannot answer now, and must not lose, can be put to sleep
   from its head: for an hour, until this evening, until the next morning, or
   until a time the King picks. It leaves the stack and comes back at that
   time, marked Back, with a chime and a notification. It comes back sooner if
   what it asks changes, because that is something new.

   What sleeps, and until when, is kept by the app (WindowMemory.swift), so a
   card asleep across a restart still comes back; one whose time passed while
   the app was closed comes back as soon as the court is heard. The fold of
   the "Awaits your word" list shows what sleeps, when each wakes, and a way to
   wake one now (cards.js).

   This file comes last, and names the window's parts only when it is called. */

/** The hours "this evening" and "the morning" stand for. */
const EVENING_HOUR = 18;
const MORNING_HOUR = 9;
const HOUR = 60 * 60 * 1000;
/** Wakes are looked for at least this often, so a Mac that slept, or a clock that was moved, is caught up. Tests shorten it. */
let sleepCheck = 60 * 1000;

/** The time now, for the choices and for waking. Tests set their own. */
let sleepNow = () => new Date();

/** The times a card can sleep until, counted from `now`: [{id, words, until}].
    "This evening" is offered only while it is at least an hour off, and before
    dawn the morning meant is this one. */
function sleepChoices(now = sleepNow()) {
  const at = (days, hour) => {
    const date = new Date(now);
    date.setDate(date.getDate() + days);
    date.setHours(hour, 0, 0, 0);
    return date;
  };
  const choices = [{ id: "hour", words: "For an hour", until: new Date(now.getTime() + HOUR) }];
  const evening = at(0, EVENING_HOUR);
  if (evening - now >= HOUR) choices.push({ id: "evening", words: "Until this evening", until: evening });
  const isBeforeDawn = at(0, MORNING_HOUR) - now >= HOUR;
  choices.push({
    id: "morning",
    words: isBeforeDawn ? "Until this morning" : "Until tomorrow morning",
    until: at(isBeforeDawn ? 0 : 1, MORNING_HOUR),
  });
  return choices;
}

const sleepDay = timeFormat({ weekday: "short", day: "numeric", month: "short" });
/** When a card wakes, said from `now`: "today at 6:00 PM", "tomorrow at 9:00 AM", "Fri 2 Jan at 9:00 AM". */
function sleepWhen(date, now = sleepNow()) {
  const midnight = (d) => new Date(d).setHours(0, 0, 0, 0);
  const days = Math.round((midnight(date) - midnight(now)) / (24 * HOUR));
  const time = clock(date);
  return days === 0 ? `today at ${time}` : days === 1 ? `tomorrow at ${time}` : `${sleepDay(date)} at ${time}`;
}

/** The input's own way of writing a time, in the Mac's time zone: "2026-12-19T18:00". */
function typedTime(date) {
  const two = (n) => String(n).padStart(2, "0");
  return `${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())}T${two(date.getHours())}:${two(date.getMinutes())}`;
}

/* ---------- Asleep, and awake again ---------- */

/** What sleeps and still waits on the King, soonest to wake first: [{key, stamp, until, title, pill, kind, orderID, persona}].
    A card whose question was answered or whose task moved on meanwhile has nothing left to wake to, and is not shown. */
function sleepingNow() {
  if (!court.isLoaded) return [];
  const items = waitingItems();
  return Object.entries(ui.sleeping)
    .filter(([key, s]) => (key.startsWith("order:") ? !!recordOf(s.orderID) && !ui.unread.includes(s.orderID) : items.some((i) => i.key === key && i.stamp === s.stamp)))
    .map(([key, s]) => ({ key, ...s }))
    .sort((a, b) => a.until - b.until);
}

/** Tells the app what sleeps, so it is there after a restart. */
const keepSleeping = () => post("keepSleeping", { cards: ui.sleeping });

/** Puts the card `key` of the stack to sleep until `until`. False when it no longer waits, or the time has passed. */
function putToSleep(key, until) {
  const item = waitingItems().find((i) => i.key === key);
  if (!item || !(until > sleepNow())) return false;
  ui.sleeping[key] = { stamp: item.stamp, until: until.getTime(), title: item.title, pill: item.pill, kind: item.kind, orderID: item.orderID, persona: item.persona };
  // A report not yet read waits as unread; asleep, it is not, until it wakes.
  if (key.startsWith("order:")) ui.unread = ui.unread.filter((id) => `order:${id}` !== key);
  delete ui.aside[key];
  delete ui.back[key];
  keepSleeping();
  toast(`Asleep until ${sleepWhen(until)}`);
  // The next card comes to the front, if there is one, as when a card is set aside.
  if (ui.card === item.orderID || isInThreadOf(ui.card, item.orderID)) {
    const next = stack()[0];
    if (next) openWaiting(next.key);
    // What was chosen on it sleeps with it, so closing asks nothing.
    else ACTIONS.shutCard();
  }
  scheduleWake();
  return true;
}

/** Wakes the card `key`: it is back in the stack, unseen and marked Back. Returns what waits, or null if nothing does now.
    One that changed while it slept is in the stack already, as something new. */
function wakeCard(key) {
  const s = ui.sleeping[key];
  if (!s) return null;
  delete ui.sleeping[key];
  const isReport = key.startsWith("order:");
  if (isReport && recordOf(s.orderID) && !ui.unread.includes(s.orderID)) ui.unread = [...ui.unread, s.orderID];
  const item = waitingItems().find((i) => i.key === key);
  if (!item || (!isReport && item.stamp !== s.stamp)) return null;
  ui.back[key] = item.stamp;
  delete ui.seen[key];
  return item;
}

/** Wakes every card whose time has come, and tells the King of those that are back. */
function wakeDue() {
  // What waits is known only once the court is heard; until then, it is looked for again shortly.
  if (!court.isLoaded) return scheduleWake(1000);
  const now = sleepNow().getTime();
  const due = Object.keys(ui.sleeping).filter((key) => ui.sleeping[key].until <= now);
  const back = due.map(wakeCard).filter(Boolean);
  if (due.length) keepSleeping();
  if (back.length) {
    tellBack(back);
    draw();
  }
  scheduleWake();
}

let wakeTimer = 0;
/** Looks for wakes again when the next card is due, or after `wait`; and at least every sleepCheck while any card sleeps. */
function scheduleWake(wait) {
  clearTimeout(wakeTimer);
  wakeTimer = 0;
  const times = Object.values(ui.sleeping).map((s) => s.until);
  if (wait === undefined) {
    if (!times.length) return;
    wait = Math.min(Math.max(Math.min(...times) - sleepNow().getTime(), 0), sleepCheck);
  }
  wakeTimer = setTimeout(wakeDue, wait);
}

/** Says what came back: a toast and the chime in the window, and a notification outside it.
    The first comes to the front, unless the King is in the middle of something. */
function tellBack(items) {
  toast(items.length === 1 ? `Back from sleep: ${items[0].title}` : `${items.length} cards back from sleep`);
  chime("waiting");
  for (const item of items) {
    const folder = (recordOf(item.orderID)?.order.workspacePath || "").split("/").filter(Boolean).pop();
    const title = item.title.length > 150 ? `${item.title.slice(0, 149)}…` : item.title;
    post("cardWoke", {
      title: folder ? `Back from sleep · ${folder}` : "Back from sleep",
      body: `${item.pill} from ${nameOf(item.persona)}: ${title}`,
      orderID: item.orderID,
      identifier: `woke:${item.key}`,
    });
  }
  const isBusy = ui.card || ui.draft || ui.page || ui.dialog || ui.member || ui.isAway;
  if (!isBusy) openWaiting(items[0].key);
}

/* ---------- The choice of when ---------- */

/** The dialog that puts the card `key` to sleep: the usual times, or one the King picks. */
function sleepDialog(key) {
  const item = waitingItems().find((i) => i.key === key);
  const now = sleepNow();
  const choices = sleepChoices(now)
    .map((c) => {
      const when = sleepWhen(c.until, now);
      return button("sleepUntil", `${key}|${c.until.getTime()}`, `<b>${c.words}</b> <span class="mute">${escape(when)}</span>`, {
        look: "button sleep-choice",
        name: `${c.words}: it wakes ${when}`,
      });
    })
    .join("");
  const later = new Date(now.getTime() + 2 * HOUR);
  later.setMinutes(0, 0, 0);
  const own =
    `<div class="sleep-own"><label for="sleep-time">Or a time you pick</label>` +
    `<input type="datetime-local" id="sleep-time" data-key="sleep-time" min="${typedTime(now)}" value="${typedTime(later)}">` +
    `${button("sleepAtPicked", key, "Sleep until then", { look: "button small" })}</div>`;
  const error = ui.sleepError ? `<p class="red" role="alert">${escape(ui.sleepError)}</p>` : "";
  return (
    `<div class="dialog sleep" role="dialog" aria-modal="true" aria-labelledby="dialog-title" aria-describedby="dialog-text">` +
    `<h2 id="dialog-title">Put this card to sleep</h2>` +
    `<p class="note" id="dialog-text">${item ? `${escape(item.title)}. ` : ""}It leaves the stack and comes back at the time you choose, or sooner if it changes.</p>` +
    `<div class="sleep-choices">${choices}</div>${own}${error}<footer>${button("cancel", "", "Cancel")}</footer></div>`
  );
}

/** Puts the card to sleep from the dialog, or says why it cannot. */
function sleepFromDialog(key, until) {
  if (!until || Number.isNaN(until.getTime()) || until <= sleepNow()) {
    ui.sleepError = "Pick a time that is still to come.";
    return;
  }
  ui.dialog = null;
  ui.sleepError = null;
  if (!putToSleep(key, until)) toast("That card no longer waits on you");
}

Object.assign(ACTIONS, {
  askToSleep(key) {
    ui.sleepError = null;
    ui.dialog = { kind: "sleepCard", id: key };
  },
  sleepUntil(value) {
    const cut = value.lastIndexOf("|");
    sleepFromDialog(value.slice(0, cut), new Date(Number(value.slice(cut + 1))));
  },
  sleepAtPicked(key) {
    const typed = withKey("sleep-time")?.value;
    sleepFromDialog(key, typed ? new Date(typed) : null);
  },
  wakeNow(key) {
    const item = wakeCard(key);
    keepSleeping();
    scheduleWake();
    if (item) openWaiting(key);
    else toast("That card no longer waits on you");
  },
  toggleAsleep() {
    ui.showsAsleep = !ui.showsAsleep;
  },
});

// What slept when the app last closed is looked for as soon as the court is heard.
scheduleWake();
