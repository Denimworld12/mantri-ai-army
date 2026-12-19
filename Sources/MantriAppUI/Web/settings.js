"use strict";
/* Draws what stands in front of the court: the settings pages, the setup
   screen shown until MANTRI's tool is ready, and the two dialogs that ask
   before something is deleted. */

/** The settings pages, in the order the list down the left shows them. */
const PAGES = {
  general: { title: "General", icon: "settings", draw: generalPage },
  // appearance.js loads after this file, so its page is reached when it is drawn.
  appearance: { title: "Appearance", icon: "looks", draw: () => appearancePage() },
  folder: { title: "Working folder", icon: "folder", draw: folderPage },
  directions: { title: "Directions", icon: "signpost", draw: directionsPage },
  tools: { title: "Tools", icon: "tools", draw: toolsPage },
  accounts: { title: "Accounts", icon: "person", draw: accountsPage },
  integrations: { title: "Integrations", icon: "plug", draw: integrationsPage },
  keyboard: { title: "Keyboard", icon: "keyboard", draw: keyboardPage },
  kept: { title: "Kept folders", icon: "tray", draw: keptPage },
  saved: { title: "Saved orders", icon: "bookmark", draw: savedOrdersPage },
  orders: { title: "Orders", icon: "list", draw: ordersPage },
  // records.js loads after this file, so its page is reached when it is drawn.
  records: { title: "Records", icon: "chest", draw: () => recordsPage() },
  // watch.js loads after this file, so its page is reached when it is drawn.
  watch: { title: "At work", icon: "watch", draw: () => watchPage() },
};
const PAGE_ORDER = Object.keys(PAGES);

/** Every setting that Find a setting knows: the page it is on, the `data-setting`
    it is drawn with there, its name, and other words the King may look for it by. */
const SETTINGS = [
  { page: "general", id: "opensAtLogin", name: "Open at login", words: "start startup launch log in login boot automatically" },
  { page: "general", id: "notifies", name: "Notifications", words: "notify alerts banners doot report ready failed sound" },
  { page: "general", id: "sounds", name: "Sounds", words: "chime sound audio bell ding mute quiet merge waiting" },
  { page: "general", id: "figureLabel", name: "Under each figure", words: "figure label caption tool task key title name nothing court members" },
  { page: "general", id: "version", name: "Version", words: "about build release number" },
  { page: "appearance", id: "appFont", name: "Letters for the window", words: "font typeface type letters text app window system rounded serif" },
  { page: "appearance", id: "readingFont", name: "Letters for reading", words: "font typeface type letters reading report answers prose serif" },
  { page: "appearance", id: "codeFont", name: "Letters for code", words: "font typeface type letters code monospace mono terminal menlo" },
  { page: "appearance", id: "cardSize", name: "Cards open", words: "card size width wide narrow default fill window large big maximise maximize" },
  { page: "appearance", id: "keepsCardsLarge", name: "Keep cards large", words: "card size fill window large big maximise maximize stay keep" },
  { page: "appearance", id: "stateKey", name: "What the colours mean", words: "colour color state key legend shape mark dot ring tick cross square triangle dash meaning" },
  { page: "folder", id: "folder", name: "Working folder", words: "workspace project directory repository change choose" },
  { page: "folder", id: "merging", name: "Hold for my seal", words: "merge merging card branch hold seal before ask review discard approve" },
  { page: "folder", id: "reviewing", name: "A second reading by ACHARYA", words: "review reviewer acharya careful second read verdict findings rigour" },
  { page: "folder", id: "rules", name: "The folder's own rules", words: "agents.md claude.md copilot instructions skills rules file check" },
  { page: "folder", id: "decisions", name: "Questions from the court", words: "decision decide answer recommended question member choose" },
  { page: "directions", id: "directions", name: "Directions", words: "standing preferences always never rules instructions every order brief" },
  { page: "directions", id: "directionHistory", name: "History of directions", words: "changes past removed changed added when" },
  { page: "saved", id: "saved", name: "Saved orders", words: "templates reuse again repeat give use" },
  { page: "tools", id: "courtDefault", name: "Court default tool", words: "backend claude code codex copilot" },
  { page: "tools", id: "memberTools", name: "Each member's tool", words: "mantri acharya senapati persona backend who runs" },
  { page: "tools", id: "switching", name: "When a tool runs out", words: "switch switching limit allowance fallback another tool" },
  { page: "tools", id: "models", name: "Model", words: "models choose sonnet opus gpt tool" },
  { page: "tools", id: "checkTools", name: "Check the tools again", words: "check again readiness installed version signed in" },
  { page: "accounts", id: "accounts", name: "Accounts", words: "sign in signed login allowance limit usage left" },
  { page: "integrations", id: "github", name: "GitHub sign-in", words: "gh github cli repository clone login integrations" },
  { page: "integrations", id: "signIns", name: "Sign in to the tools", words: "sign in login claude code codex copilot integrations" },
  { page: "accounts", id: "addAccount", name: "Add another account", words: "new account configuration config folder sign in" },
  { page: "accounts", id: "accountChoice", name: "Which account MANTRI and the members use", words: "account choose prefer preferred first mantri members work own" },
  { page: "keyboard", id: "keys", name: "Keyboard shortcuts", words: "keys shortcut hotkey command record change remove restore conflict f6" },
  { page: "keyboard", id: "sendKey", name: "Give an order with", words: "send key return command enter new line submit order box" },
  { page: "keyboard", id: "resetKeys", name: "Reset all keys", words: "keyboard shortcuts restore defaults back as they came" },
  { page: "kept", id: "kept", name: "Kept folders", words: "worktrees branches task folders remove show in finder" },
  { page: "orders", id: "orders", name: "Orders", words: "history past orders by day delete" },
  { page: "records", id: "keepFor", name: "Keep ended orders", words: "data retention how long keep days remove old prune history logs reports" },
  { page: "records", id: "deleteAll", name: "Delete every order", words: "data delete all content clear erase records history files" },
  { page: "records", id: "resetAll", name: "Reset MANTRI", words: "data reset start over factory everything settings clear" },
  { page: "records", id: "goesOut", name: "What goes out from this Mac", words: "privacy data network leaves sent internet service github anthropic openai" },
  { page: "watch", id: "watch", name: "The court at work", words: "watch observe live every all members tasks steps talk usage used tools now" },
];

/** Text as it is compared when looking for a setting: no case, no accents, one kind of quote. */
const plain = (text) =>
  text
    .normalize("NFD")
    .replace(/[\u0300-\u036f]/g, "")
    .replace(/[\u2018\u2019\u02bc`]/g, "'")
    .replace(/[\u201c\u201d]/g, '"')
    .toLowerCase();

/** The settings every word of `query` is found in, those whose name starts with it first. */
function findSettings(query) {
  const words = plain(query).split(/\s+/).filter(Boolean);
  if (!words.length) return [];
  const found = SETTINGS.filter((s) => {
    const text = plain(`${s.name} ${PAGES[s.page].title} ${s.words}`);
    return words.every((w) => text.includes(w));
  });
  const rank = (s) => (plain(s.name).startsWith(words[0]) ? 0 : plain(s.name).includes(words[0]) ? 1 : 2);
  return found.map((s, i) => [rank(s), i, s]).sort((a, b) => a[0] - b[0] || a[1] - b[1]).map(([, , s]) => s);
}

function drawPage() {
  const el = $("#page");
  const wasHidden = el.hidden;
  el.hidden = !ui.page;
  el.inert = !!ui.dialog;
  if (!ui.page) {
    put(el, "");
    if (!wasHidden) focusAfterPage();
    return;
  }
  // The frame is drawn once, so the find field keeps its caret while the King types.
  put(
    el,
    `<header>${iconButton("closePage", "", "Back to the court (Esc)", "back")}<h1>Settings</h1></header><nav aria-label="Settings"><label class="find">${ICONS.find}<input id="find-setting" type="search" data-key="find-setting" placeholder="Find a setting" aria-label="Find a setting" aria-controls="page-list" autocomplete="off" spellcheck="false"></label><div id="page-list"></div></nav><div class="scroll"><div id="page-body"></div></div>`,
  );
  const find = $("#find-setting");
  if (find.value !== ui.findQuery) find.value = ui.findQuery;
  put("#page-list", ui.findQuery.trim() ? foundList(ui.findQuery) : pageList());
  const body = $("#page-body");
  if (body.dataset.page !== ui.page) {
    body.dataset.page = ui.page;
    put(body, "");
    $("#page > .scroll").scrollTop = 0;
  }
  put(body, PAGES[ui.page].draw());
  fillStandingFields(body);
  if (wasHidden) $("#page nav [aria-current=true]").focus();
  if (ui.sought) showSought();
}

function pageList() {
  return PAGE_ORDER.map((id) =>
    button("openPage", id, `${ICONS[PAGES[id].icon]}<span>${PAGES[id].title}</span>`, { look: "tab", more: `aria-current="${id === ui.page}"` }),
  ).join("");
}

function foundList(query) {
  const found = findSettings(query);
  if (!found.length) return `<p class="note none">No setting matches \u201c${escape(query.trim())}\u201d.</p>`;
  return found
    .map((s) =>
      button("goToSetting", `${s.page}/${s.id}`, `<span>${escape(s.name)}</span><span class="note">${PAGES[s.page].title}</span>`, {
        look: "found",
        name: `${s.name}, in ${PAGES[s.page].title}`,
      }),
    )
    .join("");
}

/** Brings the setting the King found into view, marked for a moment, with the focus on it. */
function showSought() {
  const el = $(`#page-body [data-setting="${CSS.escape(ui.sought)}"]`);
  ui.sought = null;
  if (!el) return;
  el.scrollIntoView({ block: "center", behavior: Scene.isStill ? "auto" : "smooth" });
  el.classList.remove("sought");
  void el.offsetWidth;
  el.classList.add("sought");
  const control = el.querySelector("button:not([disabled]), select, input, summary");
  if (control) return control.focus({ preventScroll: true });
  el.tabIndex = -1;
  el.focus({ preventScroll: true });
}

const group = (title, beside, content, setting = "") =>
  `<section class="group" ${setting ? `data-setting="${setting}"` : ""}><header><h2>${title}</h2>${beside}</header>${content}</section>`;
const item = (content, setting = "") => `<div class="item" ${setting ? `data-setting="${setting}"` : ""}>${content}</div>`;
/** Why the last change to a setting did not take, or what was said of it, beside the setting. */
const saidBeside = (text) => (text ? `<p class="refusal">${ICONS.warning}<span>${escape(text)}</span></p>` : "");
/** What the court said of a setting just changed, by the key of its control. */
const refusalOf = (key) => saidBeside(ui.refusals[key]);
/** An on-and-off switch: a button that says whether it is on. */
const toggle = (action, value, name, isOn, more = "") =>
  button(action, value, "<i></i>", { look: "switch", name, more: `role="switch" aria-checked="${isOn}" ${more}` });

function generalPage() {
  const g = ui.general;
  if (!g) return group("General", "", '<p class="note">Reading this Mac\'s settings\u2026</p>') + courtLooksGroup();
  const login = g.opensAtLogin;
  const loginNote = {
    waitingForApproval: `<div class="fact">${ICONS.info}<span>macOS is waiting for you to allow it, in System Settings under General, Login Items.</span>${button("openSystemSettings", "loginItems", "Open Login Items", { look: "button small" })}</div>`,
    unavailable: '<p class="note">Only the installed app can open at login, not a copy run from a build folder.</p>',
  }[login] || "";
  const isRefused = g.notifies && g.permission === "refused";
  const notifyNote = isRefused
    ? `<div class="fact">${ICONS.warning}<span>macOS does not let MANTRI AI Army post notifications, so none are shown.</span>${button("openSystemSettings", "notifications", "Open Notification Settings", { look: "button small" })}</div>`
    : "";
  return group(
    "General",
    "",
    item(
      `<div class="item-row"><div class="words"><span>Open at login</span><span class="note">MANTRI AI Army opens by itself when you log in to this Mac.</span></div>${toggle("toggleGeneral", "opensAtLogin", "Open at login", login === "on" || login === "waitingForApproval", login === "unavailable" ? "disabled" : "")}</div>${loginNote}${saidBeside(g.refusals.opensAtLogin)}`,
      "opensAtLogin",
    ) +
      item(
        `<div class="item-row"><div class="words"><span>Notifications</span><span class="note">DOOT tells you when MANTRI's report is ready, or when an order fails.</span></div>${toggle("toggleGeneral", "notifies", "Notifications", g.notifies)}</div>${notifyNote}${saidBeside(g.refusals.notifies)}`,
        "notifies",
      ) +
      item(`<div class="item-row"><div class="words"><span>Version</span><span class="note">MANTRI AI Army</span></div><span class="mono">${escape(g.version)}</span></div>`, "version"),
  ) + courtLooksGroup();
}
const checkButton = (look = "button small") =>
  button("checkAgain", "", isChecking() ? "Checking…" : "Check again", { look, more: isChecking() ? "disabled" : "" });

function folderPage() {
  const isBusy = runningRecords().length > 0;
  const path = court.workspacePath;
  const choose = button("chooseFolder", "", path ? "Change…" : "Choose Folder…", { look: `button small ${path ? "" : "main"}`, more: isBusy ? "disabled" : "" });
  return group(
    "Working folder",
    "",
    `<p>The court works in one folder at a time and keeps to it.</p>${item(
      `<div class="item-row">${ICONS.folder}<div class="words"><span>${path ? escape(lastFolder(path)) : "None chosen"}</span><span class="path">${escape(path || "")}</span></div>${choose}</div>${isBusy ? '<p class="note">It cannot change while an order is running.</p>' : ""}`,
      "folder",
    )}${path ? mergingSetting() + folderRulesSetting() + stepModeSetting() + stepRulesSetting() + decisionModeSetting() : ""}`,
  );
}

/** Whether the working folder asks before a task's finished work is merged into it. Each folder keeps its own choice. */
function mergingSetting() {
  const asks = court.asksBeforeMerging;
  const menu = `<select data-merging data-key="merging" aria-label="Hold for my seal"><option value="on" ${asks ? "selected" : ""}>Ask me first</option><option value="off" ${asks ? "" : "selected"}>Merge by itself</option></select>`;
  const waiting = court.waitingMerges.length ? ` ${plural(court.waitingMerges.length, "piece of work is", "pieces of work are")} waiting now.` : "";
  return `${item(`<div class="item-row"><div class="words"><span>Hold for my seal</span><span class="note">${asks ? "Finished work waits on its branch for you" : "Finished work is merged into this folder at once"}</span></div>${menu}</div>`, "merging")}
  <p class="note">When this folder asks, a task's finished work is committed on its own branch and shown on a Merge card: why, what changed, and what was checked and what was not. Seal and merge brings it in; Discard keeps it under Kept folders. Changing this leaves work already waiting as it is.${waiting}</p>${reviewSetting(asks)}`;
}

/** Whether this folder has ACHARYA review each piece of held work as soon as it is held. Each folder keeps its own choice. */
function reviewSetting(asks) {
  const reviews = court.reviewsBeforeMerging;
  const reviewer = nameOf("acharya");
  const menu = `<select data-reviewing data-key="reviewing" aria-label="A second reading by ${escape(reviewer)}"><option value="on" ${reviews ? "selected" : ""}>Every piece of work</option><option value="off" ${reviews ? "" : "selected"}>Only when I ask</option></select>`;
  return `${item(`<div class="item-row"><div class="words"><span>A second reading by ${escape(reviewer)}</span><span class="note">${reviews ? `${escape(reviewer)} reviews each piece of work as soon as it waits, and it is merged only once it has passed` : "Ask for it from a Merge card"}</span></div>${menu}</div>`, "reviewing")}
  <p class="note">${escape(reviewer)} reads the work and what it changes, changes nothing, and gives its word on the Merge card: whether it is fit to merge, and what it found. The work still waits for your seal. With every piece of work reviewed, merging waits until ${escape(reviewer)} finds the work sound; you can still merge without its word, after saying so. Each reading uses ${escape(reviewer)}'s tool and its allowance.${asks ? "" : " It applies only while this folder holds work for your seal."}</p>`;
}

/**
 * Whether the working folder asks before every step the app runs for a member (a GitHub action), or runs the safe ones
 * by themselves. Each folder keeps its own choice; Auto works only in a folder the King trusts.
 */
function stepModeSetting() {
  const { stepMode, folderRules } = court.standing;
  const isAuto = stepMode === "autoForSafeSteps";
  const trusted = !!folderRules?.given;
  const menu = `<select data-steps data-key="steps" aria-label="Steps the app runs for the court"><option value="askEveryTime" ${isAuto ? "" : "selected"}>Ask every time</option><option value="autoForSafeSteps" ${isAuto ? "selected" : ""} ${trusted || isAuto ? "" : "disabled"}>Auto for safe steps</option></select>`;
  const summary = !isAuto
    ? "Every step waits for your click"
    : trusted
      ? "Safe steps run without a click; each one is written in the task's activity"
      : "Set to Auto, but nothing runs by itself until you trust this folder";
  return `${item(`<div class="item-row"><div class="words"><span>Steps the app runs for the court</span><span class="note">${escape(summary)}</span></div>${menu}</div>${refusalOf("steps")}`, "steps")}
  <p class="note">Auto for safe steps works only in a folder you trust. Then a step runs without a click when it only reads from GitHub, or copies a repository you named in your order into a new or empty folder inside this one. Making anything on GitHub, a repository you did not name, and anything outside this folder still wait for your click. Pushing, merging and deleting cannot be asked for at all. The court's own commands stay in their sandbox, with no network, either way.</p>`;
}

/** Each kind of step the app runs for the court, in the King's words, and whether it only reads. */
const STEP_KINDS = [
  { kind: "list_repos", title: "List repositories", reads: true },
  { kind: "view_repo", title: "Show a repository", reads: true },
  { kind: "clone_repo", title: "Copy a repository here", reads: false },
  { kind: "create_repo", title: "Make a repository on GitHub", reads: false },
];

/**
 * A switch for each kind of step in the working folder: off, asks, or (for a step that only reads, in a trusted
 * folder) runs without asking. A standing word given from a card shows here, and is taken back here.
 */
function stepRulesSetting() {
  const { stepRules, folderRules } = court.standing;
  const trusted = !!folderRules?.given;
  const rows = STEP_KINDS.map(({ kind, title, reads }) => {
    const rule = stepRules[kind] || "asks";
    const options = [
      `<option value="asks" ${rule === "asks" ? "selected" : ""}>Asks</option>`,
      reads ? `<option value="runs" ${rule === "runs" ? "selected" : ""} ${trusted || rule === "runs" ? "" : "disabled"}>Runs without asking</option>` : "",
      `<option value="off" ${rule === "off" ? "selected" : ""}>Off</option>`,
    ].join("");
    const note =
      rule === "off"
        ? "Switched off: a member that asks is refused"
        : rule === "runs"
          ? trusted
            ? "Runs without your click; each one is written in the task's activity"
            : "Set to run, but it asks until you trust this folder"
          : reads
            ? "Waits for your click, unless Auto for safe steps lets it"
            : "Always waits for your click";
    const key = `step:${kind}`;
    return item(
      `<div class="item-row"><div class="words"><span>${title}</span><span class="note">${escape(note)}</span></div><select data-step-rule="${kind}" data-key="${key}" aria-label="${escape(title)}">${options}</select></div>${refusalOf(key)}`,
      key,
    );
  }).join("");
  return `${rows}<p class="note">A switch for each step. Off refuses it in this folder, whatever the mode above. Only a step that reads can run without asking, and only in a folder you trust; Make it standing on a card sets the same switch.</p>`;
}

/** How the working folder's court members' questions are answered: ask the King, take the recommended answer, or let the member decide. */
function decisionModeSetting() {
  const mode = court.standing.decisionMode || "bringToKing";
  const choices = [
    ["bringToKing", "Bring them to me", "Every question waits for your answer"],
    ["takeRecommended", "Take what the member recommends", "Answered at once with the option the member recommends; you see it on the card"],
    ["leaveToMember", "Leave it to the member", "The member chooses and says in its report what it chose"],
  ];
  const options = choices.map(([value, label]) => `<option value="${value}" ${mode === value ? "selected" : ""}>${label}</option>`).join("");
  const summary = (choices.find(([value]) => value === mode) || choices[0])[2];
  return `${item(`<div class="item-row"><div class="words"><span>Questions from the court</span><span class="note">${escape(summary)}</span></div><select data-decisions data-key="decisions" aria-label="Questions from the court">${options}</select></div>${refusalOf("decisions")}`, "decisions")}
  <p class="note">A plan to approve always waits for you, in every mode. A question with a part that has no recommended or default option waits for you too.</p>`;
}

/** A menu of tools for one member, or for the court's default when `persona` is empty. */
function toolMenu(persona, chosen, name) {
  const options = court.backends.map((b) => `<option value="${escape(b.id)}" ${b.id === chosen ? "selected" : ""}>${escape(b.displayName)}: ${readinessWords(b.readiness).toLowerCase()}</option>`);
  if (persona) {
    const inherited = toolName(court.backendChoice.courtDefault);
    options.unshift(`<option value="" ${chosen ? "" : "selected"}>Court default (${escape(inherited)})</option>`);
  }
  return `<select data-persona="${persona}" data-key="tool:${persona}" aria-label="${escape(name)}">${options.join("")}</select>`;
}

/** The model a tool runs every session on, for a tool that takes a choice. */
function modelMenu(backend) {
  const ids = backend.models.map((m) => m.id);
  if (backend.chosenModel && !ids.includes(backend.chosenModel)) ids.unshift(backend.chosenModel);
  const options = ids.map((id) => `<option value="${escape(id)}" ${id === backend.chosenModel ? "selected" : ""}>${escape(id)}</option>`);
  options.unshift(`<option value="" ${backend.chosenModel ? "" : "selected"}>Default (${escape(backend.defaultModel)})</option>`);
  return `<select data-model="${escape(backend.id)}" data-key="model:${escape(backend.id)}" aria-label="${escape(backend.displayName)}'s model">${options.join("")}</select>`;
}

/** Whether a member whose tool runs out goes on on another tool. */
function switchingMenu() {
  const on = court.backendChoice.switchesTools;
  return `<select data-switching data-key="switching" aria-label="When a tool runs out"><option value="on" ${on ? "selected" : ""}>Switch to another tool</option><option value="off" ${on ? "" : "selected"}>Stay on the chosen tool</option></select>`;
}

function toolsPage() {
  const { courtDefault, overrides } = court.backendChoice;
  const members = court.members.filter((m) => m.kind !== "service");
  // `key` is the menu's own data-key: the court default's menu is "tool:", though its row wears MANTRI's emblem.
  const row = (persona, title, note, menu, setting, key = `tool:${persona}`) =>
    item(
      `<div class="item-row">${emblem(persona, 0.07)}<div class="words"><span class="caps">${title}</span><span class="note">${note}</span></div>${menu}</div>${refusalOf(key)}`,
      setting,
    );
  const tools = court.backends.map((b) => {
    const version = b.readiness.ready ? `<span class="mono mute">${escape(shortVersion(b.readiness.ready.version))}</span>` : "";
    return item(
      `<div class="item-row"><div class="words"><span>${escape(b.displayName)} ${version}</span><span class="note">${abilityWords(b.abilities)}</span></div><span class="chip ${b.readiness.ready ? "cyan" : "warm"}">${readinessWords(b.readiness)}</span></div>` +
        (b.defaultModel
          ? `<div class="item-row"><div class="words"><span>Model</span><span class="note">Every member on ${escape(b.displayName)} runs on it</span></div>${modelMenu(b)}</div>${refusalOf(`model:${b.id}`)}`
          : ""),
      b.defaultModel && !court.backends.slice(0, court.backends.indexOf(b)).some((o) => o.defaultModel) ? "models" : "",
    );
  });
  return (
    group(
      "Who runs on which tool",
      `<span class="spacer"></span><span data-setting="checkTools">${checkButton()}</span>`,
      `<p>Every member runs on the court's default tool unless you choose another here.</p>
      ${row("mantri", "Court default", "Used by everyone without a tool of their own", toolMenu("", courtDefault, "Court default tool"), "courtDefault", "tool:")}
      ${members.map((m, i) => row(m.id, escape(m.name), escape(m.title), toolMenu(m.id, overrides[m.id], `${m.name}'s tool`), i ? "" : "memberTools")).join("")}
      ${item(`<div class="item-row"><div class="words"><span>When a tool runs out</span><span class="note">Every account at its limit, or none signed in</span></div>${switchingMenu()}</div>${refusalOf("switching")}`, "switching")}
      <p class="note">When switching is on, a member whose tool runs out goes on on another tool that is signed in and has room, once for each task, and the order's report says so. This spends that tool's allowance.</p>
      <p class="note">When a member moves to another tool or account, its next session starts afresh there and is given a summary of the work so far from the court's records: the goal, what was decided, where things stand and what is left. Reasoning that was never written down as a decision or a result does not carry over.</p>`,
    ) + group("Tools", "", tools.join(""))
  );
}

function accountRow(account, backend) {
  const isFull = isResting(account);
  const room = account.room == null ? null : Math.round(account.room * 100);
  const state = !account.readiness.ready
    ? readinessWords(account.readiness)
    : isFull
      ? `At its limit until ${isToday(toDate(account.coolingUntil)) ? clock(toDate(account.coolingUntil)) : dayAndClock(toDate(account.coolingUntil))}`
      : room === null
        ? "How much use is left is not known yet"
        : `${room}% of its allowance left`;
  const gauge = isFull || room !== null ? `<div class="gauge ${isFull || room < 15 ? "low" : ""}"><i style="width:${isFull ? 100 : room}%"></i></div>` : "";
  const remove = account.configPath ? button("removeAccount", account.id, ICONS.remove, { look: "", name: `Remove the account ${account.label}` }) : "";
  const windows = allowanceRows(account);
  return `<div class="account"><div class="item-row"><span class="account-name"><b>${escape(account.label)}</b>${remove}</span><span class="spacer"></span><span class="note">${state}</span>${signInButton(account, backend)}</div>${windows || gauge}<p class="path">${escape(account.configPath || "The tool's own sign-in")}</p>${signInNote(account.id)}</div>`;
}

function accountsPage() {
  const tools = court.backends.map((b) => {
    const id = escape(b.id);
    const name = escape(b.displayName);
    const how = b.accounts[0]?.signsInFromApp ? "its sign-in page opens in your browser" : "the Terminal opens with its sign-in command";
    const hint = `<p class="note">Once it is added, choose Sign in beside it: ${how}.</p>`;
    return item(
      `<div class="item-row"><span class="caps cyan">${name}</span><span class="note">${plural(b.accounts.length, "account")}</span></div>${b.accounts.map((a) => accountRow(a, b)).join("")}${accountChoiceMenus(b)}
      <details data-opens="add-${id}" ${ui.opened[`add-${b.id}`] ? "open" : ""} ${b === court.backends[0] ? 'data-setting="addAccount"' : ""}><summary data-key="add-${id}">Add another ${name} account</summary><form class="add" data-backend="${id}">
      <label class="field">Name<input name="label" data-key="label-${id}" placeholder="Such as Work"></label>
      <label class="field">Its own configuration folder<input name="folder" data-key="folder-${id}" required placeholder="Such as ~/.${id}-work"></label>${hint}<div><button class="button small">Add account</button></div></form></details>${refusalOf(`accounts:${b.id}`)}`,
    );
  });
  return group(
    "Accounts",
    `<span class="spacer"></span>${checkButton()}`,
    `<p>The court uses your own sign-ins. When one account reaches its limit, work goes on with the next.</p>${tools.join("")}`,
    "accounts",
  );
}

function keptPage() {
  const rows = [...court.keptWorktrees].reverse().map((kept) => {
    const state = TASK_STATES[kept.status];
    return item(
      `<div class="item-row">${emblem(kept.persona, 0.08)}<div class="words"><span>${escape(kept.summary)}</span><span class="note">${escape(nameOf(kept.persona))}</span></div><span class="chip ${state.colour}">${state.word}</span></div><p class="path">${escape(kept.path)}<br>Branch ${escape(kept.branch)}</p>
      <div class="actions">${kept.mergeable ? button("putBackOnMergeCard", kept.delegationID, "Merge…", { look: "button small main", name: `Merge… the kept work of: ${kept.summary}`, tip: "Put this work back on a Merge card, where Seal and merge brings it in with the same checks as any other work, or Discard keeps it here again." }) : ""}${button("reveal", kept.path, "Show in Finder", { look: "button small", name: `Show in Finder: ${kept.summary}` })}${button("askToRemove", kept.delegationID, "Remove…", { look: "button small bad", name: `Remove… the kept folder of: ${kept.summary}` })}</div>`,
    );
  });
  return group(
    "Kept folders",
    `<span class="mono">${rows.length}</span>`,
    `<p>The work of a task that was stopped, failed, could not be merged into your folder, was not merged at your word, or wrote inside another repository is kept in its own folder and on its own branch. Removing one deletes both. The work of a task that finished can be merged from here: Merge… puts it back on a Merge card.</p>${rows.join("") || '<p class="note">No task folders are kept.</p>'}`,
    "kept",
  );
}

function ordersPage() {
  let day = "";
  const rows = [...court.records].reverse().map((record) => {
    const name = record.order.status === "running" ? "Now" : dayName(toDate(record.order.createdAt));
    const heading = name === day ? "" : `<h3 class="label">${name}</h3>`;
    day = name;
    return heading + orderRow(record);
  });
  const waiting = court.waitingOrderIDs.length;
  return group(
    "Orders",
    `<span class="mono">${waiting} waiting · ${runningRecords().length - waiting} working · ${rows.length} in all</span>`,
    rows.length ? `<div data-list>${rows.join("")}</div>` : '<p class="note">No orders yet.</p>',
    "orders",
  );
}

/* ---------- Setup ---------- */

/** Shown instead of the court until the tool MANTRI runs on is installed and signed in. */
function drawSetup() {
  const el = $("#setup");
  el.hidden = showsCourt();
  el.inert = !!(ui.dialog || ui.page);
  if (el.hidden) return put(el, "");
  const { title, reason, steps } = setupWords();
  const others = isChecking() ? [] : court.backends.filter((b) => b.readiness.ready && b.id !== toolIDOf("mantri"));
  const step = (text) => {
    const install = /^(.*running:) `(.+)`$/.exec(text);
    if (!install) return `<li><span>${inline(text)}</span></li>`;
    return `<li><span>${escape(install[1])}<code class="command">${escape(install[2])}</code></span>${button("copyCommand", install[2], "Copy", { look: "button small", name: "Copy the command" })}</li>`;
  };
  const use = others.map((b) => button("useTool", b.id, `Use ${escape(b.displayName)}`, { look: "button small" })).join("");
  put(
    el,
    `<article class="card">${emblem("mantri", 0.03)}<h1>${escape(title)}</h1><p class="reason">${escape(reason)}</p>${steps.length ? `<ol class="steps">${steps.map(step).join("")}</ol>` : ""}
    <div class="choices">${checkButton("button main")}${button("openPage", "tools", "Tools and accounts")}</div>${use ? `<div class="choices others"><span class="note">Or run the court on a tool that is ready:</span>${use}</div>` : ""}</article>`,
  );
}

/* ---------- Dialogs ---------- */

function dialogWords({ kind, id }) {
  if (kind === "closeTask") return closeTaskWords(id);
  if (kind === "discardWork") {
    const over = mergesOver(id);
    const named = over.map((m) => `"${m.summary}"`).join(", ");
    const one = over.length === 1;
    return {
      title: one ? "Discard this and the work built on it?" : `Discard this and the ${over.length} pieces of work built on it?`,
      text: `Later work of this order was built on this work, so ${one ? "its branch holds" : "their branches hold"} it too: ${named}. Merging ${one ? "it" : "any of them"} would bring this work in, so ${one ? "it is" : "they are"} discarded with it and not merged. All of it stays on its branches, under Kept folders.`,
      yes: one ? "Discard both" : "Discard all",
    };
  }
  if (kind === "mergeWithoutReview") {
    const top = mergeOf(id);
    // The piece itself, or the earlier work under it that would come in with it.
    const passes = (m) => m.review?.state === "given" && m.review.verdict === "sound" && m.review.commit === m.commit;
    const merge = [top, ...mergesUnder(top)].find((m) => m && !passes(m)) || top;
    const reviewer = nameOf(merge?.review?.reviewer || "acharya");
    const review = merge?.review;
    const what = merge === top ? "this work" : `the earlier work it was built on, "${merge.summary}", which comes in with it`;
    const state = !review
      ? `${reviewer} has not reviewed ${what}`
      : review.state === "underway"
        ? `${reviewer} is still reading ${what}, and merging now stops its review`
        : review.state === "unfinished"
          ? `${reviewer}'s review of ${what} did not finish`
          : review.verdict === "sound"
            ? `${reviewer}'s word on ${what} was on an earlier commit`
            : review.verdict
              ? `${reviewer} did not find ${what} fit to merge as it is`
              : `${reviewer} gave no clear word on ${what}`;
    return {
      title: `Merge without ${reviewer}'s word?`,
      text: `This folder asks for ${reviewer}'s word before merging, and ${state}. Merging now goes ahead on your word alone.`,
      yes: "Merge anyway",
    };
  }
  if (kind === "deleteAllContent" || kind === "resetEverything") return clearingWords(kind);
  if (kind === "unsentChoices") return unsentWords();
  if (kind === "resetKeys") {
    return { title: "Reset every key?", text: "Every command goes back to the key it came with, and the keys you changed are forgotten.", yes: "Reset all" };
  }
  if (kind === "removeKept") {
    const branch = court.keptWorktrees.find((k) => k.delegationID === id)?.branch || "";
    return { title: "Remove this task folder?", text: `The folder and the branch ${branch} are deleted. Work on them that was never brought in is lost.`, yes: "Remove" };
  }
  const kept = keptUnder(id).length;
  const folders = kept === 1 ? "is the task folder it kept aside, with its branch" : `are the ${kept} task folders it kept aside, with their branches`;
  return {
    title: "Delete this order?",
    text: kept
      ? `Its report, tasks and activity are removed from the records, and so ${folders}. Work there that was never brought in is lost.`
      : "Its report, tasks and activity are removed from the records.",
    yes: "Delete",
  };
}

function drawDialog() {
  const el = $("#scrim");
  const wasHidden = el.hidden;
  el.hidden = !ui.dialog;
  if (!ui.dialog || ui.dialog.kind !== "tour") el.classList.remove("touring");
  if (!ui.dialog) {
    put(el, "");
    el.tourAt = null;
    if (!wasHidden) focusAfterDialog();
    return;
  }
  // The sleep dialog chooses a time, and has no yes of its own (sleep.js).
  if (ui.dialog.kind === "sleepCard") {
    put(el, sleepDialog(ui.dialog.id));
    if (wasHidden) el.querySelector("button").focus();
    return;
  }
  // The court tour stands in front the way a dialog does (welcome.js).
  if (ui.dialog.kind === "tour") return drawTour(el, wasHidden);
  const { title, text, yes, drop, stay } = dialogWords(ui.dialog);
  // Sending is the way on for unsent choices; dropping them is the one that loses something.
  const isMain = ui.dialog.kind === "closeTask" || ui.dialog.kind === "unsentChoices";
  const dropping = drop ? button("dropChoices", "", drop, { look: "button bad" }) : "";
  put(
    el,
    `<div class="dialog" role="alertdialog" aria-modal="true" aria-labelledby="dialog-title" aria-describedby="dialog-text"><h2 id="dialog-title">${title}</h2><p class="note" id="dialog-text">${escape(text)}</p><footer>${button("cancel", "", stay || "Cancel")}${dropping}${button("confirm", "", yes, { look: isMain ? "button main" : "button bad" })}</footer></div>`,
  );
  if (wasHidden) el.querySelector("button").focus();
}
