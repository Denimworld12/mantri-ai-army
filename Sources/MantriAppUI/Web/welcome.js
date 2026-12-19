"use strict";
/* Welcoming a new King, and keeping the court from showing everything at once.

   - The court tour: a few steps, each lighting one real part of the window and
     saying what it is for. It comes by itself the first time the court is on
     show, can be put by at any step (Skip, or Escape), and Help > Court Tour
     takes it again. It stands in front as a dialog, kind "tour" (settings.js
     draws it, from `drawTour` here).
   - A note the first time a member of the court takes up work, said once.
   - Later features: Find past work and the chronicle stay out of sight until
     FEATURES_AFTER tasks have been finished, and are then introduced once.
   - What changed: after an update, a note of what is new in this version,
     once; Help > What Changed shows it again.

   What the King has seen is kept by the app (WelcomeMemory in Welcome.swift),
   which hands it to the page as `launchWelcome` before the page's scripts run.
   Loaded after window.js, whose ACTIONS it adds to. */

/** How many tasks the court finishes before the later features are brought out. */
const FEATURES_AFTER = 3;

/** The features that wait until the King has seen the court finish some work. The ids are
    `WelcomeMemory.laterFeatures` in Welcome.swift. */
const FEATURES = [
  {
    id: "findPastWork",
    name: "Find past work",
    keys: () => keyOf("findPastWork"),
    text: "Look through every order, report and task the court has finished, by any word in it.",
  },
  {
    id: "chronicle",
    name: "The chronicle",
    keys: () => "⌃⌘3",
    text: "Read an order's whole exchange in one place, day by day, with each decision you made on it. It is the third way to show the court, beside List and Card.",
  },
];

/** What the King has seen: {tourSeen, firstWorkSeen, introduced, seenVersion}, and the version running now. */
const welcome = {
  tourSeen: true,
  firstWorkSeen: true,
  introduced: FEATURES.map((f) => f.id),
  seenVersion: null,
  version: "",
  ...(window.launchWelcome || {}),
};

/** What is new in this version, in a few lines. Written for each release. */
const WHAT_CHANGED = [
  "A short tour of the court for a new King, and a note the first time a member takes up work. Help in the menu bar takes the tour again.",
  "Each task's record has a timeline of where its time went, and one history of everything said and done on it.",
  "One page shows every member at work, live: open it from the head of the Orders panel.",
  "An approved plan can be split into tasks that wait on one another, with lines between them on the court.",
  "The activity log reads more cleanly, and a figure and its task's row light up together.",
];

function keepWelcome() {
  const { tourSeen, firstWorkSeen, introduced, seenVersion } = welcome;
  post("keepWelcome", { _0: { tourSeen, firstWorkSeen, introduced, seenVersion } });
}

/* ---------- Later features ---------- */

const finishedTasks = () => court.records.reduce((n, r) => n + r.delegations.filter((t) => t.status === "completed").length, 0);
/** Whether a later feature is out: introduced already, or ready to be. */
const hasFeature = (id) => welcome.introduced.includes(id) || finishedTasks() >= FEATURES_AFTER;
/** The later features that are ready and have not been introduced. */
const featuresToIntroduce = () => (finishedTasks() >= FEATURES_AFTER ? FEATURES.filter((f) => !welcome.introduced.includes(f.id)) : []);
/** Whether a command is there to be used: one for a later feature only once the feature is out. */
const isCommandOut = (id) => !FEATURES.some((f) => f.id === id) || hasFeature(id);
/** The menu bar's commands left out of it until their feature is out. */
const hiddenCommands = () => (hasFeature("findPastWork") ? [] : ["findPastWork"]);
/** Why a feature that is not out yet cannot be used, for the command search. */
const NOT_YET = `This comes once the court has finished ${FEATURES_AFTER} tasks.`;

/* ---------- The court tour ---------- */

/** ", or with" the keys the King has for a command now, or nothing when it has none. */
const orWith = (id) => (keyOf(id) ? `, or with ${keyOf(id)}` : "");

/** Each step: the part of the window it lights, and what it says of it. */
const TOUR = [
  {
    at: () => $("#bodies"),
    title: "Your court",
    text: () =>
      "MANTRI sits at the centre, with the court around: ACHARYA reads and plans, SENAPATI builds, SARATHI keeps watch on the work and DOOT brings you word. Each figure shows what its member is doing; press one to see more.",
  },
  {
    at: () => $("#order-box"),
    title: "Your order",
    text: () =>
      "Write what you want done and press Return. MANTRI answers you, or hands the work to the court and reports back. You can give another order while one is at work.",
  },
  {
    at: () => $("#orders .panel-head"),
    title: "Every order",
    text: () => `The Orders panel lists each order and the tasks given out for it. Open it from its head${orWith("toggleOrders")}.`,
  },
  {
    at: () => $("#activity .panel-head"),
    title: "Each step",
    text: () => `Activity follows the court's steps on the order on show, line by line. Open it from its head${orWith("toggleActivity")}.`,
  },
  {
    at: () => $("#bar .view-switch"),
    title: "Ways to look",
    text: () =>
      hasFeature("chronicle")
        ? "Show the court as the list, as one card in front, or as an order's whole chronicle."
        : "Show the court as the list, or with one order's card in front.",
  },
  {
    at: () => withKey("findCommand:", $("#bar")),
    title: "Find anything",
    text: () => `Every command, setting and order can be found by name here${orWith("commandSearch")}.`,
  },
  {
    at: () => withKey("openPage:general", $("#bar")),
    title: "Settings",
    text: () => "Tools and accounts, sounds, keys and the rest. Help in the menu bar takes this tour again, and says what changed after each update.",
  },
];

/** The tour can stand in front: the court is on show and nothing else is open over it. */
const canTour = () => court.isLoaded && showsCourt() && !ui.dialog && !ui.page && !ui.search && !finder.isOpen && !sent.view;

function startTour() {
  ui.dialogOpener = placeOf(document.activeElement);
  ui.dialog = { kind: "tour", step: 0 };
}

/** The first time the court is on show, with nothing else in front, the tour begins by itself. */
function startTourIfDue() {
  if (!welcome.tourSeen && !ui.card && canTour()) startTour();
}

function endTour() {
  ui.dialog = null;
  if (welcome.tourSeen) return;
  welcome.tourSeen = true;
  keepWelcome();
}

/** Draws the tour's step in `el` (#scrim): a light on the part it is about, and its words beside it. */
function drawTour(el, wasHidden) {
  const at = ui.dialog.step;
  const step = TOUR[at];
  const isLast = at === TOUR.length - 1;
  const text = step.text();
  const next = isLast ? "end" : String(at + 1);
  el.classList.add("touring");
  put(
    el,
    `<div class="tour-spot" aria-hidden="true"></div>` +
      `<div class="dialog tour" role="dialog" aria-modal="true" aria-labelledby="tour-count tour-title" aria-describedby="tour-text">` +
      `<p class="caps" id="tour-count">Court tour · ${at + 1} of ${TOUR.length}</p><h2 id="tour-title">${escape(step.title)}</h2><p class="note" id="tour-text">${escape(text)}</p>` +
      `<footer>${button("skipTour", "", "Skip the tour", { look: "text-button" })}<span class="spacer"></span>${at ? button("tourStep", String(at - 1), "Back") : ""}${button("tourStep", next, isLast ? "Done" : "Next", { look: "button main" })}</footer></div>`,
  );
  placeTour(el, step.at());
  if (wasHidden || el.tourAt !== at) {
    el.tourAt = at;
    withKey(`tourStep:${next}`, el)?.focus();
    tell(`Court tour, ${at + 1} of ${TOUR.length}. ${step.title}. ${text}`);
  }
}

/** Puts the light round `target`, and the step's words beside it: below it, or above when there is no room below. */
function placeTour(el, target) {
  const spot = el.querySelector(".tour-spot");
  const box = el.querySelector(".tour");
  const app = $("#app").getBoundingClientRect();
  const r = target?.checkVisibility() ? target.getBoundingClientRect() : null;
  const pad = 6;
  const lit = r?.width
    ? { left: r.left - app.left - pad, top: r.top - app.top - pad, width: r.width + 2 * pad, height: r.height + 2 * pad }
    : { left: app.width / 2, top: app.height / 2, width: 0, height: 0 };
  Object.assign(spot.style, { left: `${lit.left}px`, top: `${lit.top}px`, width: `${lit.width}px`, height: `${lit.height}px` });
  spot.classList.toggle("none", !r?.width);
  const w = box.offsetWidth;
  const h = box.offsetHeight;
  const gap = 12;
  let top = lit.top + lit.height + gap;
  if (top + h > app.height - 8) top = lit.top - h - gap;
  // A part as tall as the window has its words over its middle.
  if (top < 8) top = Math.max(8, lit.top + lit.height / 2 - h / 2);
  const left = Math.min(Math.max(8, lit.left + lit.width / 2 - w / 2), app.width - w - 8);
  Object.assign(box.style, { left: `${left}px`, top: `${top}px` });
}

/* ---------- Notes ---------- */

/** A task a member is at work on now. The note waits for one: a task that has already ended is not being taken up. */
function firstWork() {
  for (const record of court.records) for (const task of record.delegations) if (task.status === "running") return { record, task };
  return null;
}

/** The notes due now, each {id, title, body, ways}: `body` is HTML, `ways` its buttons. */
function dueNotes() {
  if (!showsCourt()) return [];
  const notes = [];
  // A copy built from source has no version, and so nothing changed since one.
  if (ui.showsWhatChanged || (welcome.version && welcome.seenVersion !== welcome.version)) {
    notes.push({
      id: "whatChanged",
      title: welcome.version ? `What changed in ${welcome.version}` : "What changed",
      body: `<ul>${WHAT_CHANGED.map((line) => `<li>${escape(line)}</li>`).join("")}</ul>`,
      spoken: WHAT_CHANGED.join(" "),
      ways: [["noteRead", "whatChanged", "Got it"]],
    });
  }
  const features = featuresToIntroduce();
  if (features.length) {
    notes.push({
      id: "features",
      title: `New for you, now the court has finished ${plural(finishedTasks(), "task")}`,
      body: `<ul>${features.map((f) => `<li><strong>${escape(f.name)}</strong>${f.keys() ? ` <kbd>${escape(f.keys())}</kbd>` : ""}. ${escape(f.text)}</li>`).join("")}</ul>`,
      spoken: features.map((f) => `${f.name}${f.keys() ? `, ${f.keys()}` : ""}. ${f.text}`).join(" "),
      ways: [["noteRead", "features", "Got it"]],
    });
  }
  const first = !welcome.firstWorkSeen && firstWork();
  if (first) {
    const who = nameOf(first.task.persona);
    const text = `${who} has taken up "${first.task.summary}". Each member works in a session of its own while MANTRI waits for its report; you can keep giving orders meanwhile. Its figure shows what it is doing, and its work can be opened from the figure or the Orders panel.`;
    notes.push({
      id: "firstWork",
      title: "A member of the court is at work",
      body: `<p>${escape(text)}</p>`,
      spoken: text,
      ways: [
        ["openFirstWork", `${first.record.order.id}|${first.task.id}`, "Open its work"],
        ["noteRead", "firstWork", "Got it"],
      ],
    });
  }
  return notes;
}

/** Notes said aloud already in this page's life, so each is said once as it comes. */
const toldNotes = new Set();

function drawWelcome() {
  const el = $("#welcome");
  const notes = ui.page || ui.dialog ? [] : dueNotes();
  el.hidden = !notes.length;
  put(
    el,
    notes
      .map(
        (n) =>
          `<section class="welcome-note" data-note="${n.id}" aria-labelledby="note-${n.id}"><h2 id="note-${n.id}">${escape(n.title)}</h2>${n.body}<footer><span class="spacer"></span>${n.ways
            .map(([action, value, label], i) => button(action, value, label, { look: i === n.ways.length - 1 ? "button main small" : "button small" }))
            .join("")}</footer></section>`,
      )
      .join(""),
  );
  for (const n of notes) {
    if (toldNotes.has(n.id)) continue;
    toldNotes.add(n.id);
    tell(`${n.title}. ${n.spoken}`);
  }
  for (const id of toldNotes) if (!notes.some((n) => n.id === id)) toldNotes.delete(id);
  if (ui.focusNote) {
    const note = el.querySelector(`[data-note="${ui.focusNote}"]`);
    ui.focusNote = null;
    note?.querySelector("footer .main")?.focus();
  }
}

/* ---------- What the menu bar's Help asks ---------- */

/** Help > Court Tour: the tour again, over the court with nothing open on it. */
function takeTour() {
  Object.assign(ui, { page: null, card: null, cardOpener: null, member: null });
  closeFinder();
  if (canTour()) startTour();
}

/** Help > What Changed: the note again, with the focus on it. */
function showWhatChanged() {
  Object.assign(ui, { page: null, member: null, showsWhatChanged: true, focusNote: "whatChanged" });
}

Object.assign(ACTIONS, {
  tourStep(value) {
    if (value === "end") endTour();
    else if (ui.dialog?.kind === "tour") ui.dialog.step = Math.max(0, Math.min(TOUR.length - 1, Number(value)));
  },
  skipTour() {
    endTour();
  },
  noteRead(id) {
    if (id === "whatChanged") {
      ui.showsWhatChanged = false;
      if (welcome.version) welcome.seenVersion = welcome.version;
    } else if (id === "features") welcome.introduced = [...new Set([...welcome.introduced, ...featuresToIntroduce().map((f) => f.id)])];
    else if (id === "firstWork") welcome.firstWorkSeen = true;
    keepWelcome();
  },
  openFirstWork(value) {
    ACTIONS.noteRead("firstWork");
    ACTIONS.openWork(value);
  },
});
