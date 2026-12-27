"use strict";
/* Find past work (⇧⌘F): one field that looks through every order on record,
   MANTRI's reports and the court's tasks, whether they finished, failed, were
   stopped or are still under way, in every working folder.

   The window already holds all of it: the court's snapshot carries every order
   with its tasks and report (only the activity is left out), so nothing is
   asked of the court. Capitals and the style of quote marks make no
   difference: ’ finds ' and “ finds ". Each word typed has to be found, in
   any order. Escape empties the field; a second Escape closes it. */

const finder = {
  isOpen: false,
  query: "",
  /** Where the focus was when it opened, as placeOf gives it. */
  opener: null,
  /** The field is to take the focus, with what is in it selected. */
  wantsFocus: false,
  /** The last search, so a drawing for an event that changes nothing found does no search. */
  drawn: { key: null, records: null, html: "", count: "" },
  /** How many orders, reports and tasks have been made ready to look through, so a test can see that typing makes none. */
  parses: 0,
};

/** How many finds of one kind are listed. More are counted, and a narrower search shows them. */
const FOUND_LIMIT = 40;
/** About how much of a long text is shown around what was found. */
const SNIPPET_LENGTH = 150;

/** A clock whose rim turns back: past work, told apart from the magnifier of Find a command beside it. */
ICONS.findPast = icon('<path d="M3.8 10.5a6.5 6.5 0 1 0 1.9-4.7L3.5 8"/><path d="M3.5 4.3V8h3.7"/><path d="M10.3 6.8v3.6l2.4 1.5"/>');

/* ---------- Finding ---------- */

/** Curly, angled and prime quote marks, and the letter apostrophe, each as its plain one. */
const QUOTE_MARKS = /[\u2018\u2019\u201A\u201B\u2032\u02BC\u201C\u201D\u201E\u201F\u2033\u00AB\u00BB]/g;
const PLAIN_QUOTE = (mark) => ("\u201C\u201D\u201E\u201F\u2033\u00AB\u00BB".includes(mark) ? '"' : "'");

/** Text as it is compared: small letters and plain quote marks. It keeps its length,
    so a place found in it is the same place in the text that is shown. */
function fold(text) {
  let small = text.toLowerCase();
  if (small.length !== text.length) {
    small = [...text].map((c) => (c.toLowerCase().length === c.length ? c.toLowerCase() : c)).join("");
  }
  return small.replace(QUOTE_MARKS, PLAIN_QUOTE);
}

/** Markdown as it reads, all on one line: a link as its words, a heading with a colon after it,
    a list's items each after a bullet, and no marks of quotes, bold or code. */
const readable = (text) =>
  (text || "")
    .replace(/\[([^\]]*)\]\([^)]*\)/g, "$1")
    .replace(/^[ \t]{0,3}#{1,6}[ \t]+(.*?)[ \t#]*$/gm, (_, heading) => (/[.:!?]$/.test(heading) ? heading : `${heading}:`))
    .replace(/^[ \t]*([-*+]|\d+[.)])[ \t]+/gm, "• ")
    .replace(/^[ \t]{0,3}>[ \t]?/gm, "")
    .replace(/\*\*|__|`+/g, "")
    .replace(/\s+/g, " ")
    .trim();

/** The words to look for, as they are compared. */
const termsOf = (query) => [...new Set(fold(query).split(/\s+/).filter(Boolean))];

/** The texts of each order, report and task, as they read and as they are compared, kept from one
    keystroke to the next. The court never changes one of these in place: each change it sends brings a
    new order, report or task, which is made ready afresh, and one that is gone is let go with it. */
const readyTexts = new WeakMap();

function textsOf(source, ...texts) {
  let ready = readyTexts.get(source);
  if (!ready) {
    const shown = texts.map(readable);
    ready = { texts: shown, folded: shown.map(fold) };
    readyTexts.set(source, ready);
    finder.parses += 1;
  }
  return ready;
}

/** Every piece of past work that can be found: each order, each report and each task.
    `texts` are what is looked through, and `folded` the same as they are compared; the first is the title when there is one. */
function pastWork() {
  const work = [];
  for (const record of court.records) {
    const { order, report } = record;
    work.push({ kind: "order", record, at: order.createdAt, hasTitle: true, ...textsOf(order, order.text, order.failure) });
    if (report) work.push({ kind: "report", record, at: report.createdAt, hasTitle: false, ...textsOf(report, report.text) });
    for (const task of record.delegations) {
      work.push({
        kind: "task",
        record,
        task,
        at: task.startedAt,
        hasTitle: true,
        ...textsOf(task, task.summary, task.result, task.brief, task.outcome),
      });
    }
  }
  return work;
}

/** The past work that holds every word of `query`, newest first. Each find says which of its
    texts to show beside its title (`shown`), or -1 when the title holds every word. */
function findPastWork(query) {
  const terms = termsOf(query);
  if (!terms.length) return [];
  const found = [];
  for (const work of pastWork()) {
    const { folded } = work;
    if (!terms.every((term) => folded.some((text) => text.includes(term)))) continue;
    const held = folded.map((text) => terms.filter((term) => text.includes(term)).length);
    let shown = -1;
    if (!work.hasTitle || held[0] < terms.length) {
      const from = work.hasTitle ? 1 : 0;
      for (let i = from; i < held.length; i++) if (held[i] > 0 && (shown < 0 || held[i] > held[shown])) shown = i;
    }
    found.push({ ...work, shown });
  }
  return found.sort((a, b) => b.at - a.at);
}

/** `text` as HTML, with each place a word was found marked. */
function marked(text, folded, terms, from = 0, to = text.length) {
  const places = [];
  for (const term of terms) {
    for (let i = folded.indexOf(term, from); i >= 0 && i < to; i = folded.indexOf(term, i + term.length)) {
      places.push([i, Math.min(to, i + term.length)]);
    }
  }
  places.sort((a, b) => a[0] - b[0]);
  let html = "";
  let at = from;
  for (const [start, end] of places) {
    if (end <= at) continue;
    const begin = Math.max(start, at);
    html += escape(text.slice(at, begin)) + `<mark>${escape(text.slice(begin, end))}</mark>`;
    at = end;
  }
  return html + escape(text.slice(at, to));
}

/** The part of a long text around the first word found in it, or its start when none is, with the words marked. */
function snippet(text, folded, terms) {
  if (text.length <= SNIPPET_LENGTH) return marked(text, folded, terms);
  const places = terms.map((term) => folded.indexOf(term)).filter((i) => i >= 0);
  const first = places.length ? Math.min(...places) : 0;
  let from = Math.max(0, first - 40);
  if (from > 0) from = text.indexOf(" ", from) + 1 || from;
  if (from > first) from = first;
  const to = Math.min(text.length, from + SNIPPET_LENGTH);
  return `${from > 0 ? "…" : ""}${marked(text, folded, terms, from, to)}${to < text.length ? "…" : ""}`;
}

/* ---------- Drawing ---------- */

const FOUND_KINDS = [
  ["order", "Orders"],
  ["report", "Reports"],
  ["task", "Tasks"],
];

/** One find: what it is, the words found, and the order it belongs to. */
function pastWorkRow(find, terms) {
  const { kind, record, task, texts, folded, shown } = find;
  const { order } = record;
  const state = kind === "task" ? TASK_STATES[task.status] : kind === "report" ? ORDER_STATES.reported : orderState(record);
  const label = kind === "task" ? nameOf(task.persona) : kind === "report" ? "MANTRI" : "You";
  const title = find.hasTitle ? `<span class="found-title">${snippet(texts[0], folded[0], terms)}</span>` : "";
  const more = shown >= 0 ? `<span class="found-text">${snippet(texts[shown], folded[shown], terms)}</span>` : "";
  const when = toDate(find.at);
  const about = kind === "order" ? "" : ` · <span class="clip">${escape(readable(order.text))}</span>`;
  const value = `${order.id}|${task?.id || ""}`;
  return `<button class="found" data-found="${escape(value)}" data-key="found:${kind}:${escape(task?.id || order.id)}"><span class="found-who">${escape(label)}</span><span class="found-words">${title}${more}<span class="found-meta"><span class="${state.colour}">${dot(state.colour)}${state.word}</span> · ${dayName(when)}, ${clock(when)} · ${escape(lastFolder(order.workspacePath))}${about}</span></span></button>`;
}

/** The finds, a list for each kind, and how many there are in words. */
function foundHTML(query) {
  const terms = termsOf(query);
  if (!terms.length) {
    const count = court.records.length ? `${plural(court.records.length, "order")} on record` : "Nothing on record yet";
    return {
      count,
      html: '<p class="none">Every order you gave, every report MANTRI made and every task the court took on, finished or not.</p>',
    };
  }
  const found = findPastWork(query);
  if (!found.length) return { count: "Nothing found", html: `<p class="none">Nothing found for “${escape(query.trim())}”.</p>` };
  const lists = FOUND_KINDS.map(([kind, title]) => {
    const finds = found.filter((f) => f.kind === kind);
    if (!finds.length) return "";
    const rest = finds.length - FOUND_LIMIT;
    const more = rest > 0 ? `<p class="none">${rest} more. Add a word to narrow the search.</p>` : "";
    return `<section aria-labelledby="found-${kind}"><h3 class="caps" id="found-${kind}">${title} <span class="mono">${finds.length}</span></h3>${finds
      .slice(0, FOUND_LIMIT)
      .map((f) => pastWorkRow(f, terms))
      .join("")}${more}</section>`;
  });
  return { count: `${found.length} found`, html: lists.join("") };
}

/** The finds for the field as it is, searched again only when the field or the records have changed.
    A snapshot brings a new list of records; an event changes what is in the list. */
function drawnFinds() {
  const signature = court.records
    .map(({ order, report, delegations }) => `${order.id}:${order.status}:${report ? 1 : 0}:${delegations.map((t) => `${t.status}${t.result?.length ?? ""}`)}`)
    .join("|");
  const key = `${finder.query}\n${signature}`;
  if (finder.drawn.key !== key || finder.drawn.records !== court.records) {
    finder.drawn = { key, records: court.records, ...foundHTML(finder.query) };
  }
  return finder.drawn;
}

/** The parts of the window behind the finder, which can be neither seen through to nor used while it is open. */
const BEHIND_FINDER = ["#bar", "#court", "#card-room", "#page", "#news"];

function drawFinder() {
  const el = $("#finder");
  if (finder.isOpen && (!showsCourt() || ui.dialog)) finder.isOpen = false;
  if (!finder.isOpen) {
    if (el.hidden) return;
    const hadFocus = el.contains(document.activeElement);
    el.hidden = true;
    put(el, "");
    if (hadFocus) returnTo(finder.opener);
    return;
  }
  for (const id of BEHIND_FINDER) $(id).inert = true;
  el.hidden = false;
  put(
    el,
    `<div class="finder" role="dialog" aria-modal="true" aria-labelledby="finder-title" tabindex="-1">
    <header>${ICONS.findPast}<h2 id="finder-title" class="spoken">Find past work</h2><input id="finder-text" type="text" autocomplete="off" spellcheck="false" placeholder="Find past work: orders, reports and tasks" aria-labelledby="finder-title" aria-describedby="finder-count" aria-controls="found"><kbd aria-hidden="true">esc</kbd></header>
    <div class="scroll" id="found" data-scroll="found" role="group" aria-label="What was found"></div>
    <footer><span id="finder-count" role="status"></span><span class="keys" aria-hidden="true"><kbd>↑</kbd><kbd>↓</kbd> choose · <kbd>⏎</kbd> open · <kbd>esc</kbd> empty, then close</span></footer></div>`,
  );
  const field = $("#finder-text");
  if (field.value !== finder.query) field.value = finder.query;
  const { html, count } = drawnFinds();
  put("#found", html);
  const counted = $("#finder-count");
  if (counted.textContent !== count) counted.textContent = count;
  if (finder.wantsFocus) {
    finder.wantsFocus = false;
    field.focus();
    field.select();
  }
}

/* ---------- What it does ---------- */

/** Opens the finder, or, when it is open, puts the focus back in its field. */
function openFinder() {
  if (!finder.isOpen) finder.opener = placeOf(pressed || document.activeElement);
  Object.assign(finder, { isOpen: true, wantsFocus: true });
  ui.member = null;
}

function closeFinder() {
  finder.isOpen = false;
}

/** Escape: the first empties the field, the next closes the finder. */
function finderEscape() {
  if (!finder.query) return closeFinder();
  finder.query = "";
  finder.wantsFocus = true;
}

/** Opens the card of the order a find belongs to, with the task that was found open in it. */
function openFound(value) {
  const [orderID, taskID] = value.split("|");
  if (!recordOf(orderID)) return;
  finder.isOpen = false;
  finder.opener = null;
  ACTIONS.openCard(orderID);
  ui.cardOpener = null;
  ui.task = taskID || null;
}

$("#finder").addEventListener("input", ({ target }) => {
  if (target.id !== "finder-text") return;
  finder.query = target.value;
  drawFinder();
});

$("#finder").addEventListener("click", (event) => {
  const find = event.target.closest("[data-found]");
  if (find) openFound(find.dataset.found);
  else if (event.target === $("#finder")) closeFinder();
  else return;
  draw();
});

/** The finder's own keys. The window's keys wait until it is closed. */
$("#finder").addEventListener("keydown", (event) => {
  event.stopPropagation();
  // A key that picks a word in an input method is not one of these.
  if (event.isComposing || event.keyCode === 229) return;
  const { key, metaKey, ctrlKey, altKey } = event;
  const field = $("#finder-text");
  const finds = [...$("#found").querySelectorAll("[data-found]")];
  const at = finds.indexOf(document.activeElement);
  if (key === "Escape") {
    event.preventDefault();
    finderEscape();
    draw();
  } else if (key === "ArrowDown" || key === "ArrowUp") {
    event.preventDefault();
    const next = key === "ArrowDown" ? Math.min(at + 1, finds.length - 1) : at - 1;
    (next >= 0 ? finds[next] : field)?.focus();
  } else if (key === "Enter" && event.target === field) {
    event.preventDefault();
    finds[0]?.click();
  } else if (at >= 0 && key.length === 1 && key !== " " && !metaKey && !ctrlKey && !altKey) {
    // Typing on a find goes on in the field.
    field.focus();
  }
});
