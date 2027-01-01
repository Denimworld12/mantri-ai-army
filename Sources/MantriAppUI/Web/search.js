"use strict";
/* Command search (⌘K): one box that finds every command in the window, with
   the keys that do it, every settings page and every order. A command that
   cannot be used now is still found, greyed, with the reason beside it.

   It stands in front of everything as a modal <dialog>, so the rest of the
   window cannot be reached while it is open. What is typed lives in
   `ui.search`; the list under the box is drawn again from it each time. */

/** Why a command cannot be used while the court is not on show. */
const NOT_READY = "MANTRI's tool is not ready yet. The setup screen says what it needs.";
/** Why the court cannot be drawn larger or smaller now: as its keys, only while the court itself is on show. */
const courtViewWhy = () =>
  !showsCourt() ? NOT_READY : ui.page ? "Settings is open. Go back to the court first." : ui.card ? "A card is open over the court. Close it first." : null;

/** Every command the search knows, in the order they are listed. `keys` is
    what the King presses, as macOS writes it, for a key that stays as it is; a
    command whose key can change has it from keys.js. `words` are other words it is
    found by; `why` says why it cannot be used now, or null when it can; `isShown`
    keeps one that only makes sense now and then out of the list. A command of
    the menu bar runs through `runCommand`, so it is used exactly when its menu
    item can be. */
const COMMANDS = [
  {
    id: "newOrder",
    name: () => "New order",
    words: "write give type box",
    why: () => (showsCourt() ? null : NOT_READY),
    run: () => runCommand("newOrder"),
  },
  {
    id: "orderBox",
    name: () => "Go to the order box",
    words: "write give type focus",
    why: () => (showsCourt() ? null : NOT_READY),
    run: () => runCommand("orderBox"),
  },
  {
    id: "findPastWork",
    name: () => "Find past work…",
    words: "search history reports tasks old earlier",
    isShown: () => hasFeature("findPastWork"),
    why: () => (!showsCourt() ? NOT_READY : hasFeature("findPastWork") ? null : NOT_YET),
    run: () => runCommand("findPastWork"),
  },
  {
    id: "terminal",
    name: () => (pane.isOpen ? "Hide your terminal" : "Open your terminal"),
    words: "shell console command line zsh",
    why: () => null,
    run: () => runCommand("terminal"),
  },
  {
    id: "stopOrder",
    name: () => "Stop order",
    words: "cancel halt end",
    why: stopOrderBlocker,
    run: () => runCommand("stopOrder"),
  },
  {
    id: "copyReport",
    name: () => "Copy report",
    words: "clipboard",
    why: () => {
      if (ui.page) return "Settings is open. Go back to the court first.";
      const record = recordOf(ui.card);
      if (!record) return "No card is open. Open an order's card first.";
      return shownReport(record) ? null : "This order has no report yet.";
    },
    run: () => ACTIONS.copyReport(ui.card),
  },
  {
    id: "closeCard",
    name: () => "Close the card",
    keys: "Esc",
    words: "order report",
    isShown: () => !!recordOf(ui.card) && !ui.page,
    why: () => null,
    run: () => ACTIONS.closeCard(),
  },
  {
    id: "resizeCard",
    name: () => (ui.isCardFull ? "Make the card smaller" : "Fill the window with the card"),
    words: "grow shrink bigger smaller size",
    isShown: () => !!recordOf(ui.card) && !ui.page,
    why: () => null,
    run: () => ACTIONS.resizeCard(),
  },
  {
    id: "toggleThread",
    name: () => (ui.foldsThread ? "Open the proceedings" : "Fold the proceedings"),
    words: "thread talk collapse hide show card",
    isShown: canFoldThread,
    why: () => null,
    run: () => ACTIONS.toggleThread(),
  },
  ...VIEWS.map((v) => ({
    id: `view-${v.id}`,
    name: () => ({ list: "Show the list", card: "Show the card", chronicle: "Read the chronicle" })[v.id],
    keys: v.keys,
    words: { list: "view close awaits", card: "view stack open order", chronicle: "view whole exchange conversation history read full day decisions" }[v.id],
    isShown: () => shownViews().includes(v),
    why: () => {
      if (!showsCourt()) return NOT_READY;
      if (ui.page) return "Settings is open. Go back to the court first.";
      return v.id === "list" || viewOrder() ? null : "There is no order to show yet.";
    },
    run: () => ACTIONS.showView(v.id),
  })),
  {
    id: "chooseFolder",
    name: () => "Choose folder…",
    words: "working folder open project change",
    why: () => (!showsCourt() ? NOT_READY : runningRecords().length ? "The working folder cannot change while an order is running." : null),
    run: () => runCommand("chooseFolder"),
  },
  {
    id: "keptFolders",
    name: () => "Kept folders…",
    words: "kept aside worktrees branches",
    why: () => (!showsCourt() ? NOT_READY : court.keptWorktrees.length ? null : "No task folder is kept aside."),
    run: () => runCommand("keptFolders"),
  },
  {
    id: "toggleActivity",
    name: () => (panelsOpen().activity ? "Hide the Activity panel" : "Show the Activity panel"),
    words: "log lines what happened",
    why: () => (showsCourt() ? null : NOT_READY),
    run: () => ACTIONS.toggleActivity(),
  },
  {
    id: "toggleOrders",
    name: () => (panelsOpen().orders ? "Hide the Orders panel" : "Show the Orders panel"),
    words: "list recent",
    why: () => (showsCourt() ? null : NOT_READY),
    run: () => ACTIONS.toggleOrders(),
  },
  {
    id: "hold",
    name: () => (ui.isHeld ? "Let the court move" : "Hold the court still"),
    words: "pause play motion animation stop moving",
    why: () => null,
    run: () => ACTIONS.hold(),
  },
  {
    id: "zoomIn",
    name: () => "Draw the court larger",
    words: "zoom in bigger closer magnify",
    why: courtViewWhy,
    run: () => ACTIONS.zoomIn(),
  },
  {
    id: "zoomOut",
    name: () => "Draw the court smaller",
    words: "zoom out further shrink",
    why: courtViewWhy,
    run: () => ACTIONS.zoomOut(),
  },
  {
    id: "zoomReset",
    name: () => "The whole court in view again",
    words: "zoom reset fit centre center actual size",
    why: courtViewWhy,
    run: () => ACTIONS.zoomReset(),
  },
  {
    id: "dismissAll",
    name: () => "Dismiss all notices",
    words: "clear notices",
    isShown: () => court.notices.length > 0,
    why: () => null,
    run: () => ACTIONS.dismissAll(),
  },
  {
    id: "checkAgain",
    name: () => "Check the tools again",
    words: "refresh readiness sign in accounts claude codex copilot",
    why: () => (isChecking() ? "The tools are being checked now." : null),
    run: () => ACTIONS.checkAgain(),
  },
  {
    id: "sounds",
    name: () => (looks.sounds ? "Turn sounds off" : "Turn sounds on"),
    words: "chime sound audio bell mute quiet",
    why: () => null,
    run: () => ACTIONS.toggleSounds(),
  },
  {
    id: "nextRegion",
    name: () => "Go to the next part of the window",
    words: "region panel move focus jump f6 keyboard",
    why: () => null,
    run: () => moveRegion(1),
  },
  {
    id: "previousRegion",
    name: () => "Go to the previous part of the window",
    words: "region panel move focus jump f6 keyboard back",
    why: () => null,
    run: () => moveRegion(-1),
  },
  {
    id: "tools",
    name: () => "Settings…",
    words: "preferences tools accounts",
    why: () => null,
    run: () => runCommand("tools"),
  },
  {
    id: "tour",
    name: () => "Take the court tour",
    words: "help welcome guide start introduction learn",
    why: () => (showsCourt() ? null : NOT_READY),
    run: () => runCommand("tour"),
  },
  {
    id: "whatChanged",
    name: () => "What changed in this version",
    words: "help new update release latest changes",
    why: () => (showsCourt() ? null : NOT_READY),
    run: () => runCommand("whatChanged"),
  },
];

/** Why Stop order cannot be used now, in the words of the order it would act on. Null when it can. */
function stopOrderBlocker() {
  if (!showsCourt()) return NOT_READY;
  if (orderToStop()) return null;
  if (ui.page) return "Settings is open. Go back to the court to stop an order.";
  const card = recordOf(ui.card);
  if (card) return "The order on this card is not running.";
  const count = runningRecords().length;
  if (!count) return "No order is running.";
  return `${plural(count, "order")} are running. Open the card of the one to stop.`;
}

/** How many orders are found when nothing is typed, and at most when something is. */
const RECENT_FOUND = 5;
const MOST_FOUND = 30;

/** Lower case, no accents, and one kind of quote, so "don't" finds "don’t". */
const plainWords = (text) =>
  String(text)
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .replace(/[‘’‚‛′]/g, "'")
    .replace(/[“”„‟″]/g, '"')
    .toLowerCase();

/** How well `name` (and its other `words`) matches what is typed: lower is better, null is no match.
    Every word typed must be found; one at the start of a word of the name counts most. */
function matchOf(typed, name, words = "") {
  const wanted = plainWords(typed).split(/\s+/).filter(Boolean);
  if (!wanted.length) return 0;
  const title = plainWords(name);
  const all = `${title} ${plainWords(words)}`;
  let score = 0;
  for (const word of wanted) {
    if (!all.includes(word)) return null;
    const at = title.indexOf(word);
    score += at === 0 ? 0 : at > 0 && /[^a-z0-9]/.test(title[at - 1]) ? 1 : at > 0 ? 2 : 3;
  }
  return score;
}

/** What the search finds for what is typed, in groups, each found thing as
    {id, group, name, detail, keys, why, run}. */
function found(typed) {
  const byMatch = (list) =>
    list
      .map((thing, i) => ({ thing, i, score: matchOf(typed, thing.name, thing.words) }))
      .filter((f) => f.score !== null)
      .sort((a, b) => a.score - b.score || a.i - b.i)
      .map((f) => f.thing);
  const commands = COMMANDS.filter((c) => !c.isShown || c.isShown()).map((c) => ({
    id: `command:${c.id}`,
    group: "Commands",
    name: c.name(),
    words: c.words,
    keys: KEY_COMMAND[c.id] ? keyOf(c.id) : c.keys,
    why: c.why(),
    run: c.run,
  }));
  const pages = Object.entries(PAGES).map(([id, page]) => ({
    id: `page:${id}`,
    group: "Settings",
    name: `Settings: ${page.title}`,
    words: "preferences",
    why: null,
    run: () => ACTIONS.openPage(id),
  }));
  const orders = [...court.records].reverse().map((record) => {
    const { order } = record;
    const created = toDate(order.createdAt);
    return {
      id: `order:${order.id}`,
      group: "Orders",
      name: order.text,
      detail: `${orderState(record).word} · ${isToday(created) ? clock(created) : dayAndClock(created)}`,
      words: "order card report",
      why: null,
      run: () => {
        ACTIONS.openCard(order.id);
        // Closing the card goes back to where the King was before the search.
        ui.cardOpener = placeOf(document.activeElement);
      },
    };
  });
  const isTyped = !!typed.trim();
  const saved = savedFound();
  return [
    ...byMatch(commands),
    ...byMatch(pages),
    ...(isTyped ? byMatch(saved) : saved.slice(0, RECENT_FOUND)),
    ...(isTyped ? byMatch(orders).slice(0, MOST_FOUND) : orders.slice(0, RECENT_FOUND)),
  ];
}

/* ---------- Drawing ---------- */

/** The keys as a screen reader names them, for `aria-keyshortcuts`. */
const KEY_NAMES = { "⌘": "Meta", "⇧": "Shift", "⌥": "Alt", "⌃": "Control" };
const REST_NAMES = { ".": "Period", ",": "Comma", "↩": "Enter", "⌫": "Backspace", "↑": "ArrowUp", "↓": "ArrowDown", "←": "ArrowLeft", "→": "ArrowRight" };
function spokenKeys(keys) {
  if (keys === "Esc") return "Escape";
  const mods = [...keys].filter((c) => KEY_NAMES[c]);
  const rest = [...keys].filter((c) => !KEY_NAMES[c]).join("");
  return [...mods.map((c) => KEY_NAMES[c]), REST_NAMES[rest] || rest].join("+");
}

function foundRow(thing, index) {
  const isChosen = thing.id === ui.search.chosen;
  const keys = thing.keys ? `<kbd>${escape(thing.keys)}</kbd>` : "";
  const detail = thing.why
    ? `<span class="why">${escape(thing.why)}</span>`
    : thing.detail
      ? `<span class="mono detail">${escape(thing.detail)}</span>`
      : "";
  const more = thing.keys ? ` aria-keyshortcuts="${escape(spokenKeys(thing.keys))}"` : "";
  return `<div class="found" role="option" id="found-${index}" data-found="${escape(thing.id)}" aria-selected="${isChosen}" aria-disabled="${!!thing.why}"${more}><span class="words"><span class="clip">${escape(thing.name)}</span>${detail}</span>${keys}</div>`;
}

/** The search's list, and its dialog opened or closed to match `ui.search`. */
function drawSearch() {
  const dialog = $("#search");
  if (!ui.search) {
    if (dialog.open) closeSearch();
    return;
  }
  if (!dialog.open) {
    dialog.showModal();
    $("#search-text").value = ui.search.typed;
  }
  const things = found(ui.search.typed);
  if (!things.some((t) => t.id === ui.search.chosen)) ui.search.chosen = things[0]?.id ?? null;
  let index = 0;
  const groups = ["Commands", "Settings", "Saved orders", "Orders"]
    .map((group) => {
      const rows = things.filter((t) => t.group === group).map((t) => foundRow(t, index++));
      const title = group === "Orders" && !ui.search.typed.trim() ? "Recent orders" : group;
      return rows.length ? `<div role="group" aria-label="${title}"><p class="caps" aria-hidden="true">${title}</p>${rows.join("")}</div>` : "";
    })
    .join("");
  const typed = ui.search.typed.trim();
  const isChanged = put("#search-list", groups || `<p class="none">Nothing matches “${escape(typed)}”.</p>`);
  const chosen = $("#search-list [aria-selected=true]");
  const input = $("#search-text");
  if (chosen) input.setAttribute("aria-activedescendant", chosen.id);
  else input.removeAttribute("aria-activedescendant");
  // Only a change brings the chosen row into view, so the court's events never scroll the list.
  if (isChanged) chosen?.scrollIntoView({ block: "nearest" });
  const said = ui.search.told || (typed ? (things.length ? plural(things.length, "result") : "No results") : "");
  if ($("#search-said").textContent !== said) $("#search-said").textContent = said;
}

/* ---------- Opening, choosing, closing ---------- */

/** Where the focus was before the search opened, to go back to. */
let searchOpener = null;

/** Opens the search, or closes it when it is open: ⌘K does both. False when it cannot open now. */
function toggleSearch() {
  if (ui.search) {
    closeSearch();
    return true;
  }
  if (!court.isLoaded || ui.dialog) return false;
  searchOpener = document.activeElement;
  ui.search = { typed: "", chosen: null, told: null };
  ui.member = null;
  drawSearch();
  $("#search-text").focus();
  return true;
}

/** Closes the search, and the focus goes back where it was. */
function closeSearch(isReturning = true) {
  ui.search = null;
  const dialog = $("#search");
  if (dialog.open) dialog.close();
  $("#search-text").value = "";
  const opener = searchOpener;
  searchOpener = null;
  if (!isReturning) return;
  const isThere = opener?.isConnected && opener !== document.body && opener.checkVisibility() && !opener.closest("[inert]");
  (isThere ? opener : mainPlace())?.focus({ preventScroll: true });
}

/** Does the chosen thing, or says why it cannot be done. */
function runFound(id = ui.search?.chosen) {
  const thing = id && found(ui.search.typed).find((t) => t.id === id);
  if (!thing) return;
  if (thing.why) {
    // It stays chosen, and the reason beside it is read aloud.
    Object.assign(ui.search, { chosen: id, told: thing.why });
    return;
  }
  // The focus goes back first; what is run may then move it, as its own key or button does.
  closeSearch();
  thing.run();
}

/** Moves the choice up or down the list, round from the end to the start. */
function moveChoice(step) {
  const ids = [...document.querySelectorAll("#search-list [data-found]")].map((el) => el.dataset.found);
  if (!ids.length) return;
  const at = ids.indexOf(ui.search.chosen);
  Object.assign(ui.search, { chosen: ids.at((at + step) % ids.length), told: null });
}

$("#search-text").addEventListener("input", (event) => {
  Object.assign(ui.search, { typed: event.target.value, chosen: null, told: null });
  drawSearch();
});

$("#search-text").addEventListener("keydown", (event) => {
  const { key } = event;
  if (event.isComposing || event.keyCode === 229) return;
  if (key === "ArrowDown" || key === "ArrowUp") moveChoice(key === "ArrowDown" ? 1 : -1);
  else if (key === "Enter") runFound();
  else if (key === "Tab") {
    // The box is the one place in the search for the focus.
  } else return;
  event.preventDefault();
  event.stopPropagation();
  draw();
});

$("#search-list").addEventListener("pointermove", (event) => {
  const row = event.target.closest("[data-found]");
  if (!row || row.dataset.found === ui.search?.chosen) return;
  Object.assign(ui.search, { chosen: row.dataset.found, told: null });
  drawSearch();
});

$("#search-list").addEventListener("click", (event) => {
  const row = event.target.closest("[data-found]");
  if (!row || !ui.search) return;
  runFound(row.dataset.found);
  draw();
  if (ui.search) $("#search-text").focus();
});

// A click on the dim space around the search closes it.
$("#search").addEventListener("click", (event) => {
  if (event.target !== $("#search")) return;
  closeSearch();
  draw();
});

// Escape is the window's own key (`escapeKey`), which closes the search first.
$("#search").addEventListener("cancel", (event) => {
  event.preventDefault();
  closeSearch();
  draw();
});
