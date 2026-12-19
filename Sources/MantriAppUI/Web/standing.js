"use strict";
/* What the King sets once, and the orders the King gives again.

   - Directions (Settings): the working folder's standing preferences, each
     given to MANTRI with every order there and to every task with its brief;
     changed or removed in place, with the history of every change.
   - The folder's own rules (Settings > Working folder): what the court found
     of the folder's rules files and skills, whether each task is given them,
     and Check again.
   - Saved orders (Settings): orders kept to give again. Use puts one in the
     order box to look over; nothing is given by itself. They come back from
     the greeting, from ⌘K, and from an order's card (Use again, Save order).

   What is typed in these boxes lives in `standingUI`, not in the page, so a
   drawing for an event that comes meanwhile does not lose it. The court's
   side is `court.standing` (state.js). */

ICONS.signpost = icon('<path d="M10 2.5v15M10 4.5h5.5l1.75 2-1.75 2H10M10 10.5H4.5l-1.75 2 1.75 2H10"/>');
ICONS.bookmark = icon('<path d="M5.5 3h9v14l-4.5-3.6L5.5 17z"/>');

const standingUI = {
  /** What is typed in Add a direction. */
  newDirection: "",
  /** {id, text}: the direction whose words are being changed, and the words so far. */
  editing: null,
  /** {id, name, text}: the saved order being written, a new one when `id` is null; null when no form is open but the empty one. */
  saving: null,
  /** The empty Save an order form's name and words. */
  newName: "",
  newText: "",
};

/** How many saved orders the greeting offers. The rest are a ⌘K or a Settings page away. */
const GREETING_SAVED = 4;
/** About how much of a saved order its row shows. */
const SAVED_PREVIEW = 160;

const openingLine = (text) => text.trim().split("\n")[0];
const clipped = (text, length) => (text.length > length ? `${text.slice(0, length - 1).trimEnd()}…` : text);
const when = (seconds) => {
  const at = toDate(seconds);
  return isToday(at) ? `today, ${clock(at)}` : dayAndClock(at);
};

/* ---------- Directions ---------- */

function directionsPage() {
  const path = court.workspacePath;
  if (!path) {
    return group(
      "Directions",
      "",
      `<p>Directions belong to a working folder: the court keeps to them in that folder. Choose one first.</p><div class="actions">${button("chooseFolder", "", "Choose Folder…", { look: "button small main" })}</div>`,
      "directions",
    );
  }
  const { directions, history } = court.standing;
  const rows = directions.map(directionRow).join("") || '<p class="note none">None yet. Add what you would otherwise say with every order, such as how to test, what never to touch, or how to write.</p>';
  const isFull = directions.length >= DIRECTION_COUNT;
  const add = isFull
    ? `<p class="note">This folder has ${DIRECTION_COUNT} directions, as many as it can have. Remove one to add another.</p>`
    : `<form class="standing-form" data-form="direction"><label class="field">Add a direction<textarea rows="2" data-key="new-direction" data-field="newDirection" maxlength="${DIRECTION_LENGTH}" placeholder="Such as: Use pnpm, never npm."></textarea></label><div class="actions"><button class="button small main" data-key="add-direction">Add direction</button><span class="note">⌘⏎</span></div></form>`;
  return (
    group(
      "Directions",
      `<span class="mono">${directions.length} in force</span>`,
      `<p>Standing directions for <b>${escape(lastFolder(path))}</b>. Say them once and the court keeps to them: MANTRI is given every one with each order you give in this folder, and each task with its brief. An order that says otherwise wins.</p><ol class="directions">${rows}</ol>${add}${refusalOf("direction")}`,
      "directions",
    ) +
    group(
      "History",
      `<span class="mono">${plural(history.length, "change")}</span>`,
      historyList(history),
      "directionHistory",
    )
  );
}

function directionRow(direction, index) {
  const id = escape(direction.id);
  if (standingUI.editing?.id === direction.id) {
    return `<li class="item direction editing"><form class="standing-form" data-form="changeDirection" data-id="${id}"><label class="field">Direction ${index + 1}<textarea rows="2" data-key="edit-direction" data-field="editing" maxlength="${DIRECTION_LENGTH}"></textarea></label><div class="actions"><button class="button small main" data-key="save-direction">Save</button>${button("cancelDirection", "", "Cancel", { look: "button small" })}</div></form></li>`;
  }
  const changed = direction.changedAt !== direction.createdAt ? `changed ${when(direction.changedAt)}` : `since ${when(direction.createdAt)}`;
  return `<li class="item direction"><div class="item-row"><span class="num mono" aria-hidden="true">${index + 1}</span><div class="words"><span class="said">${escape(direction.text)}</span><span class="note">${changed}</span></div>${button("editDirection", direction.id, "Change", { look: "button small", name: `Change direction ${index + 1}` })}${button("removeDirection", direction.id, "Remove", { look: "button small bad", name: `Remove direction ${index + 1}: ${direction.text}` })}</div></li>`;
}

const CHANGE_WORDS = { added: "Added", changed: "Changed", removed: "Removed" };

function historyList(history) {
  if (!history.length) return '<p class="note">No direction has been set in this folder yet.</p>';
  const inForce = new Set(court.standing.directions.map((d) => d.text));
  const rows = [...history].reverse().map((change, i) => {
    const before = change.before ? `<span class="note">Was: ${escape(change.before)}</span>` : "";
    const back =
      change.kind === "removed" && !inForce.has(change.text)
        ? button("putBackDirection", change.text, "Put back", { look: "button small", name: `Put back: ${change.text}` })
        : "";
    return `<li class="change ${change.kind}"><span class="chip">${CHANGE_WORDS[change.kind]}</span><div class="words"><span class="said">${escape(change.text)}</span>${before}<span class="note">${when(change.at)}</span></div>${back}</li>`;
  });
  const isOpen = ui.opened["direction-history"];
  return `<details class="history" data-opens="direction-history" ${isOpen ? "open" : ""}><summary data-key="direction-history">What was set, changed and removed, newest first</summary><ul>${rows.join("")}</ul></details>`;
}

/* ---------- The folder's own rules ---------- */

/** On the Working folder page: what the court found of the folder's own rules, and whether tasks are given them. */
function folderRulesSetting() {
  const rules = court.standing.folderRules;
  if (!rules) return "";
  const { files, skills, given, isDecided } = rules;
  const found = [...files.map((f) => f.path), ...(skills.length ? [plural(skills.length, "skill")] : [])];
  const summary = !found.length
    ? "No rules file or skill at the top of this folder"
    : `Found ${listWords(found)}; ${given ? "each task is given them" : isDecided ? "tasks are not given them" : "not given until you trust this folder"}`;
  const check = button("checkFolderRules", "", "Check again", { look: "button small", name: "Check the folder's rules again" });
  return `${item(
    `<div class="item-row"><div class="words"><span>The folder's own rules</span><span class="note">${escape(summary)}</span></div>${toggle("giveFolderRules", "", "Trust this folder: give each task its rules", given)}</div>${foundRules(rules)}<div class="actions">${check}<span class="note">Looked at ${when(rules.checkedAt)}</span></div>${refusalOf("rules")}`,
    "rules",
  )}
  <p class="note">Claude Code, Codex and GitHub Copilot are kept from reading a folder's rules by themselves, so every member runs on the court's instructions alone, on every tool. A folder's rules are its own words, and a folder cloned from elsewhere can use them to steer the court's members, so they are given only in a folder you trust. Then the court gives each task the rules in AGENTS.md, CLAUDE.md and .github/copilot-instructions.md at the top of the folder, marked as the folder's words, and names the skills in .claude/skills and .agents/skills for the task to read when its work calls for one. Rules are only words to a task: they never change its tools, its sandbox or the folder it may write in.</p>`;
}

/** What was found of a folder's rules: each file with the words a task would be given, then the skills. */
function foundRules({ files, skills }) {
  const fileRows = files.map(
    (f) =>
      `<li><details><summary><span class="mono">${escape(f.path)}</span><span class="note">${f.characters.toLocaleString("en")} ${f.characters === 1 ? "character" : "characters"}${f.isCut ? `: a task is given the first ${RULES_FILE_LENGTH.toLocaleString("en")} and reads the rest in the file` : ""}</span></summary><pre class="said rules-text">${escape(f.text || "")}</pre></details></li>`,
  );
  const skillRows = skills.map(
    (s) => `<li><span class="mono">${escape(s.name)}</span><span class="note">${escape(s.summary || s.path)}</span></li>`,
  );
  return fileRows.length || skillRows.length ? `<ul class="found-rules">${fileRows.join("")}${skillRows.join("")}</ul>` : "";
}

/**
 * Above the order box, once, the first time a working folder is found to keep rules of its own: what they say, and
 * whether to trust the folder. Until the King answers, tasks are not given them; the answer is the folder's, kept.
 */
function rulesAskRows() {
  const rules = court.standing.folderRules;
  if (!rules || rules.isDecided || (!rules.files.length && !rules.skills.length) || !court.workspacePath) return [];
  const opened = rules.files.map(
    (f) => `<div class="rules-file"><span class="mono">${escape(f.path)}</span><pre class="said rules-text">${escape(f.text || "")}</pre></div>`,
  );
  const skills = rules.skills.length
    ? `<p class="note">Skills: ${rules.skills.map((s) => `<span class="mono">${escape(s.name)}</span>${s.summary ? ` (${escape(s.summary)})` : ""}`).join(", ")}</p>`
    : "";
  const trust = button("trustFolderRules", "on", "Trust this folder", { look: "button small main" });
  const keep = button("trustFolderRules", "off", "Don't give them", { look: "button small ghost" });
  return [
    `<div class="ask rules-ask" data-ask="rules"><div class="ask-top">${ICONS.signpost}<b>FOLDER RULES</b></div><p class="ask-what">${escape(court.workspacePath.split("/").pop() || court.workspacePath)} keeps rules of its own for the members who work in it</p>${opened.join("")}${skills}<p class="ask-why">These are the folder's words, not yours or the court's. A folder cloned from elsewhere can use them to steer the members, so tasks are not given them until you trust it. Trusting changes only what a task is told, never what it may do. You can change this in Settings > Working folder.</p><div class="actions">${trust}${keep}</div>${refusalOf("rules")}</div>`,
  ];
}

/** "a", "a and b", "a, b and c". */
function listWords(words) {
  return words.length < 2 ? words.join("") : `${words.slice(0, -1).join(", ")} and ${words[words.length - 1]}`;
}

/* ---------- Saved orders ---------- */

function savedOrdersPage() {
  const { templates } = court.standing;
  const rows = templates.map(savedRow).join("") || '<p class="note none">None yet. Save an order from its card, or write one here.</p>';
  const isFull = templates.length >= TEMPLATE_COUNT;
  const isNew = standingUI.saving && !standingUI.saving.id;
  const form = isFull && !isNew
    ? `<p class="note">${TEMPLATE_COUNT} orders are saved, as many as can be. Remove one to save another.</p>`
    : savedForm(null);
  return group(
    "Saved orders",
    `<span class="mono">${templates.length}</span>`,
    `<p>Orders you give again and again. Use puts one in the order box for you to look over and give; nothing is given by itself. They are kept for every folder, and are also found with ${keyOf("commandSearch") ? escape(keyOf("commandSearch")) : "Find a command"}.</p><div class="saved">${rows}</div>${form}${refusalOf("saved")}`,
    "saved",
  );
}

function savedRow(template) {
  if (standingUI.saving?.id === template.id) return `<div class="item saved-order editing">${savedForm(template)}</div>`;
  const preview = clipped(template.text.replace(/\s+/g, " "), SAVED_PREVIEW);
  return `<div class="item saved-order"><div class="item-row">${ICONS.bookmark}<div class="words"><span>${escape(template.name)}</span><span class="note">${escape(preview)}</span></div>${button("useSaved", template.id, "Use", { look: "button small main", name: `Use ${template.name}: put it in the order box` })}${button("editSaved", template.id, "Change", { look: "button small", name: `Change ${template.name}` })}${button("removeSaved", template.id, "Remove", { look: "button small bad", name: `Remove ${template.name}` })}</div></div>`;
}

/** The form for a saved order: a new one when `template` is null. */
function savedForm(template) {
  const id = template ? escape(template.id) : "";
  const key = template ? "edit-saved" : "new-saved";
  const title = template ? "" : '<h3 class="label">Save an order</h3>';
  const cancel = template || (standingUI.saving && !standingUI.saving.id) ? button("cancelSaved", "", "Cancel", { look: "button small" }) : "";
  return `<form class="standing-form" data-form="saved" data-id="${id}">${title}<label class="field">Name<input data-key="${key}-name" data-field="name" maxlength="${TEMPLATE_NAME}" placeholder="Such as: Weekly tidy" autocomplete="off"></label><label class="field">The order<textarea rows="3" data-key="${key}-text" data-field="text" maxlength="${TEMPLATE_TEXT}" placeholder="What MANTRI is to be told"></textarea></label><div class="actions"><button class="button small main" data-key="${key}-save">${template ? "Save" : "Save order"}</button>${cancel}<span class="note">⌘⏎</span></div></form>`;
}

/** The saved orders the greeting offers, as buttons like its starters. */
function savedStarters() {
  return court.standing.templates.slice(0, GREETING_SAVED).map((t) =>
    button("useSaved", t.id, `${ICONS.bookmark}<span>${escape(t.name)}</span>`, {
      look: "starter saved-starter",
      name: `${t.name}: puts your saved order in the order box`,
    }),
  );
}

/** ⌘K's saved orders, each found by its name and words. */
function savedFound() {
  return court.standing.templates.map((t) => ({
    id: `saved:${t.id}`,
    group: "Saved orders",
    name: `Use saved order: ${t.name}`,
    detail: clipped(openingLine(t.text), 60),
    words: `template again reuse ${t.text.slice(0, 400)}`,
    why: showsCourt() ? null : NOT_READY,
    run: () => {
      ACTIONS.useSaved(t.id);
      draw();
    },
  }));
}

/** On an order's card: give its words again, or keep them as a saved order. */
function reuseButtons(record) {
  const { order } = record;
  return (
    button("useAgain", order.id, "Use again", { look: "button", name: "Use again: put this order's words in the order box", tip: "Put this order's words in the order box" }) +
    iconButton("saveOrder", order.id, "Save this order to give again", "bookmark")
  );
}

/* ---------- What the King does ---------- */

/** Puts words in the order box, after what is there already, and goes there. */
function putInOrderBox(text) {
  ui.draft = ui.draft.trim() ? `${ui.draft.trimEnd()}\n\n${text}` : text;
  ui.page = null;
  if (ui.card) ACTIONS.closeCard();
  closeFinder();
  // After the drawing that closes what was open, which gives the focus back to where it was.
  setTimeout(() => {
    const box = $("#order-text");
    box.focus();
    box.setSelectionRange(box.value.length, box.value.length);
  }, 0);
}

const STANDING_ACTIONS = {
  editDirection(id) {
    const direction = court.standing.directions.find((d) => d.id === id);
    if (!direction) return;
    standingUI.editing = { id, text: direction.text };
    setTimeout(() => withKey("edit-direction")?.focus(), 0);
  },
  cancelDirection() {
    standingUI.editing = null;
  },
  removeDirection(id) {
    awaitAnswer("direction");
    send({ removeDirection: { id } });
    if (standingUI.editing?.id === id) standingUI.editing = null;
  },
  putBackDirection(text) {
    awaitAnswer("direction");
    send({ addDirection: { text } });
  },
  giveFolderRules() {
    const rules = court.standing.folderRules;
    if (!rules) return;
    awaitAnswer("rules");
    send({ giveFolderRules: { gives: !rules.given } });
  },
  trustFolderRules(value) {
    if (!court.standing.folderRules) return;
    awaitAnswer("rules");
    send({ giveFolderRules: { gives: value === "on" } });
  },
  checkFolderRules() {
    awaitAnswer("rules");
    send({ checkFolderRules: {} });
  },
  useSaved(id) {
    const template = court.standing.templates.find((t) => t.id === id);
    if (template) putInOrderBox(template.text);
  },
  editSaved(id) {
    const template = court.standing.templates.find((t) => t.id === id);
    if (!template) return;
    standingUI.saving = { id, name: template.name, text: template.text };
    setTimeout(() => withKey("edit-saved-name")?.focus(), 0);
  },
  cancelSaved() {
    standingUI.saving = null;
  },
  removeSaved(id) {
    awaitAnswer("saved");
    send({ removeTemplate: { id } });
    if (standingUI.saving?.id === id) standingUI.saving = null;
  },
  useAgain(orderID) {
    const record = recordOf(orderID);
    if (record) putInOrderBox(record.order.text);
  },
  saveOrder(orderID) {
    const record = recordOf(orderID);
    if (!record) return;
    const text = record.order.text.trim();
    standingUI.saving = { id: null, name: clipped(openingLine(text).replace(/\s+/g, " "), 48), text };
    ACTIONS.openPage("saved");
    setTimeout(() => {
      const name = withKey("new-saved-name");
      name?.focus();
      name?.select();
    }, 0);
  },
};

/** What a form of this file sends. Each waits for the court's answer, to say beside it what the court said. */
function submitStanding(form) {
  const kind = form.dataset.form;
  if (kind === "direction") {
    const text = standingUI.newDirection.trim();
    if (!text) return withKey("new-direction")?.focus();
    awaitAnswer("direction");
    send({ addDirection: { text } });
    standingUI.newDirection = "";
  } else if (kind === "changeDirection") {
    const text = standingUI.editing?.text.trim();
    if (!text) return withKey("edit-direction")?.focus();
    awaitAnswer("direction");
    send({ changeDirection: { id: form.dataset.id, text } });
    standingUI.editing = null;
  } else if (kind === "saved") {
    const values = savedValues(form.dataset.id || null);
    const name = values.name.trim();
    const text = values.text.trim();
    if (!name) return form.querySelector("[data-field=name]").focus();
    if (!text) return form.querySelector("[data-field=text]").focus();
    awaitAnswer("saved");
    const id = form.dataset.id;
    send(id ? { changeTemplate: { id, name, text } } : { saveTemplate: { name, text } });
    standingUI.saving = null;
    standingUI.newName = "";
    standingUI.newText = "";
  }
  draw();
}

/** What is typed in the saved-order form for `id`: the one being changed, or the new one. */
function savedValues(id) {
  if (standingUI.saving && standingUI.saving.id === id) return standingUI.saving;
  return { name: standingUI.newName, text: standingUI.newText };
}

/** Puts what is kept in `standingUI` back into the boxes after a page is drawn, and grows each to its words. */
function fillStandingFields(body) {
  for (const field of body.querySelectorAll("[data-field]")) {
    const form = field.closest("form");
    let value;
    if (field.dataset.field === "newDirection") value = standingUI.newDirection;
    else if (field.dataset.field === "editing") value = standingUI.editing?.text ?? "";
    else value = savedValues(form.dataset.id || null)[field.dataset.field] ?? "";
    if (field.value !== value) field.value = value;
    if (field.tagName === "TEXTAREA") growField(field);
  }
}

function growField(field) {
  field.style.height = "auto";
  field.style.height = `${Math.min(220, field.scrollHeight + 2)}px`;
}

document.addEventListener("input", ({ target }) => {
  const name = target.dataset?.field;
  if (!name || !target.closest("#page")) return;
  const form = target.closest("form");
  if (name === "newDirection") standingUI.newDirection = target.value;
  else if (name === "editing" && standingUI.editing) standingUI.editing.text = target.value;
  else {
    const id = form.dataset.id || null;
    if (standingUI.saving && standingUI.saving.id === id) standingUI.saving[name] = target.value;
    else if (name === "name") standingUI.newName = target.value;
    else standingUI.newText = target.value;
  }
  if (target.tagName === "TEXTAREA") growField(target);
});

/* ⌘⏎ in one of these boxes sends its form; Escape leaves a change unsaved. */
document.addEventListener("keydown", (event) => {
  const field = event.target.closest?.("#page [data-field]");
  if (!field) return;
  if (event.key === "Enter" && (event.metaKey || event.ctrlKey) && !event.isComposing) {
    event.preventDefault();
    event.stopImmediatePropagation();
    field.closest("form").requestSubmit();
  } else if (event.key === "Escape" && (standingUI.editing || standingUI.saving?.id)) {
    event.preventDefault();
    event.stopImmediatePropagation();
    if (field.dataset.field === "editing") standingUI.editing = null;
    else standingUI.saving = null;
    draw();
  }
});

/* The court's limits, as the Court Contract has them (DirectionLimits, TemplateLimits, FolderRulesLimits). */
const DIRECTION_LENGTH = 2000;
const DIRECTION_COUNT = 40;
const TEMPLATE_NAME = 80;
const TEMPLATE_TEXT = 20000;
const TEMPLATE_COUNT = 100;
const RULES_FILE_LENGTH = 20000;
