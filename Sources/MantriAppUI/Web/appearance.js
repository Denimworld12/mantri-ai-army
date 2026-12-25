"use strict";
/* How the window looks, as the King chose on Settings > Appearance: the
   letters for the window, for reading and for code; the width a card opens
   at, and whether a card made to fill the window stays that way; and a key
   that says what each state's colour and mark mean.

   The choices live in `looks` (motion.js), which the app keeps between
   launches (WindowMemory.swift). This file comes after motion.js and before
   window.js, which opens and closes the cards. */

/* ---------- Letters ---------- */

/** "MANTRI Deva" stays in every list, for the Devanagari letters of the court's own words. */
const FONT_CHOICES = {
  app: {
    property: "--sans",
    choices: {
      court: { name: "The court's own", stack: '"MANTRI Sans", "MANTRI Deva", system-ui, sans-serif' },
      system: { name: "This Mac's own", stack: 'system-ui, "MANTRI Deva", sans-serif' },
      rounded: { name: "Rounded", stack: 'ui-rounded, system-ui, "MANTRI Deva", sans-serif' },
      serif: { name: "With serifs", stack: 'ui-serif, Georgia, "MANTRI Deva", serif' },
    },
  },
  reading: {
    property: "--read",
    choices: {
      app: { name: "As the window", stack: "var(--sans)" },
      system: { name: "This Mac's own", stack: 'system-ui, "MANTRI Deva", sans-serif' },
      rounded: { name: "Rounded", stack: 'ui-rounded, system-ui, "MANTRI Deva", sans-serif' },
      serif: { name: "With serifs", stack: 'ui-serif, Georgia, "MANTRI Deva", serif' },
    },
  },
  code: {
    property: "--mono",
    choices: {
      court: { name: "The court's own", stack: '"MANTRI Mono", ui-monospace, monospace' },
      system: { name: "This Mac's own", stack: "ui-monospace, Menlo, monospace" },
      menlo: { name: "Menlo", stack: "Menlo, ui-monospace, monospace" },
    },
  },
};
/** The letters each choice starts with, as the app's own defaults are. */
const FONT_DEFAULTS = { app: "court", reading: "app", code: "court" };
looks.fonts = { ...FONT_DEFAULTS, ...(looks.fonts || {}) };

/** The stack of letters chosen for `kind`, or the default's when the choice is not one this page knows. */
const fontStack = (kind) => (FONT_CHOICES[kind].choices[looks.fonts[kind]] || FONT_CHOICES[kind].choices[FONT_DEFAULTS[kind]]).stack;

/** Puts the chosen letters on the whole page, and on the King's own terminal. */
function applyFonts() {
  for (const kind of Object.keys(FONT_CHOICES)) document.documentElement.style.setProperty(FONT_CHOICES[kind].property, fontStack(kind));
  if (typeof pane !== "undefined" && pane.term) {
    pane.term.options.fontFamily = fontStack("code");
    pane.fit?.fit();
  }
}
applyFonts();

/** The King chose the letters for `kind`: shown at once, and kept by the app. */
function chooseFont(kind, value) {
  if (!FONT_CHOICES[kind]?.choices[value] || looks.fonts[kind] === value) return;
  looks.fonts = { ...looks.fonts, [kind]: value };
  applyFonts();
  post("setFonts", { _0: looks.fonts });
}

/* ---------- The size a card opens at ---------- */

/** How wide a card opens. `full` fills the window, as the grow button on a card does. */
const CARD_SIZES = {
  narrow: "Narrow",
  standard: "Standard",
  wide: "Wide",
  full: "Filling the window",
};
if (!CARD_SIZES[looks.cardSize]) looks.cardSize = "standard";
looks.keepsCardsLarge = !!looks.keepsCardsLarge;

/** Whether the next card opens filling the window: always at that size, or because the last one was
    made to fill it and the King keeps cards large. */
const opensFull = (wasFull = false) => looks.cardSize === "full" || (looks.keepsCardsLarge && wasFull);

function chooseCardSize(value) {
  if (!CARD_SIZES[value] || looks.cardSize === value) return;
  looks.cardSize = value;
  // With no card open, the next one opens at the new size.
  if (!ui.card) ui.isCardFull = opensFull();
  post("setCardSize", { _0: value });
}

const APPEARANCE_ACTIONS = {
  toggleKeepsCardsLarge() {
    looks.keepsCardsLarge = !looks.keepsCardsLarge;
    post("setKeepsCardsLarge", { isOn: looks.keepsCardsLarge });
  },
};

/* ---------- The key to the states ---------- */

/** The colour of each kind of mark, by the class it is drawn with, in words. */
const COLOUR_WORDS = { warm: "Amber", cyan: "Blue", violet: "Violet", red: "Red", mute: "Grey" };

/** Every way the court shows a state, in the order the key lists them, with what it means.
    `look` is one of LOOK_MARKS (access.js); its colour is LOOK_COLOURS[look]. */
const STATE_KEY = [
  { look: "work", name: "At work", meaning: "A member is working on a task, or an order is under way." },
  { look: "wait", name: "Waiting", meaning: "Waiting its turn: in MANTRI's line, for earlier work, for a tool's allowance or a sign-in." },
  { look: "ask", name: "Needs you", meaning: "It needs your word: a question, a plan, or work held for your seal." },
  { look: "done", name: "Done", meaning: "Finished, or reported back to you." },
  { look: "fail", name: "Failed", meaning: "Ended with an error." },
  { look: "flag", name: "Gone quiet", meaning: "A session has said nothing for a long while; look in on it." },
  { look: "stop", name: "Stopped", meaning: "Stopped by you." },
  { look: "idle", name: "At rest", meaning: "Nothing in hand, or set aside for later." },
];

/** A colour of the page as it is drawn, such as "#7cd9ff". */
const colourValue = (colour) => getComputedStyle(document.documentElement).getPropertyValue(`--${colour}`).trim();

/** The key as the page has it: what the README's key must say too (AppearanceTests checks both). */
const stateKey = () =>
  STATE_KEY.map(({ look, name, meaning }) => {
    const colour = LOOK_COLOURS[look];
    return { look, name, meaning, shape: LOOK_MARKS[look], colour, colourName: COLOUR_WORDS[colour], hex: colourValue(colour) };
  });

/* ---------- The page ---------- */

function fontMenu(kind, label) {
  const options = Object.entries(FONT_CHOICES[kind].choices)
    .map(([value, { name }]) => `<option value="${value}" ${value === looks.fonts[kind] ? "selected" : ""}>${name}</option>`)
    .join("");
  return `<select data-font="${kind}" data-key="font-${kind}" aria-label="${label}">${options}</select>`;
}

function appearancePage() {
  const fontRow = (kind, setting, title, note) =>
    item(
      `<div class="item-row"><div class="words"><span>${title}</span><span class="note" style="font-family: ${escape(fontStack(kind))}">${note}</span></div>${fontMenu(kind, title)}</div>`,
      setting,
    );
  const sizes = Object.entries(CARD_SIZES)
    .map(([value, words]) => `<option value="${value}" ${value === looks.cardSize ? "selected" : ""}>${words}</option>`)
    .join("");
  const key = stateKey()
    .map(
      (row) =>
        `<li data-look="${row.look}"><span class="key-mark ${row.colour}">${statusMark(row.shape, row.colour)}</span><span class="words"><span>${row.name}</span><span class="note">${row.meaning}</span></span><span class="key-colour mono">${row.colourName} ${statusMarkName(row.shape)}</span></li>`,
    )
    .join("");
  return (
    group(
      "Letters",
      "",
      fontRow("app", "appFont", "The window", "Buttons, lists, names and settings") +
        fontRow("reading", "readingFont", "Reading", "Reports, answers and what members write") +
        fontRow("code", "codeFont", "Code", "Commands, paths, keys and your own terminal") +
        '<p class="note">Each choice shows at once, and is kept when the app opens again.</p>',
    ) +
    group(
      "Cards",
      "",
      item(
        `<div class="item-row"><div class="words"><span>Cards open</span><span class="note">How wide a card is when it opens</span></div><select data-card-size data-key="card-size" aria-label="Cards open">${sizes}</select></div>`,
        "cardSize",
      ) +
        item(
          `<div class="item-row"><div class="words"><span>Keep cards large</span><span class="note">Once you make a card fill the window, the next ones open that way too, until you make one smaller.</span></div>${toggle("toggleKeepsCardsLarge", "", "Keep cards large", looks.keepsCardsLarge)}</div>`,
          "keepsCardsLarge",
        ),
    ) +
    group(
      "What the colours mean",
      "",
      `<p>Each state has a colour and a mark, so the shape says what the colour says. They are the same on the orders, the tasks, the cards and a figure's details. In the court's own drawing a figure at rest glows a dim blue.</p><ul class="state-key" aria-label="What the colours mean">${key}</ul>`,
      "stateKey",
    )
  );
}

/** A mark's shape, in words. */
const MARK_WORDS = { dot: "dot", ring: "ring", diamond: "diamond", check: "tick", cross: "cross", triangle: "triangle", square: "square", dash: "dash" };
const statusMarkName = (shape) => MARK_WORDS[shape];
