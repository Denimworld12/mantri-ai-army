"use strict";
/* What the window knows of the court.

   Everything here comes from CourtEvents and nothing else, and keeps the shapes
   of the Court Contract (CourtContract.version), so a field has the same name on both sides.
   Dates arrive as Swift's JSONEncoder writes them: seconds since 2001. */

const court = {
  isLoaded: false,
  members: [],
  personas: {},
  readiness: { unknown: {} },
  /** What the last finished check found: `readiness`, except while a check runs. */
  lastKnownReadiness: { unknown: {} },
  backends: [],
  backendChoice: { courtDefault: "claude", overrides: {}, switchesTools: true },
  workspacePath: null,
  /** Oldest first, each {order, delegations, activity, report, toolUses, questions}. */
  records: [],
  waitingOrderIDs: [],
  stalls: [],
  keptWorktrees: [],
  /** Whether the working folder asks before a task's work is merged into it. */
  asksBeforeMerging: false,
  /** Finished work held on its branch for the King to merge or discard, oldest first. */
  waitingMerges: [],
  /** What held work changes, line by line, as the court read it when asked: HeldChanges, by task id. */
  heldChanges: {},
  /** What a task's work changes, line by line, as the court last read it for its record's Files tab: TaskChanges, by task id. */
  taskChanges: {},
  /** Whether the working folder has ACHARYA review each piece of held work as soon as it is held. */
  reviewsBeforeMerging: false,
  /** Who is signed in to GitHub's own program, gh: {state, version, path, logins, problem}. */
  github: { state: "unknown", logins: [] },
  /** The GitHub actions court members asked for in this launch, oldest first. */
  githubActions: [],
  /** The sign-ins the King started from the window, by account id ("github" for gh). */
  signIns: {},
  /** The working folder's directions with their history and its own rules, and the King's saved orders (standing.js). */
  standing: { directions: [], history: [], folderRules: null, templates: [], stepMode: "askEveryTime", stepRules: {}, decisionMode: "bringToKing" },
  /** Tasks waiting for a sign-in to their member's tool, oldest first (waits.js). */
  signInWaits: [],
  /** The King's words held for tasks that had no session to take them, oldest first. */
  heldWords: [],
  /** Tasks whose failed session waits to be tried again, oldest first. */
  retryingTaskIDs: [],
  /** Tasks that wait for room on this Mac before they start, oldest first (waits.js). They are among retryingTaskIDs too. */
  roomWaits: [],
  /** Tasks the court stopped trying, held for the King to move, wait on or stop, oldest first (waits.js). */
  stuckTasks: [],
  /** Each task's processes as last read, by task id (record.js). */
  taskProcesses: {},
  /** How long ended orders are kept, in days; null until the King deletes them (records.js). */
  keepForDays: null,
  /** Newest last, each {text, isFolderRefusal}, and each told once. */
  notices: [],
  /** The order whose activity is held. The rest have none: an order can have thousands of lines. */
  loadedOrderID: null,
  /** Orders whose activity has been asked for and has not yet come. */
  askedFor: new Set(),
  /** The messages members are part-way through writing, whole so far, by writingKey. Never kept:
      each is gone once its message is said in full, or its order or task ends. */
  writing: {},
};

/** How many refused folders are told of at once. An older one gives way to a newer. */
const FOLDER_REFUSAL_LIMIT = 3;

/** An enum case as Swift writes it: {"name": {…}}. */
const caseOf = (value) => Object.keys(value)[0];
const toDate = (seconds) => (seconds == null ? null : new Date(seconds * 1000 + 978307200000));

/* ---------- Questions ---------- */

const recordOf = (orderID) => court.records.find((r) => r.order.id === orderID) || null;
const writingKey = (orderID, delegationID) => `${orderID}|${delegationID || ""}`;
/** What is written so far of the message MANTRI (no task) or a task's member is writing; "" when none is. */
const writingOf = (orderID, delegationID) => court.writing[writingKey(orderID, delegationID)] || "";
/** Lets go of the words being written for an order, or for one task of it. */
function stopWriting(orderID, delegationID) {
  for (const key of Object.keys(court.writing)) {
    if (delegationID === undefined ? key.startsWith(`${orderID}|`) : key === writingKey(orderID, delegationID)) delete court.writing[key];
  }
}
const runningRecords = () => court.records.filter((r) => r.order.status === "running");
/** Running, but not taken up yet: MANTRI hears one order at a time. */
const isWaiting = (record) => court.waitingOrderIDs.includes(record.order.id);
const personaState = (id) => court.personas[id] || { persona: id, status: "idle", detail: "", since: null };
/** Whether MANTRI's turn is on the order, as the court says: only then is MANTRI's live line about it. */
const isMantrisTurnOn = (order) => personaState("mantri").orderID === order.id;
const member = (id) => court.members.find((m) => m.id === id) || { id, name: id.toUpperCase(), title: "", kind: "agent" };
const nameOf = (id) => member(id).name;
const stallOf = (delegationID) => court.stalls.find((s) => s.delegationID === delegationID) || null;
const keptUnder = (orderID) => court.keptWorktrees.filter((k) => k.orderID === orderID);
/** The sign-in a task waits for, if it waits for one. */
const signInWaitOf = (delegationID) => court.signInWaits.find((w) => w.delegationID === delegationID) || null;
/** The room on this Mac a task waits for before it starts, if it waits for it. */
const roomWaitOf = (delegationID) => court.roomWaits.find((w) => w.delegationID === delegationID) || null;
/** Whether a task waits for the King's word after an interruption. One whose tool was signed out meanwhile waits for
    a sign-in instead, and carries on by itself once it has one. */
const isInterruptedTask = (task) => !!task.interruptedAt && !signInWaitOf(task.id) && !stuckOf(task.id);
/** The hold on a task the court stopped trying, if it is held. */
const stuckOf = (delegationID) => court.stuckTasks.find((s) => s.delegationID === delegationID) || null;
const mergeOf = (delegationID) => court.waitingMerges.find((m) => m.delegationID === delegationID) || null;
/** A task of any order on record, by its id. */
const taskOf = (id) => court.records.flatMap((r) => r.delegations).find((t) => t.id === id) || null;
/** GitHub actions that wait for the King's click, oldest first; of one order, when it is given. */
const waitingActions = (orderID) => court.githubActions.filter((a) => a.status === "waiting" && (!orderID || a.orderID === orderID));
const actionsOfTask = (delegationID) => court.githubActions.filter((a) => a.delegationID === delegationID);
/** The gh sign-in used for github.com, if one works. */
const githubLogin = () => court.github.logins.find((l) => l.host === "github.com" && l.isActive && l.works) || null;
/** The held work `merge` was built on, and what that was built on, nearest first: merging it brings them in. */
function mergesUnder(merge) {
  const below = [];
  for (let next = mergeOf(merge.builtOn); next && !below.includes(next); next = mergeOf(next.builtOn)) below.push(next);
  return below;
}
/** The held work built on this task's, directly or on work built on it: discarding it discards them too. */
const mergesOver = (delegationID) => court.waitingMerges.filter((m) => mergesUnder(m).some((u) => u.delegationID === delegationID));

/* A step of an approved plan, given out as a task that waits for the tasks of earlier steps to be merged. */

/** What a waiting part waits for, each `{id, task, standing}`: "atWork" (at work or waiting itself), "held" (waiting
    for the King's merge), "merged", or "dropped" (stopped, failed, kept aside, or gone from the records). */
function partWaits(task) {
  return (task.waitsFor || []).map((id) => {
    const earlier = taskOf(id);
    let standing = "dropped";
    if (earlier?.status === "running" || earlier?.status === "waiting") standing = "atWork";
    else if (earlier?.status === "completed" && earlier.delivery?.way !== "kept") standing = mergeOf(id) ? "held" : "merged";
    return { id, task: earlier, standing };
  });
}
/** What a part still waits for: none once it has started. */
const openWaits = (task) => (task.status === "waiting" ? partWaits(task).filter((w) => w.standing !== "merged") : []);
/** The tasks a waiting part waits for that will never be merged: the King chooses whether it starts. */
const droppedWaits = (task) => openWaits(task).filter((w) => w.standing === "dropped");
/** Tasks as the King knows them, such as "MAA-2 (Build it)" or "MAA-2 and MAA-3". */
function waitNames(waits, { withSummary = false } = {}) {
  const names = waits.map((w) => (w.task ? `${taskKey(w.task)}${withSummary ? ` (${w.task.summary})` : ""}` : "a task no longer on record"));
  return names.length > 1 ? `${names.slice(0, -1).join(", ")} and ${names.at(-1)}` : names[0] || "";
}
/** What a waiting part waits for, in a few words: "Waits for MAA-2 to be merged". */
function partWaitWords(task) {
  const open = openWaits(task);
  const dropped = open.filter((w) => w.standing === "dropped");
  if (dropped.length) return `Waits for ${waitNames(dropped)}, which ${dropped.length === 1 ? "was" : "were"} not merged`;
  const held = open.filter((w) => w.standing === "held");
  if (held.length) return `Waits for you to merge ${waitNames(held)}`;
  return open.length ? `Waits for ${waitNames(open)} to be merged` : "Starts in a moment";
}

/** The court is on show, not the setup screen: once MANTRI's tool is found ready, and while it is
    first looked for, so the King can begin typing at once. A later check leaves it there unless it
    finds the tool unusable. */
const showsCourt = () => court.isLoaded && !!(court.lastKnownReadiness.ready || court.lastKnownReadiness.unknown);
const isChecking = () => !!court.readiness.checking;

const toolIDOf = (persona) => court.backendChoice.overrides[persona] || court.backendChoice.courtDefault;
const toolWithID = (id) => court.backends.find((b) => b.id === id) || null;
const TOOL_NAMES = { claude: "Claude Code", codex: "Codex", copilot: "GitHub Copilot" };
const toolName = (id) => toolWithID(id)?.displayName || TOOL_NAMES[id] || id;
const isResting = (account) => toDate(account.coolingUntil) > new Date();

/** Whether a tool has a signed-in account that is not resting at its limit. */
const hasRoom = (tool) => (tool?.accounts || []).some((a) => a.readiness.ready && !isResting(a));

/** When MANTRI's tool has room again, if every signed-in account on it is resting at its limit
    and the court may not take the order on to another tool that MANTRI can run on. */
function firstAccountFreeAt() {
  const id = toolIDOf("mantri");
  const signedIn = (toolWithID(id)?.accounts || []).filter((a) => a.readiness.ready);
  if (!signedIn.length || !signedIn.every(isResting)) return null;
  if (court.backendChoice.switchesTools && court.backends.some((b) => b.id !== id && b.abilities.canRemoveBuiltInTools && hasRoom(b))) return null;
  return new Date(Math.min(...signedIn.map((a) => toDate(a.coolingUntil))));
}

/** Why an order cannot be given right now, or null if it can. Work under way does not stand in the way. */
function orderBlocker() {
  const tool = toolName(toolIDOf("mantri"));
  if (isChecking()) return `Checking ${tool}…`;
  if (court.readiness.unknown) return `Looking for ${tool}…`;
  if (!court.readiness.ready) return `${tool} is not ready.`;
  if (!court.workspacePath) return "Choose a working folder first.";
  const freeAt = firstAccountFreeAt();
  if (!freeAt) return null;
  return (
    `Every ${tool} account is at its usage limit. The first one frees up at ${isToday(freeAt) ? clock(freeAt) : dayAndClock(freeAt)}. ` +
    "If the limit was lifted sooner, choose Check again in Settings, Accounts."
  );
}

/** The "Tools used" part of an order's report: for each member, in the order it first worked,
    each change of the tool it ran on, in sequence (a switch back to its own tool is listed again),
    and any switch the court made. Empty for an order from before tools were
    recorded. The same lines as ToolsUsed.lines in the Court Contract. */
function toolsUsed(record) {
  const lines = [];
  for (const use of record.toolUses || []) {
    let line = lines.find((l) => l.persona === use.persona);
    if (!line) lines.push((line = { persona: use.persona, tools: [], switches: [] }));
    const tool = toolName(use.backend) + (use.model ? ` (${use.model})` : "");
    if (line.tools[line.tools.length - 1] !== tool) line.tools.push(tool);
    if (use.switchedFrom && use.switchReason) {
      const from = toolName(use.switchedFrom);
      const to = toolName(use.backend);
      const said =
        use.switchReason === "limit"
          ? `${from} reached its limit, so it went on on ${to}.`
          : use.switchReason === "keptFailing"
            ? `${from} kept failing, so it went on on ${to}.`
            : use.switchReason === "notOnThisComputer"
              ? `${from} cannot be relied on to confine commands on this PC, so it went on on ${to}.`
              : `No ${from} account was signed in, so it went on on ${to}.`;
      if (!line.switches.includes(said)) line.switches.push(said);
    }
  }
  return lines.map((l) => ({ ...l, tools: l.tools.join(", then ") }));
}

/** An order's activity as it is listed: all but the lines shown above it already. Those are
    MANTRI's last words when they are the report, and the note that repeats why an order ended. */
function shownActivity(record) {
  const shown = [...record.activity];
  const drop = (kind, text) => {
    const i = shown.findLastIndex((a) => a.persona === "mantri" && a.kind === kind);
    if (i >= 0 && shown[i].text.trim() === text.trim()) shown.splice(i, 1);
  };
  if (record.report) drop("said", record.report.text);
  if (record.order.failure) drop("note", record.order.failure);
  return shown;
}

/* ---------- Changes ---------- */

function addNotice(text, isFolderRefusal = false) {
  if (court.notices.some((n) => n.text === text)) return;
  court.notices.push({ text, isFolderRefusal });
  const refusals = court.notices.filter((n) => n.isFolderRefusal);
  if (refusals.length > FOLDER_REFUSAL_LIMIT) court.notices.splice(court.notices.indexOf(refusals[0]), 1);
}

function setReadiness(readiness) {
  court.readiness = readiness;
  if (!readiness.checking) court.lastKnownReadiness = readiness;
}

function setBackends(backends, choice) {
  court.backends = backends;
  // A dictionary whose keys are not strings is written as a flat list: key, value, key, value.
  const flat = choice.overrides;
  const overrides = {};
  for (let i = 0; i < flat.length; i += 2) overrides[flat[i]] = flat[i + 1];
  court.backendChoice = { courtDefault: choice.courtDefault, overrides, switchesTools: choice.switchesTools !== false };
}

/** The court's Standing as the window holds it: every part there, even from a court that sends none. */
const standingOf = (s) => ({
  directions: s?.directions ?? [],
  history: s?.history ?? [],
  folderRules: s?.folderRules ?? null,
  templates: s?.templates ?? [],
  stepMode: s?.stepMode ?? "askEveryTime",
  stepRules: s?.stepRules ?? {},
  decisionMode: s?.decisionMode ?? "bringToKing",
});

const newRecord = (order) => ({ order, delegations: [], activity: [], report: null, toolUses: [], questions: [], attachments: [] });

/** Whether an order's activity is held: the loaded order's, or a follow-up's that began on the open card. */
const holdsActivity = (record) => court.loadedOrderID === record.order.id || !!record.isHeldInThread;

/** Lets go of one order's activity, and of its follow-ups', and takes on another's. */
function holdActivity(record) {
  const left = recordOf(court.loadedOrderID);
  if (left && left.order.id !== record.order.id) left.activity = [];
  for (const r of court.records) {
    if (!r.isHeldInThread || isInThreadOf(record.order.id, r.order.id)) continue;
    r.activity = [];
    delete r.isHeldInThread;
  }
  court.loadedOrderID = record.order.id;
}

/** What each CourtEvent changes, and what the window makes of it. */
const TAKE = {
  snapshot({ _0: s }) {
    Object.assign(court, {
      isLoaded: true,
      members: s.court,
      personas: Object.fromEntries(s.personas.map((p) => [p.persona, p])),
      workspacePath: s.workspacePath ?? null,
      records: s.orders.map((r) => ({ ...r, report: r.report ?? null, toolUses: r.toolUses ?? [], questions: r.questions ?? [], attachments: r.attachments ?? [] })),
      waitingOrderIDs: s.waitingOrderIDs,
      stalls: s.stalls,
      keptWorktrees: s.keptWorktrees,
      asksBeforeMerging: !!s.asksBeforeMerging,
      waitingMerges: s.waitingMerges ?? [],
      heldChanges: {},
      taskChanges: {},
      reviewsBeforeMerging: !!s.reviewsBeforeMerging,
      github: s.github ?? { state: "unknown", logins: [] },
      githubActions: s.githubActions ?? [],
      signIns: Object.fromEntries((s.signIns ?? []).map((p) => [p.id, p])),
      standing: standingOf(s.standing),
      signInWaits: s.signInWaits ?? [],
      heldWords: s.heldWords ?? [],
      retryingTaskIDs: s.retryingTaskIDs ?? [],
      roomWaits: s.roomWaits ?? [],
      stuckTasks: s.stuckTasks ?? [],
      taskProcesses: {},
      keepForDays: s.keepForDays ?? null,
      loadedOrderID: null,
      writing: {},
    });
    court.askedFor.clear();
    forgetWatch();
    setReadiness(s.readiness);
    setBackends(s.backends, s.backendChoice);
  },
  readinessChanged({ _0: readiness }) {
    setReadiness(readiness);
  },
  backendsChanged({ _0: backends, _1: choice }) {
    setBackends(backends, choice);
    settingsAnswered();
  },
  workspaceChanged({ path }) {
    court.workspacePath = path ?? null;
  },
  personaChanged({ _0: state }) {
    court.personas[state.persona] = state;
  },
  orderChanged({ _0: order }) {
    const record = recordOf(order.id);
    if (!record) {
      const added = newRecord(order);
      court.records.push(added);
      // A follow-up written on the open card is seen in its thread, and the card stays. It is new,
      // so it has no activity yet: what it gets from now on is all of it, and the thread shows it.
      if (order.followUpOf && ui.card && isInThreadOf(ui.card, order.id)) {
        added.isHeldInThread = true;
        return;
      }
      // A new order has no activity yet, so it is all here.
      holdActivity(added);
      const given = attachmentsGiven(order.text);
      filesSent(order.id, given);
      keepGivenFiles(order.id, given);
      orderGiven();
      return;
    }
    const before = record.order.status;
    record.order = order;
    if (order.status !== "running") stopWriting(order.id);
    if (order.status === "running" || order.status === before) return;
    court.waitingOrderIDs = court.waitingOrderIDs.filter((id) => id !== order.id);
    court.stalls = court.stalls.filter((s) => s.orderID !== order.id);
    orderEnded(record);
  },
  delegationChanged({ _0: task }) {
    const record = recordOf(task.orderID);
    if (!record) return;
    const i = record.delegations.findIndex((t) => t.id === task.id);
    const before = record.delegations[i]?.status;
    const wasDelivered = !!record.delegations[i]?.delivery;
    if (i < 0) record.delegations.push(task);
    else record.delegations[i] = task;
    if (task.status !== "running") stopWriting(task.orderID, task.id);
    if (task.status !== before) taskChanged(task);
    if (task.delivery && !wasDelivered) delivered(task);
  },
  activity({ _0: line }) {
    // The message being written has come whole.
    if (line.kind === "said") stopWriting(line.orderID, line.delegationID ?? null);
    // An order whose activity is not held gets it all when it is loaded.
    const record = recordOf(line.orderID);
    if (record && holdsActivity(record)) record.activity.push(line);
    // The page of the court at work counts every order's lines (watch.js).
    watchHears(line);
  },
  replyWriting({ _0: draft }) {
    const key = writingKey(draft.orderID, draft.delegationID);
    const record = recordOf(draft.orderID);
    const task = draft.delegationID && record?.delegations.find((t) => t.id === draft.delegationID);
    // Only words of work still going on are shown; a draft that comes late for work that ended is not.
    const isLive = record?.order.status === "running" && (!draft.delegationID || task?.status === "running");
    if (draft.text && isLive) court.writing[key] = draft.text;
    else delete court.writing[key];
  },
  reportArrived({ _0: report }) {
    const record = recordOf(report.orderID);
    if (!record) return;
    record.report = report;
    reportCarried(record);
  },
  stallsChanged({ _0: stalls }) {
    const isNew = stalls.length > court.stalls.length;
    court.stalls = stalls;
    if (isNew) stallFlagged();
  },
  waitingOrdersChanged({ _0: ids }) {
    court.waitingOrderIDs = ids;
  },
  orderLoaded({ _0: record }) {
    const i = court.records.findIndex((r) => r.order.id === record.order.id);
    court.askedFor.delete(record.order.id);
    if (i < 0) return;
    watchLoaded(record);
    const loaded = { ...record, report: record.report ?? null, toolUses: record.toolUses ?? [], questions: record.questions ?? [], attachments: record.attachments ?? [] };
    // Only the order on show holds its activity, with the follow-ups in its card's thread; the King may have moved on.
    if (orderOnShow() === court.records[i]) {
      court.records[i] = loaded;
      holdActivity(loaded);
    } else if (ui.card && ui.card !== record.order.id && isInThreadOf(ui.card, record.order.id)) {
      court.records[i] = Object.assign(loaded, { isHeldInThread: true });
    }
  },
  toolUsed({ _0: use }) {
    recordOf(use.orderID)?.toolUses.push(use);
  },
  attachmentsKept({ orderID, attachments }) {
    const record = recordOf(orderID);
    if (record) record.attachments = attachments;
  },
  attachmentLoaded(loaded) {
    fileCame(loaded);
  },
  orderDeleted({ orderID }) {
    const taken = recordOf(orderID);
    court.records = court.records.filter((r) => r.order.id !== orderID);
    court.waitingOrderIDs = court.waitingOrderIDs.filter((id) => id !== orderID);
    court.stalls = court.stalls.filter((s) => s.orderID !== orderID);
    court.keptWorktrees = court.keptWorktrees.filter((k) => k.orderID !== orderID);
    court.waitingMerges = court.waitingMerges.filter((m) => m.orderID !== orderID);
    court.githubActions = court.githubActions.filter((a) => a.orderID !== orderID || a.status === "running");
    court.signInWaits = court.signInWaits.filter((w) => w.orderID !== orderID);
    court.roomWaits = court.roomWaits.filter((w) => w.orderID !== orderID);
    court.heldWords = court.heldWords.filter((w) => w.orderID !== orderID);
    court.stuckTasks = court.stuckTasks.filter((s) => s.orderID !== orderID);
    court.askedFor.delete(orderID);
    if (court.loadedOrderID === orderID) court.loadedOrderID = null;
    filesForgotten(orderID);
    orderForgotten(orderID);
    orderTakenBack(taken);
  },
  keptWorktreesChanged({ _0: kept }) {
    court.keptWorktrees = kept;
    // Kept work asked back onto a Merge card that is still kept was not put there: the court said why.
    for (const id of ui.puttingBack) if (!mergeOf(id) && kept.some((k) => k.delegationID === id)) ui.puttingBack.delete(id);
  },
  askBeforeMergingChanged({ asks }) {
    court.asksBeforeMerging = asks;
  },
  waitingMergesChanged({ _0: merges }) {
    const before = court.waitingMerges;
    court.waitingMerges = merges;
    // Changes read before the work was merged, discarded or told again are of what is no longer held.
    const same = (a, b) => a.commit === b.commit && JSON.stringify(a.files) === JSON.stringify(b.files);
    for (const id of Object.keys(court.heldChanges)) {
      const was = before.find((m) => m.delegationID === id);
      const now = mergeOf(id);
      if (!now || !was || !same(was, now)) delete court.heldChanges[id];
    }
    mergesChanged(before);
  },
  heldChangesRead({ _0: changes }) {
    // Only of work still held at that commit: what was merged or told again since is read again if it is on show.
    if (mergeOf(changes.delegationID)?.commit === changes.commit) court.heldChanges[changes.delegationID] = changes;
    changesRead(changes.delegationID);
  },
  taskChangesRead({ _0: changes }) {
    // Kept with what the window took the task to be when it asked, so a reading that says why it could not be made answers that ask.
    court.taskChanges[changes.delegationID] = { ...changes, askedAs: ui.askedTaskChanges.get(changes.delegationID) };
    ui.askedTaskChanges.delete(changes.delegationID);
  },
  reviewBeforeMergingChanged({ reviews }) {
    court.reviewsBeforeMerging = reviews;
  },
  githubChanged({ _0: status }) {
    court.github = status;
  },
  githubActionChanged({ _0: action }) {
    const i = court.githubActions.findIndex((a) => a.id === action.id);
    const before = court.githubActions[i]?.status;
    if (i < 0) court.githubActions.push(action);
    else court.githubActions[i] = action;
    if (action.status !== before) githubActionChanged(action);
  },
  signInChanged({ _0: progress }) {
    court.signIns[progress.id] = progress;
  },
  signInWaitsChanged({ _0: waits }) {
    const before = court.signInWaits;
    court.signInWaits = waits;
    signInWaitsChanged(before);
  },
  heldWordsChanged({ _0: words }) {
    court.heldWords = words;
  },
  retryingTasksChanged({ _0: ids }) {
    court.retryingTaskIDs = ids;
  },
  roomWaitsChanged({ _0: waits }) {
    court.roomWaits = waits;
  },
  stuckTasksChanged({ _0: stuck }) {
    const before = court.stuckTasks;
    court.stuckTasks = stuck;
    stuckTasksChanged(before);
  },
  taskProcessesRead({ _0: read }) {
    court.taskProcesses[read.delegationID] = read;
    processesAsked.delete(read.delegationID);
  },
  notice({ _0: text }) {
    addNotice(text);
    tell(text);
  },
  settingRefused({ _0: text }) {
    if (sayBesideSetting(text)) return;
    addNotice(text);
    tell(text);
  },
  folderRefused({ _0: text }) {
    addNotice(text, true);
    tell(text);
  },
  replyRefused(refusal) {
    replyRefused(refusal);
  },
  questionChanged({ _0: question }) {
    const record = recordOf(question.orderID);
    if (!record) return;
    const i = record.questions.findIndex((q) => q.id === question.id);
    const wasOpen = record.questions[i]?.status === "open";
    if (i < 0) record.questions.push(question);
    else record.questions[i] = question;
    questionChanged(question, wasOpen);
  },
  answerRefused(refusal) {
    answerRefused(refusal);
  },
  standingChanged({ _0: standing }) {
    court.standing = standingOf(standing);
    settingsAnswered();
  },
  keepForChanged({ days }) {
    court.keepForDays = days ?? null;
    settingsAnswered();
  },
  orderRefused({ text, reason }) {
    addNotice(reason);
    tell(reason);
    // Back into the box it was sent from, before anything typed since.
    ui.draft = ui.draft ? `${text}\n${ui.draft}` : text;
    attachmentsBack(text);
  },
};

/** Takes one CourtEvent. Before the first snapshot there is nothing to change. */
function take(event) {
  const name = caseOf(event);
  if (court.isLoaded || name === "snapshot" || name === "notice") TAKE[name]?.(event[name]);
}
