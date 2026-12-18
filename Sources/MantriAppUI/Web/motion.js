"use strict";
/* Motion and sound around the court's own scene: what each figure has under
   it, the short captions over MANTRI, the window's two chimes, the way a card
   comes, goes and changes height, and the badge that says the Mac asks for
   reduced motion.

   Words and sounds here are MANTRI's own. A chime is asked of the app, which
   plays it only while the King's Sounds switch is on (Chime.swift); the app
   keeps both choices between launches and gives them back as `launchLooks`.

   It comes after draw.js and before window.js; both call into it. */

/** The window's own choices, as the app kept them (WindowMemory.swift). */
const looks = { sounds: true, figureLabel: "doing", ...(window.launchLooks || {}) };

/* ---------- Under each figure ---------- */

/** What can be shown under each figure, in the order the menu lists them. */
const FIGURE_LABELS = {
  doing: "What it is doing",
  model: "Its model",
  key: "Its task key",
  title: "Its task's title",
  nothing: "Nothing",
};

/** The tool or model a figure's work runs on: what its task last ran on, or else what its member is set to run on. */
function modelOf(x) {
  if (member(x.persona).kind === "service") return "";
  const use = x.task && (x.record?.toolUses || []).findLast((u) => u.delegationID === x.task.id);
  if (use) return use.model || toolName(use.backend);
  const id = toolIDOf(x.persona);
  const tool = toolWithID(id);
  return tool?.chosenModel || tool?.defaultModel || toolName(id);
}

/** The lines under a figure, below its name, as the King chose. Its button's name says it all whatever is shown. */
function underFigure(x) {
  const line = (text, look = "") => (text ? `<span class="state under ${look}">${escape(text)}</span>` : "");
  switch (looks.figureLabel) {
    case "model":
      return line(modelOf(x), "mono");
    case "key":
      return line(x.task ? x.task.id.slice(0, 8) : "", "mono");
    case "title":
      return line(x.about);
    case "nothing":
      return "";
    default:
      return (x.word ? `<span class="state">${x.word} ${running(x.since)}</span>` : "") + (x.about ? `<span class="about">${escape(x.about)}</span>` : "");
  }
}

/* ---------- Captions over MANTRI ---------- */

/** A few words over the centre for each thing the court does, each fading after a moment. */
const Caption = (() => {
  const SHOWN = 3200; // ms a caption stays when nothing comes after it
  const NEXT = 1300; // ms before the next one waiting takes its place
  const WAITING = 3; // more than this waiting, and the oldest are let go
  const queue = [];
  let timer = 0;
  let current = null;

  /** Shows the next caption, or none. */
  function next() {
    clearTimeout(timer);
    current = queue.shift() ?? null;
    const el = $("#caption");
    if (!current) {
      el.hidden = true;
      el.replaceChildren();
      return;
    }
    const words = document.createElement("span");
    words.textContent = current;
    el.replaceChildren(words);
    el.hidden = false;
    placeCaption();
    timer = setTimeout(() => {
      if (queue.length) next();
      else timer = setTimeout(next, SHOWN - NEXT);
    }, NEXT);
  }

  return {
    /** Says `text` over the centre, after what is said there now. Not when nobody could see it. */
    say(text) {
      if (!court.isLoaded || !showsCourt() || ui.card || ui.page || document.hidden) return;
      queue.push(text);
      if (queue.length > WAITING) queue.splice(0, queue.length - WAITING);
      if (!current) next();
    },
    /** Lets every caption go: the court was covered or hidden. */
    clear() {
      queue.length = 0;
      if (current) next();
    },
    get words() {
      return current;
    },
  };
})();
const caption = (text) => Caption.say(text);

/** A task's summary, short enough for a caption. */
const shortly = (text, most = 34) => (text.length > most ? `${text.slice(0, most - 1).trimEnd()}…` : text);

/** Keeps the caption over the centre, clear of the top of the court's room. */
function placeCaption() {
  const el = $("#caption");
  if (!el || el.hidden) return;
  const { x, y, r } = Scene.shape;
  const top = Math.max(Scene.area.y + 4, y - r * 1.2 - el.offsetHeight);
  el.style.transform = `translate(${(x - el.offsetWidth / 2).toFixed(1)}px,${top.toFixed(1)}px)`;
}

/** The caption for a task that started or ended. */
function taskCaption(task) {
  const who = nameOf(task.persona);
  const said = {
    running: `Gave ${who}: ${shortly(task.summary)}`,
    completed: `${who} handed back its work`,
    failed: `${who} did not finish`,
    stopped: `${who} was stopped`,
  }[task.status];
  if (said) caption(said);
}

/* ---------- Sounds ---------- */

/** What waited on the King at the last drawing, by key; null until the court is first drawn. */
let heardWaiting = null;
/** The sound due at the next drawing: "merged" outranks "waiting", and one is played at most for each drawing. */
let chimeDue = null;

/** Asks for a sound at the next drawing. */
function chime(kind) {
  if (kind === "merged" || !chimeDue) chimeDue = kind;
}

/** Everything that waits on the King now: questions and plans, sessions gone quiet, reports not yet
    read, work held to merge and GitHub actions waiting for a click. */
function waitingKeys() {
  return new Set([
    ...waitingItems().map((i) => `${i.key}|${i.stamp}`),
    ...court.waitingMerges.map((m) => `merge:${m.delegationID}|${m.problem || ""}`),
    ...waitingActions().map((a) => `action:${a.id}`),
  ]);
}

/** With every drawing: a chime when something has come to wait on the King since the last.
    What was already waiting when the court was first heard is not new. */
function ringIfDue() {
  const now = waitingKeys();
  if (heardWaiting && [...now].some((key) => !heardWaiting.has(key))) chime("waiting");
  heardWaiting = now;
  if (chimeDue) post("chime", { _0: chimeDue });
  chimeDue = null;
}

/* ---------- A card coming, going and changing ---------- */

/** The window's styles, for the card that drops away: it is drawn apart from the page, so nothing finds it. */
let ghostSheet = null;
function ghostStyles() {
  if (!ghostSheet) {
    ghostSheet = new CSSStyleSheet();
    const rules = [...document.styleSheets].flatMap((sheet) => [...sheet.cssRules].map((rule) => rule.cssText));
    ghostSheet.replaceSync(rules.filter((rule) => !rule.startsWith("@font-face") && !rule.startsWith("@import")).join("\n"));
  }
  return ghostSheet;
}

/** How long a closed card takes to drop away. */
const DROP_TIME = 260;

/** A card is closing: a likeness of it drops away and fades, where nothing can reach or read it. */
function cardLeaves(room) {
  const card = room.querySelector(".card");
  if (!card || Scene.isStill || document.hidden) return;
  const scrolled = card.querySelector("#card-scroll")?.scrollTop || 0;
  const host = document.createElement("div");
  host.className = "card-leaving";
  host.setAttribute("aria-hidden", "true");
  host.inert = true;
  const shadow = host.attachShadow({ mode: "open" });
  try {
    shadow.adoptedStyleSheets = [ghostStyles()];
  } catch {
    // A sheet half built when it threw is not kept, so the next card does not drop away unstyled.
    ghostSheet = null;
    // Without the window's styles the likeness would look wrong: the card just goes, as it did before.
    return;
  }
  const likeness = room.cloneNode(false);
  likeness.append(card.cloneNode(true));
  likeness.firstElementChild.classList.remove("rises", "slides-next", "slides-previous");
  likeness.firstElementChild.classList.add("drops");
  shadow.append(likeness);
  $("#app").append(host);
  const scroll = shadow.querySelector("#card-scroll");
  if (scroll) scroll.scrollTop = scrolled;
  setTimeout(() => host.remove(), DROP_TIME + 40);
}

/** A card took the place of another: it is drawn whole first, then grows or shrinks from the other's height to its own. */
function cardHeightEases(card, from) {
  if (!card || !from || Scene.isStill || document.hidden || ui.isCardFull) return;
  const to = card.offsetHeight;
  if (Math.abs(to - from) < 2) return;
  card.animate([{ height: `${from}px`, overflow: "hidden" }, { height: `${to}px`, overflow: "hidden" }], {
    duration: 320,
    easing: "cubic-bezier(0.2, 0.7, 0.2, 1)",
  });
}

/* ---------- Reduced motion ---------- */

const STILL_WORDS =
  "Reduce Motion is on in this Mac's settings, so the court holds still: figures stay in place, and cards and captions come and go without moving. To see the court move, turn it off in System Settings, Accessibility, Display.";

/** A badge in the top bar while the Mac asks for reduced motion, which says what it changes. */
function stillBadge() {
  if (!prefersStillness.matches) return "";
  return `<span class="still-badge" tabindex="0" role="note" data-key="still-badge" aria-label="Reduced motion. ${escape(STILL_WORDS)}" data-tip="${escape(STILL_WORDS)}">${statusMark("square", "mute")}Reduced motion</span>`;
}

/* ---------- The settings ---------- */

/** The Sounds switch and the menu of what shows under each figure, on the General page. */
function courtLooksGroup() {
  const options = Object.entries(FIGURE_LABELS)
    .map(([value, words]) => `<option value="${value}" ${value === looks.figureLabel ? "selected" : ""}>${words}</option>`)
    .join("");
  return group(
    "Sound and the court",
    "",
    item(
      `<div class="item-row"><div class="words"><span>Sounds</span><span class="note">A soft chime when something comes to wait on you, and another when work is merged.</span></div>${toggle("toggleSounds", "", "Sounds", looks.sounds)}</div>`,
      "sounds",
    ) +
      item(
        `<div class="item-row"><div class="words"><span>Under each figure</span><span class="note">What the court shows under each member's name</span></div><select data-figure-label data-key="figure-label" aria-label="Under each figure">${options}</select></div>`,
        "figureLabel",
      ),
  );
}

const MOTION_ACTIONS = {
  toggleSounds() {
    looks.sounds = !looks.sounds;
    post("setSounds", { isOn: looks.sounds });
    // Turned on, it is heard once, so the King knows what to listen for.
    if (looks.sounds) chime("waiting");
    toast(looks.sounds ? "Sounds on" : "Sounds off");
  },
};

/** The King chose what shows under each figure. */
function chooseFigureLabel(value) {
  if (!FIGURE_LABELS[value] || looks.figureLabel === value) return;
  looks.figureLabel = value;
  post("setFigureLabel", { _0: value });
}
