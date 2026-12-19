"use strict";
/* Reading an order's card: the card as MANTRI last revised it, finding words
   in it, its key and model in its head, the past cards it was answered on,
   and a copy button on every block of code.

   A follow-up written on a card is answered by MANTRI with a new report. The
   card shows the newest one in place of the old, with each part that was not
   in the version before it marked new; every earlier version, and every
   question already answered on the card, stays readable as a past card. */

/* ---------- The card's versions ---------- */

/** The card's order and every order that follows it up, oldest first: one thread. */
const threadRecords = (record) => [record, ...followUpsOf(record.order.id)];

/** The card's reports, oldest first: its order's, then each follow-up's, as versions of one card. */
function cardVersions(record) {
  return threadRecords(record)
    .filter((r) => r.report)
    .map((r, i) => ({ n: i + 1, record: r, report: r.report }));
}

/** The report the card shows: the past version being read, or else the newest. */
function shownReport(record) {
  if (!record) return null;
  const past = ui.pastCard?.startsWith("report:") && cardVersions(record).find((v) => `report:${v.record.order.id}` === ui.pastCard);
  return past ? past.report : cardVersions(record).at(-1)?.report || null;
}

const reportShaper = document.createElement("template");
/** The parts a change is counted in: each top-level block, and each item of a top-level list. */
const partsOf = (root) => [...root.children].flatMap((el) => (/^(UL|OL)$/.test(el.tagName) ? [...el.children] : [el]));
const wordsOf = (el) => el.textContent.replace(/\s+/g, " ").trim();

const revisions = new Map();
/** A version's report as HTML, each part that was not in the version before it marked new; with how many there are. */
function revisedReport(version, before) {
  const key = `${before.report.id}|${version.report.id}`;
  if (revisions.has(key)) return revisions.get(key);
  reportShaper.innerHTML = markdown(before.report.text);
  const had = new Set(partsOf(reportShaper.content).map(wordsOf));
  reportShaper.innerHTML = markdown(version.report.text);
  let count = 0;
  for (const part of partsOf(reportShaper.content)) {
    const words = wordsOf(part);
    if (!words || had.has(words)) continue;
    part.classList.add("part-new");
    part.dataset.change = String(count++);
    part.tabIndex = -1;
  }
  const revised = { html: reportShaper.innerHTML, count };
  revisions.set(key, revised);
  return revised;
}

/** The report on an order's card: the newest version, and how it was revised. */
function reportBody(record) {
  const versions = cardVersions(record);
  const newest = versions.at(-1);
  const latest = threadRecords(record).at(-1);
  // A follow-up still at work: the card is revised once it reports.
  const atWork =
    latest !== newest.record && latest.order.status === "running"
      ? `<div class="fact">${ICONS.clock}<span>MANTRI is at work on your follow-up. This card is revised when it reports.</span></div>`
      : "";
  if (versions.length < 2) return `${atWork}<div class="prose">${richMarkdown(newest.report.text)}</div>`;
  const { html, count } = revisedReport(newest, versions.at(-2));
  const at = toDate(newest.report.createdAt);
  const changed = count ? `${plural(count, "part")} new` : "nothing new";
  const jump = count ? button("nextChange", "", "Show what changed", { look: "text-button", name: `Show what changed: ${changed}` }) : "";
  const why = newest.record !== record ? `<p class="note revised-why">After your follow-up: “${escape(newest.record.order.text)}”</p>` : "";
  return `${atWork}<div class="revised" role="note" aria-label="Revised at ${escape(clock(at))}, ${changed}. Version ${versions.length} of ${versions.length}"><span class="kind for-revised">Revised</span> <span class="mono">${clock(at)} · ${changed}</span><span class="spacer"></span>${jump}</div>${why}
  <div class="prose">${withCodeCopy(html)}</div>`;
}

/** The card was revised while it was open: said once, aloud and for a moment. */
function cardRevised(record) {
  const card = recordOf(ui.card);
  if (!card || record === card || !isInThreadOf(card.order.id, record.order.id)) return;
  const versions = cardVersions(card);
  if (versions.length < 2) return;
  const { count } = revisedReport(versions.at(-1), versions.at(-2));
  ui.change = -1;
  toast(`MANTRI revised the card: ${count ? `${plural(count, "part")} new` : "nothing new"}`);
}

/* ---------- Past cards ---------- */

/** The cards that were: every earlier version of the report, and every question answered or withdrawn, oldest first. */
function pastCards(record) {
  const versions = cardVersions(record);
  const reports = versions.slice(0, -1).map((v) => ({
    id: `report:${v.record.order.id}`,
    pill: "Report",
    kind: "note",
    title: `Version ${v.n} of ${versions.length}`,
    said: v.record === record ? record.order.text : `After your follow-up: ${v.record.order.text}`,
    at: toDate(v.report.createdAt),
  }));
  const asks = threadRecords(record)
    .flatMap((r) => r.questions || [])
    .filter((q) => q.status !== "open")
    .map((q) => ({
      id: `ask:${q.id}`,
      pill: kindWord(q),
      kind: "decision",
      title: q.title,
      said: q.status === "answered" && q.answer ? answerLine(q) : `Not answered: ${q.withdrawnBecause || "withdrawn."}`,
      at: toDate(q.answer?.answeredAt ?? q.endedAt ?? q.askedAt),
    }));
  return [...reports, ...asks].sort((a, b) => a.at - b.at);
}

/** The list of past cards at the foot of the card. */
function pastCardsList(record) {
  const cards = pastCards(record);
  if (!cards.length) return "";
  const rows = cards
    .map(
      (c) =>
        `<li><span class="kind for-${c.kind}">${c.pill}</span><span class="past-title"><b>${escape(c.title)}</b><span class="clip">${escape(c.said)}</span></span><time class="mono">${clock(c.at)}</time>${button("openPastCard", c.id, "Read it", { look: "button small", name: `Read the past card: ${c.pill}, ${c.title}` })}</li>`,
    )
    .join("");
  return `<fieldset class="past-cards" id="past-cards"><legend>Past cards</legend><ul>${rows}</ul></fieldset>`;
}

/** The past card on show, if the one asked for is still there. */
function pastCardOnShow(record) {
  if (!ui.pastCard) return null;
  const found = pastCards(record).find((c) => c.id === ui.pastCard);
  if (!found) ui.pastCard = null;
  return found || null;
}

/** A past card, read-only: an earlier version of the report, or a question with the King's answer shown. */
function pastView(record, card) {
  const back = button("closePastCard", "", "Back to the card", { look: "button small", name: "Back to the card as it is now (Esc)" });
  const banner = `<div class="fact past-banner">${ICONS.clock}<span>A past card, kept as it was. It can be read, not answered.</span>${back}</div>`;
  if (card.id.startsWith("report:")) {
    const versions = cardVersions(record);
    const version = versions.find((v) => `report:${v.record.order.id}` === card.id);
    const why = version.record !== record ? ` <span class="note">After your follow-up: “${escape(version.record.order.text)}”</span>` : "";
    return `${banner}<div class="revised" role="note"><span class="kind for-note">Report</span> <span class="mono">Version ${version.n} of ${versions.length} · ${clock(toDate(version.report.createdAt))}</span></div>${why ? `<p>${why}</p>` : ""}
    <div class="prose">${richMarkdown(version.report.text)}</div>`;
  }
  const q = threadRecords(record)
    .flatMap((r) => r.questions || [])
    .find((x) => `ask:${x.id}` === card.id);
  return `${banner}${pastDecision(q)}`;
}

/** A question as it was put, with what the King chose marked: the decision card, read-only. */
function pastDecision(q) {
  const answer = q.status === "answered" ? q.answer || {} : null;
  let body;
  let context;
  if (q.kind === "plan") {
    const steps = q.steps.map((s) => `<li><b>${escape(s.title)}</b>${s.detail ? `<p class="note">${escape(s.detail)}</p>` : ""}</li>`).join("");
    body = `<ol class="plan-steps">${steps}</ol>`;
  } else {
    const items = q.items.map((item, i) => {
      const choice = (answer?.choices || [])[i] || {};
      const tiles = item.options.map((option, o) => {
        const isChosen = choice.option === o;
        const tags = [
          isChosen ? '<span class="tag chosen">Your choice</span>' : "",
          option.isRecommended ? '<span class="tag recommended">Recommended</span>' : "",
          option.isDefault ? '<span class="tag">Default</span>' : "",
        ]
          .filter(Boolean)
          .join(" ");
        return `<div class="tile${isChosen ? " picked" : ""}" role="listitem"><span class="tile-top"><b>${escape(option.label)}</b></span>${tags ? ` <span class="tags">${tags}</span>` : ""}${option.detail ? ` <span class="tile-detail">${escape(option.detail)}</span>` : ""}</div>`;
      });
      if (choice.other) {
        tiles.push(
          `<div class="tile other picked" role="listitem"><span class="tile-top"><b>In your own words</b></span> <span class="tags"><span class="tag chosen">Your choice</span></span> <span class="tile-detail">“${escape(choice.other)}”</span></div>`,
        );
      }
      const number = q.items.length > 1 ? `<span class="mono mute">${i + 1}/${q.items.length}</span> ` : "";
      const reworded = item.rewording ? rewordingView(item.rewording) : "";
      return `<li class="ask-item"><p class="prompt">${number}${escape(item.prompt)}</p>${reworded}<div class="tiles" role="list">${tiles.join("")}</div></li>`;
    });
    const placed = contextWithQuestions(q, items);
    const rest = items.filter((_, i) => !placed.placed.has(i)).join("");
    context = placed.html;
    body = rest ? `<ol class="ask-items">${rest}</ol>` : "";
  }
  const verdict = answer
    ? `<p class="your-answer"><span class="tag chosen">Your answer</span> ${escape(answerLine(q))} <span class="mono mute">${clock(toDate(answer.answeredAt))}</span></p>`
    : q.status === "open"
      ? '<p class="your-answer note">Not answered yet: it awaits your word.</p>'
      : `<p class="your-answer note">Not answered: ${escape(q.withdrawnBecause || "withdrawn.")}</p>`;
  return `<section class="decision past" aria-labelledby="ask-${escape(q.id)}">${askTop(q, context)}${body}${verdict}</section>`;
}

/* ---------- The card's head: its key, its model and its buttons ---------- */

/** The keys of the order's tasks (record.js), with what the order is in a few words on hover and on focus.
    An order that gave out no work has no task, and so no key. */
function keyChip(record) {
  const { order, delegations } = record;
  if (!delegations.length) return "";
  const keys = delegations.map(taskKey);
  const shown = keys.length > 1 ? `${keys[0]} +${keys.length - 1}` : keys[0];
  const versions = cardVersions(record).length;
  const facts = [
    orderState(record).word,
    plural(delegations.length, "task"),
    versions > 1 ? `revised ${plural(versions - 1, "time")}` : "",
    followUpsOf(order.id).length ? plural(followUpsOf(order.id).length, "follow-up") : "",
  ].filter(Boolean);
  const summary = `${keys.join(", ")}: ${order.text}\n${facts.join(" · ")}`;
  return `<span class="key-chip" tabindex="0" role="note" data-key="card-key" aria-label="${keys.length > 1 ? "Tasks" : "Task"} ${escape(summary)}" data-tip="${escape(summary)}">${escape(shown)}</span>`;
}

/** The model MANTRI last ran on for this card, and every tool it used, on hover and on focus. */
function modelChip(record) {
  const uses = threadRecords(record).flatMap((r) => r.toolUses || []).filter((u) => u.persona === "mantri");
  const last = uses.at(-1);
  if (!last) return "";
  const line = toolsUsed({ toolUses: uses })[0];
  const fact = `MANTRI ran on ${line.tools}${line.switches.length ? `. ${line.switches.join(" ")}` : ""}`;
  return `<span class="model-chip clip" tabindex="0" role="note" data-key="card-model" aria-label="${escape(fact)}" data-tip="${escape(fact)}">${escape(last.model || toolName(last.backend))}</span>`;
}

/** Find, past cards, put to sleep and set aside for later, before the card's own grow and close. */
function headButtons(record) {
  const find = iconButton("openFind", "", "Find in this card (⌘F)", "find", `aria-expanded="${!!ui.cardFind}"`);
  const past = pastCards(record).length ? iconButton("showPastCards", "", "Past cards", "clock") : "";
  const items = stack();
  const front = frontIndex(items);
  const sleep = front >= 0 ? iconButton("askToSleep", items[front].key, "Put to sleep until a time you choose", "sleep") : "";
  const aside = front >= 0 ? iconButton("putAside", items[front].key, withKeys("Set aside for later", "putAside"), "aside") : "";
  return find + past + sleep + aside;
}

/* ---------- Find in a card ---------- */

/** The find field, under the card's top line while it is open. */
function findBar() {
  if (!ui.cardFind) return "";
  return `<div class="card-find" role="search" aria-label="Find in this card">${ICONS.find}<input id="card-find-text" type="text" data-key="card-find" aria-label="Find in this card" aria-describedby="card-find-count" placeholder="Find in this card" autocomplete="off" spellcheck="false"><span class="mono" id="card-find-count"></span>${iconButton("findStep", "-1", "Previous match (⇧⏎)", "up")}${iconButton("findStep", "1", "Next match (⏎)", "down")}${iconButton("closeFind", "", "Close find (Esc)", "remove")}</div>`;
}

/** Where `query` is in what the card shows, as ranges, at most `limit` of them.
    Words in buttons and in what is only read aloud are not the card's. */
function findRanges(root, query, limit = 1000) {
  const needle = query.toLowerCase();
  if (!root || !needle) return [];
  const nodes = [];
  let text = "";
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
    acceptNode: (node) => (node.parentElement.closest("button, .spoken, svg, kbd, input, textarea") ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT),
  });
  for (let node = walker.nextNode(); node; node = walker.nextNode()) {
    nodes.push([node, text.length]);
    text += node.data;
  }
  const haystack = text.toLowerCase();
  const ranges = [];
  let n = 0;
  const place = (at) => {
    while (n + 1 < nodes.length && nodes[n + 1][1] <= at) n++;
    return [nodes[n][0], at - nodes[n][1]];
  };
  for (let at = haystack.indexOf(needle); at >= 0 && ranges.length < limit; at = haystack.indexOf(needle, at + needle.length)) {
    const range = document.createRange();
    range.setStart(...place(at));
    const [endNode, endOffset] = place(at + needle.length - 1);
    range.setEnd(endNode, endOffset + 1);
    ranges.push(range);
  }
  return ranges;
}

/** Marks what was found, says how many, and brings the one at hand into view, opening any fold it is in. */
function drawFind() {
  const find = ui.cardFind;
  if (find && find.orderID !== ui.card) ui.cardFind = null;
  if (!ui.cardFind) {
    CSS.highlights?.delete("card-find");
    CSS.highlights?.delete("card-find-now");
    return;
  }
  const input = $("#card-find-text");
  if (input && input.value !== find.query) input.value = find.query;
  // What the card shows: its report and work, or its chronicle while that is read in its place (thread.js).
  const scroll = readsChronicle() ? $("#card-chronicle") : $("#card-scroll");
  const ranges = findRanges(scroll, find.query);
  find.count = ranges.length;
  if (find.at >= ranges.length) find.at = ranges.length ? ranges.length - 1 : 0;
  const now = ranges[find.at];
  CSS.highlights?.set("card-find", new Highlight(...ranges));
  if (now) CSS.highlights?.set("card-find-now", new Highlight(now));
  else CSS.highlights?.delete("card-find-now");
  const words = !find.query ? "" : ranges.length ? `${find.at + 1} of ${ranges.length}` : "No match";
  const count = $("#card-find-count");
  if (count && count.textContent !== words) count.textContent = words;
  if (!find.reveal) return;
  find.reveal = false;
  if (find.query) tell(ranges.length ? `${plural(ranges.length, "match", "matches")}, ${words}` : "No match");
  if (!now) return;
  for (let fold = now.startContainer.parentElement.closest("details"); fold; fold = fold.parentElement?.closest("details")) {
    const summary = fold.querySelector(":scope > summary");
    if (!fold.open && !summary?.contains(now.startContainer)) fold.open = true;
  }
  const at = now.getBoundingClientRect();
  const box = scroll.getBoundingClientRect();
  if (at.top < box.top + 8 || at.bottom > box.bottom - 8) scroll.scrollTop += at.top - box.top - box.height / 3;
}

function openFind() {
  if (!recordOf(ui.card)) return;
  if (ui.cardFind?.orderID !== ui.card) ui.cardFind = { orderID: ui.card, query: "", at: 0, count: 0, reveal: false };
  setTimeout(() => {
    const input = $("#card-find-text");
    input?.focus();
    input?.select();
  }, 0);
}

function findStep(step) {
  const find = ui.cardFind;
  if (!find?.count) return;
  find.at = (find.at + step + find.count) % find.count;
  find.reveal = true;
}

/** Closes the find field. The focus goes back to the card. */
function closeFind() {
  const hadFocus = $(".card-find")?.contains(document.activeElement);
  ui.cardFind = null;
  if (hadFocus) setTimeout(() => $("#card-scroll")?.focus({ preventScroll: true }), 0);
}

document.addEventListener("input", ({ target }) => {
  if (target.id !== "card-find-text" || !ui.cardFind) return;
  Object.assign(ui.cardFind, { query: target.value, at: 0, reveal: true });
  drawFind();
});
document.addEventListener("keydown", (event) => {
  if (event.target.id !== "card-find-text" || event.key !== "Enter" || event.isComposing || event.keyCode === 229) return;
  event.preventDefault();
  findStep(event.shiftKey ? -1 : 1);
  drawFind();
});

/** ⌘F finds in the open card; ⌘G and ⇧⌘G go to the next and the previous match. Returns whether the key was one of them. */
function readingKey({ code, metaKey, shiftKey, altKey, ctrlKey }) {
  if (!metaKey || altKey || ctrlKey || ui.page || ui.dialog || !showsCourt() || !recordOf(ui.card)) return false;
  if (code === "KeyF" && !shiftKey) {
    openFind();
    return true;
  }
  if (code === "KeyG" && ui.cardFind) {
    findStep(shiftKey ? -1 : 1);
    return true;
  }
  return false;
}

/* ---------- Copying code ---------- */

/** A short, steady name for a piece of text, so that its button keeps the focus through a drawing. */
function nameOfText(text) {
  let hash = 5381;
  for (let i = 0; i < text.length; i++) hash = ((hash << 5) + hash + text.charCodeAt(i)) | 0;
  return (hash >>> 0).toString(36);
}

/** Every block of code in drawn markdown gets a button that copies it as written. */
function withCodeCopy(html) {
  return html.replace(
    /<pre([^>]*)><code>([\s\S]*?)<\/code><\/pre>/g,
    (_, attributes, code) =>
      `<div class="code-block"${attributes}><pre><code>${code}</code></pre><button class="code-copy" type="button" data-key="code-copy:${nameOfText(code)}" aria-label="Copy this code">Copy</button></div>`,
  );
}

/** Markdown as HTML, with a copy button on its code. */
/** `folder` is the working folder of what is read, when it is not the open card's. */
const richMarkdown = (text, folder) => withCodeCopy(markdown(text, folder));

document.addEventListener("click", (event) => {
  const copier = event.target.closest(".code-copy");
  if (!copier) return;
  copy(copier.closest(".code-block").querySelector("code").textContent);
  copier.textContent = "Copied";
  setTimeout(() => copier.isConnected && (copier.textContent = "Copy"), 1200);
});

/* ---------- After the card is drawn ---------- */

/** What is done once the card is in place: what was found is marked, and the past cards brought into view when asked for. */
function afterCard() {
  drawFind();
  if (ui.toPastCards) {
    ui.toPastCards = false;
    const list = $("#past-cards");
    list?.scrollIntoView({ block: "start" });
    list?.querySelector("button")?.focus({ preventScroll: true });
  }
}

/* ---------- What its buttons and keys do ---------- */

const READING_ACTIONS = {
  openFind,
  findStep(step) {
    findStep(Number(step));
  },
  closeFind,
  openPastCard(id) {
    // A past card is read on the card, so the chronicle gives way to it.
    Object.assign(ui, { pastCard: id, cardTask: null, reads: false });
  },
  closePastCard() {
    ui.pastCard = null;
  },
  showPastCards() {
    ui.pastCard = null;
    ui.cardTask = null;
    ui.reads = false;
    ui.toPastCards = true;
  },
  /** Brings the next part that changed into view, and on round again. */
  nextChange() {
    const parts = [...document.querySelectorAll("#card-body .part-new")];
    if (!parts.length) return;
    ui.change = (ui.change + 1) % parts.length;
    const part = parts[ui.change];
    part.focus({ preventScroll: true });
    part.scrollIntoView({ block: "center" });
    tell(`Change ${ui.change + 1} of ${parts.length}`);
  },
};
