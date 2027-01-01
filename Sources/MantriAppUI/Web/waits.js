"use strict";
/* What a task waits on, and the cards the King answers it on.

   A task SARATHI flagged as gone quiet gets a Stuck card at the top of its
   order's card: what it waits on, what has been tried, and Prompt it, Give
   it more time, Hand back to MANTRI and Discard. The reply box below the
   proceedings prompts it in the King's own words.

   A task whose member's tool has nobody signed in waits for a sign-in, its
   work kept, and gets a Sign-in card in plain words: sign in, check again,
   or move the task to another tool that is signed in.

   A task whose member runs commands waits to start while this Mac is short
   of memory or its processors are busy, and gets a Room card: what the Mac
   is short of, that it starts by itself once there is room, and Start now.

   A task the court stopped trying, because its tool answered every try with
   an error, cut its reply off at its length limit, or its member's session
   kept ending abruptly, gets a Held card: which tool, what it said last, how
   many tries, and Wait and try again, Move to another tool, or Stop.

   Words the King writes that cannot be taken up yet are saved: for a task
   with no session (waiting for a sign-in, or to start again after an error)
   the court holds them, and a follow-up waits in MANTRI's queue. The line at
   the foot of the thread says what they wait on and who reads them next.
   The line keeps its room when it is empty, so the thread never jumps.

   Loaded after window.js, so its actions join the rest. */

/* ---------- Words ---------- */

/** "40 seconds", "6 minutes", "2 hours". */
function quietLength(seconds) {
  if (seconds < 90) return plural(Math.max(1, Math.round(seconds)), "second");
  if (seconds < 90 * 60) return plural(Math.round(seconds / 60), "minute");
  return plural(Math.round(seconds / 3600), "hour");
}
const stuckTime = (date) => (isToday(date) ? clock(date) : dayAndClock(date));

/** Where a flag is in the stack: the same key waitingItems gives it (cards.js). */
const stallKey = (stall) => `stall:${stall.delegationID || stall.orderID}`;

/** What a prompt says when the King has written nothing of their own. */
const promptWords = (stall) =>
  `SARATHI has heard nothing from you${stall ? ` for ${quietLength(stall.quietSeconds)}` : " for a while"}. ` +
  "Say in a line where you are and what, if anything, you are waiting on. Then carry on, or, if you are stuck, hand back what you have with the report tool.";

/** Whether a task has no session to take the King's words now: they are saved and told to it when it carries on. */
const isHeldTask = (task) => !!signInWaitOf(task.id) || !!stuckOf(task.id) || court.retryingTaskIDs.includes(task.id);

/* ---------- What the open card shows ---------- */

/** The orders a card's thread holds: its own and those that follow it up. */
const threadOrderIDs = (record) => [record, ...followUpsOf(record.order.id)].map((r) => r.order.id);

/** SARATHI's flags on what the card shows: the open task's, or those of every order in the thread. */
function stallsInView(record, task) {
  if (task) return court.stalls.filter((s) => s.delegationID === task.id);
  const ids = threadOrderIDs(record);
  return court.stalls.filter((s) => ids.includes(s.orderID));
}

/** The sign-ins waited for by what the card shows. */
function signInWaitsInView(record, task) {
  if (task) return court.signInWaits.filter((w) => w.delegationID === task.id);
  const ids = threadOrderIDs(record);
  return court.signInWaits.filter((w) => ids.includes(w.orderID));
}

/** The waits for room on this Mac of what the card shows. */
function roomWaitsInView(record, task) {
  if (task) return court.roomWaits.filter((w) => w.delegationID === task.id);
  const ids = threadOrderIDs(record);
  return court.roomWaits.filter((w) => ids.includes(w.orderID));
}

/** The tasks held by what the card shows. */
function stuckInView(record, task) {
  if (task) return court.stuckTasks.filter((s) => s.delegationID === task.id);
  const ids = threadOrderIDs(record);
  return court.stuckTasks.filter((s) => ids.includes(s.orderID));
}

/** The Sign-in, Held, Room and Stuck cards at the top of an order's card, or of a task's own work. The first has the
    card's keys, unless a question on the card has them. */
function waitCards(record, task) {
  const isKeyed = !activeQuestion(record);
  const cards = [
    ...signInWaitsInView(record, task).map((w) => (i) => signInCard(w, isKeyed && i === 0)),
    ...stuckInView(record, task).map((s) => (i) => heldCard(s, isKeyed && i === 0)),
    ...roomWaitsInView(record, task).map((w) => (i) => roomCard(w, isKeyed && i === 0)),
    ...stallsInView(record, task).map((s) => (i) => stuckCard(s, isKeyed && i === 0)),
  ];
  return cards.map((card, i) => card(i)).join("");
}

/* ---------- The Stuck card ---------- */

/** The work a task had in hand when it went quiet, read from its activity: "its command … to come back", and so on. */
function waitsOnWords(record, task) {
  if (!task) return "MANTRI's next word on this order";
  const isLoaded = court.loadedOrderID === record?.order.id;
  const last = isLoaded ? record.activity.findLast((a) => a.delegationID === task.id && ["tool", "said", "refused"].includes(a.kind)) : null;
  if (!last) return `its first step; it started at ${stuckTime(toDate(task.startedAt))}`;
  const when = stuckTime(toDate(last.at));
  if (last.kind === "tool") return `its command <span class="mono">${escapeCommand(last.text.split("\n")[0])}</span> to come back; it began at ${when}`;
  const words = last.text.split("\n")[0];
  return `its next step; its last word was at ${when}: “${inline(words.length > 140 ? `${words.slice(0, 139)}…` : words)}”`;
}

/** What has been tried since the session went quiet: SARATHI's flag, the King's prompts, more time given, tries after an error. */
function triedLines(stall, record, task) {
  const lines = [`SARATHI flagged it at ${stuckTime(toDate(stall.flaggedAt))}, after ${quietLength(stall.quietSeconds)} without a word.`];
  if (!record || court.loadedOrderID !== record.order.id) return lines;
  const id = task?.id ?? null;
  const own = record.activity.filter((a) => (a.delegationID ?? null) === id);
  const firstFlag = own.findIndex((a) => a.persona === "sarathi" && a.text.startsWith("Flagged"));
  own.forEach((a, i) => {
    const when = stuckTime(toDate(a.at));
    if (a.kind === "told" && firstFlag >= 0 && i > firstFlag) lines.push(`You prompted it at ${when}: “${a.text.split("\n")[0]}”`);
    else if (a.persona === "sarathi" && a.text.startsWith("The King gave it more time")) lines.push(`You gave it more time at ${when}.`);
    else if (a.kind === "note" && isTroubleNote(a.text)) lines.push(`It was started again after an error at ${when}.`);
  });
  // The flag first, then the newest of the rest.
  return lines.length > 6 ? [lines[0], ...lines.slice(-5)] : lines;
}

function stuckCard(stall, isKeyed) {
  const record = recordOf(stall.orderID);
  const task = stall.delegationID ? record?.delegations.find((t) => t.id === stall.delegationID) : null;
  const who = nameOf(stall.persona);
  const key = stallKey(stall);
  const k = (n) => (isKeyed ? ` <kbd>⌘${n}</kbd>` : "");
  const tried = triedLines(stall, record, task)
    .map((line) => `<li>${escape(line)}</li>`)
    .join("");
  let buttons;
  let help;
  if (task) {
    const target = record && recordOf(ui.card) ? replyTarget(recordOf(ui.card)) : null;
    const isOurs = target?.key === `task:${task.id}`;
    const hasWords = isOurs && !!(ui.replies[target.key] || "").trim();
    help = hasWords
      ? "Prompt it sends what you wrote in the box below the proceedings."
      : isOurs
        ? `Prompt it asks ${who} where it stands. To say more, write in the box below the proceedings first.`
        : `Prompt it asks ${who} where it stands. Open its work to prompt it in your own words.`;
    buttons =
      button("discardTask", task.id, `Discard${k(4)}`, { look: "button bad", name: `Discard: stop ${who}'s task for good. Its work so far is kept aside` }) +
      button("handBack", task.id, `Hand back to MANTRI${k(3)}`, { name: "Hand back to MANTRI: stop the task, and MANTRI may give it out again" }) +
      button("keepWaiting", key, `Give it more time${k(2)}`, { look: "button ghost", name: "Give it more time: SARATHI flags it again if it stays quiet" }) +
      button("promptTask", task.id, `Prompt it${k(1)}`, { look: "button main", name: `Prompt ${who}: ask where it stands` });
  } else {
    help = "MANTRI cannot be written to in the middle of its turn. Give it more time, or stop the order.";
    buttons =
      button("stopOrder", stall.orderID, `Stop the order${k(2)}`, { look: "button bad", name: "Stop the order" }) +
      button("keepWaiting", key, `Give it more time${k(1)}`, { look: "button main", name: "Give it more time: SARATHI flags it again if it stays quiet" });
  }
  const id = `stuck-${escape(stall.delegationID || stall.orderID)}`;
  return `<section class="decision wait-card stuck" data-wait="${escape(key)}" aria-labelledby="${id}">
  <div class="decision-top"><span class="kind for-attention">Stuck</span> <span class="emblem red">${emblem(stall.persona, 0.1)}</span><b>${escape(who)}</b> <span class="mute">has gone quiet</span><span class="spacer"></span> <span class="mono mute">${clock(toDate(stall.flaggedAt))}</span></div>
  <h3 id="${id}">No word from ${escape(who)} for ${quietLength(stall.quietSeconds)}.</h3>
  <dl class="wait-facts"><dt>Waits on</dt><dd>${waitsOnWords(record, task)}</dd><dt>Tried</dt><dd><ul>${tried}</ul></dd></dl>
  <p class="note">${escape(help)}</p>
  <footer class="decision-foot"><span class="spacer"></span>${buttons}</footer></section>`;
}

/** Whether a line of a task's activity says its session ended with an error and it is tried again. */
const isTroubleNote = (text) => text.startsWith("The session ended with an error") || / cut the reply off at its length limit: /.test(text);

/* ---------- The Held card ---------- */

/** Whether a task is held because its member's sessions on the tool keep crashing, counted across its tasks. */
const isCrashLoop = (stuck) => stuck.why === "crashing" && stuck.crashes != null;

/** What the Held card's heading says has gone wrong, in the King's words. */
function heldHeading(stuck) {
  const who = nameOf(stuck.persona);
  const tool = toolName(stuck.backend);
  if (isCrashLoop(stuck)) return `${who} keeps crashing on ${tool}, so its task is held.`;
  if (stuck.why === "crashing") return `${who}'s session on ${tool} ended abruptly on its last try, so the task is held.`;
  if (stuck.why === "lengthLimit") return `${tool} keeps cutting ${who}'s reply off at its length limit, so the task is held.`;
  return `${tool} keeps refusing ${who}'s task, so the task is held.`;
}

/** A span of seconds in words: "3 minutes", "45 seconds". */
function spanWords(seconds) {
  const whole = Math.round(seconds);
  return whole >= 60 && whole % 60 === 0 ? plural(whole / 60, "minute") : plural(whole, "second");
}

/** What the tries came to, in a line. Crashes are counted across the member's tasks on the tool, and said so. */
function heldTries(stuck) {
  const tries = plural(stuck.tries, "try", "tries");
  if (isCrashLoop(stuck)) {
    const who = nameOf(stuck.persona);
    return `${who}'s sessions on ${toolName(stuck.backend)} ended abruptly, without an answer from the tool, ${plural(stuck.crashes, "time")} within ${spanWords(stuck.crashSpan ?? 0)}, counting all its tasks there. This task had ${tries}.`;
  }
  if (stuck.why === "crashing") return `${tries}; the last ended abruptly, without an answer from the tool.`;
  if (stuck.why === "lengthLimit") return `${tries}; the reply was cut off at the tool's length limit, not refused for another reason.`;
  return `${tries}, each answered with an error.`;
}

function heldCard(stuck, isKeyed) {
  const who = nameOf(stuck.persona);
  const tool = toolName(stuck.backend);
  const k = (n) => (isKeyed ? ` <kbd>⌘${n}</kbd>` : "");
  const isWaiting = !!stuck.triesAgainAt;
  const error = stuck.lastError.length > 400 ? `${stuck.lastError.slice(0, 399)}…` : stuck.lastError;
  const others = stuck.movableTo.map(toolName);
  const move = others.length
    ? `Or move it to ${escape(others.join(" or "))}: it starts afresh there, with a summary of the work so far.`
    : `No other tool that ${escape(who)} may run on is signed in, so it can go on only on ${escape(tool)}.`;
  const waiting = isWaiting
    ? `<p><b>Waiting.</b> It tries again on ${escape(tool)} at ${escape(stuckTime(toDate(stuck.triesAgainAt)))}, as many times as at first.</p>`
    : `<p>Its work so far is kept. Wait, and it tries again on ${escape(tool)} in a few minutes, as many times as at first.</p>`;
  const moves = stuck.movableTo
    .map((id, i) =>
      button("moveTask", `${stuck.delegationID}|${id}`, `Move to ${escape(toolName(id))}${i === 0 ? k(2) : ""}`, {
        name: `Move the task to ${toolName(id)}: it starts afresh there with a summary of the work so far`,
      }),
    )
    .join("");
  const wait = button("waitOnStuckTask", stuck.delegationID, isWaiting ? "Waiting…" : `Wait and try again${k(1)}`, {
    look: "button main",
    name: `Wait and try again: ${who} tries ${tool} again in a few minutes`,
    off: isWaiting ? `${who} is already waiting to try ${tool} again.` : "",
  });
  const id = `held-${escape(stuck.delegationID)}`;
  return `<section class="decision wait-card held" data-wait="held:${escape(stuck.delegationID)}" aria-labelledby="${id}">
  <div class="decision-top"><span class="kind for-attention">Held</span> <span class="emblem red">${emblem(stuck.persona, 0.1)}</span><b>${escape(who)}</b> <span class="mute">${isCrashLoop(stuck) ? "keeps crashing" : `stuck on ${escape(tool)}`}</span><span class="spacer"></span> <span class="mono mute">${clock(toDate(stuck.since))}</span></div>
  <h3 id="${id}">${escape(heldHeading(stuck))}</h3>
  <dl class="wait-facts"><dt>Tool</dt><dd>${escape(tool)}</dd><dt>${stuck.why === "crashing" ? "Last end" : "Last error"}</dt><dd class="held-error">${escape(error)}</dd><dt>Tries</dt><dd>${escape(heldTries(stuck))}</dd></dl>
  ${waiting}<p class="note">${move}</p>
  <footer class="decision-foot"><span class="spacer"></span>${button("stopTask", stuck.delegationID, `Stop the task${k(3)}`, { look: "button bad", name: `Stop ${who}'s task` })}${moves}${wait}</footer></section>`;
}

/* ---------- The Sign-in card ---------- */

function signInCard(wait, isKeyed) {
  const who = nameOf(wait.persona);
  const tool = toolName(wait.backend);
  const account = toolWithID(wait.backend)?.accounts.find((a) => a.id === wait.accountID) || null;
  // The tool's own account goes by the tool's name; another, by the King's name for it as well.
  const where = account && account.configPath ? `${tool} (${account.label})` : tool;
  const k = (n) => (isKeyed ? ` <kbd>⌘${n}</kbd>` : "");
  const progress = court.signIns[wait.accountID];
  const how = account ? `<p class="note">${signInHow(account)}</p>` : "";
  const others = wait.movableTo.map(toolName);
  const move = others.length
    ? `<p>Or move the task to ${escape(others.join(" or "))}, which ${others.length > 1 ? "are" : "is"} signed in. It starts afresh there, with a summary of the work so far.</p>`
    : `<p class="note">No other tool that ${escape(who)} may run on is signed in, so the task can go on only once ${escape(tool)} is.</p>`;
  const moves = wait.movableTo
    .map((id, i) =>
      button("moveTask", `${wait.delegationID}|${id}`, `Move to ${escape(toolName(id))}${i === 0 ? k(2) : ""}`, {
        name: `Move the task to ${toolName(id)}: it starts afresh there with a summary of the work so far`,
      }),
    )
    .join("");
  const checking = isChecking() || caseOf(account?.readiness || { unknown: {} }) === "checking";
  const check =
    progress && progress.stage !== "inBrowser"
      ? button("checkAgain", "", checking ? "Checking…" : "Check again", { name: `Check again whether ${tool} is signed in`, off: checking ? "It is being checked now." : "" })
      : "";
  const signIn = button("signIn", wait.accountID, `Sign in to ${escape(tool)}${k(1)}`, {
    look: "button main",
    name: `Sign in to ${where}`,
    tip: account?.signsInFromApp ? "Opens the sign-in page in your browser" : account ? `Opens the Terminal with ${account.signInCommand}` : "",
  });
  const id = `sign-in-${escape(wait.delegationID)}`;
  return `<section class="decision wait-card sign-in" data-wait="signin:${escape(wait.delegationID)}" aria-labelledby="${id}">
  <div class="decision-top"><span class="kind for-attention">Sign-in</span> <span class="emblem warm">${emblem(wait.persona, 0.1)}</span><b>${escape(who)}</b> <span class="mute">needs a sign-in</span><span class="spacer"></span> <span class="mono mute">${clock(toDate(wait.since))}</span></div>
  <h3 id="${id}">Nobody is signed in to ${escape(where)}, so ${escape(who)}'s task waits.</h3>
  <p>Its work so far is kept. Sign in, and ${escape(who)} carries on where it stopped. The sign-in stays with ${escape(tool)}; the court never sees it.</p>
  ${how}${signInNote(wait.accountID)}${move}
  <footer class="decision-foot"><span class="spacer"></span>${button("stopTask", wait.delegationID, `Stop the task${k(3)}`, { look: "button bad", name: `Stop ${who}'s task` })}${moves}${check}${signIn}</footer></section>`;
}

/* ---------- The Room card ---------- */

function roomCard(wait, isKeyed) {
  const who = nameOf(wait.persona);
  const k = (n) => (isKeyed ? ` <kbd>⌘${n}</kbd>` : "");
  const id = `room-${escape(wait.delegationID)}`;
  const start = button("startWithoutRoom", wait.delegationID, `Start now${k(1)}`, {
    look: "button main",
    name: `Start ${who} now, without waiting for room`,
  });
  const stop = button("stopTask", wait.delegationID, `Stop the task${k(2)}`, { look: "button bad", name: `Stop ${who}'s task` });
  return `<section class="decision wait-card room" data-wait="room:${escape(wait.delegationID)}" aria-labelledby="${id}">
  <div class="decision-top"><span class="kind">Room</span> <span class="emblem warm">${emblem(wait.persona, 0.1)}</span><b>${escape(who)}</b> <span class="mute">waits to start</span><span class="spacer"></span> <span class="mono mute">${clock(toDate(wait.since))}</span></div>
  <h3 id="${id}">${escape(who)} waits for room on this Mac before it starts.</h3>
  <dl class="wait-facts"><dt>Why</dt><dd>${escape(wait.short)}</dd></dl>
  <p class="note">${escape(who)} runs commands such as builds, which slow everything on a busy Mac, so heavy tasks start one at a time. It starts by itself once there is room, or start it now.</p>
  <footer class="decision-foot"><span class="spacer"></span>${stop}${start}</footer></section>`;
}

/* ---------- The saved line ---------- */

/** What the King's newest words in a thread wait on and who reads them next, or null when nothing of the King's waits:
    words held for a task with no session, or the thread's newest order still in MANTRI's queue. */
function savedLine(record, task) {
  const records = [record, ...followUpsOf(record.order.id)];
  const tasks = task ? [task] : records.flatMap((r) => r.delegations);
  const held = court.heldWords.filter((w) => tasks.some((t) => t.id === w.delegationID));
  if (held.length) {
    const own = tasks.find((t) => t.id === held.at(-1).delegationID);
    const who = nameOf(own.persona);
    const wait = signInWaitOf(own.id);
    const stuck = stuckOf(own.id);
    const on = wait
      ? `a sign-in to ${toolName(wait.backend)}`
      : stuck
        ? `your word on ${who}'s held task`
        : roomWaitOf(own.id)
          ? `room on this Mac for ${who} to start`
          : court.retryingTaskIDs.includes(own.id)
            ? `${who}, starting again after an error`
            : `${who}'s next session`;
    return { on, next: `${who} reads ${held.length > 1 ? "them" : "it"} first when it carries on` };
  }
  if (task) return null;
  const latest = records.at(-1);
  if (latest.order.status !== "running" || !isWaiting(latest)) return null;
  const wait = orderWait(latest);
  if (wait?.kind === "allowance") return { on: `${toolName(toolIDOf("mantri"))} allowance, back at ${stuckTime(wait.until)}`, next: "then MANTRI reads it" };
  const place = court.waitingOrderIDs.indexOf(latest.order.id) + 1;
  return { on: "MANTRI, busy with another order", next: place <= 1 ? "MANTRI reads it next" : `${inLine(place).toLowerCase()} for MANTRI` };
}

/** The line between the proceedings and its reply box. It is always there, one line high, so nothing moves when it fills. */
function drawSavedLine(record, task) {
  const el = $("#thread-wait");
  const line = savedLine(record, task);
  const words = line ? `Saved. Waits on ${line.on}; ${line.next}.` : "";
  put(el, line ? `<span class="saved-mark">Saved</span> <span class="clip">waits on <b>${escape(line.on)}</b> · ${escape(line.next)}</span>` : "");
  el.classList.toggle("is-empty", !line);
  if (el.title !== words) el.title = words;
}

/** The King's words held for a task, as rows of a thread, marked as saved. */
function heldRows(task, isNamed) {
  return court.heldWords
    .filter((w) => w.delegationID === task.id)
    .map((w) => ({ id: `held:${w.id}`, kind: "you", who: "you", at: toDate(w.at), to: isNamed ? nameOf(task.persona) : null, text: w.text, tag: "saved" }));
}

/* ---------- When waits change ---------- */

/** A task began to wait for a sign-in: it is told, and its order's card comes to the front unless the King is busy. */
function signInWaitsChanged(before) {
  for (const wait of court.signInWaits) {
    if (before.some((w) => w.delegationID === wait.delegationID)) continue;
    fly(wait.delegationID, "mid");
    tell(`${nameOf(wait.persona)} needs a sign-in to ${toolName(wait.backend)}. Its task waits.`);
    const isBusy = ui.card || ui.draft || ui.page || ui.dialog || ui.member;
    if (!isBusy && recordOf(wait.orderID)) Object.assign(ui, { card: wait.orderID, cardOpener: null, cardTask: null, front: `signin:${wait.delegationID}` });
  }
}

/** A task was held: it is told, and its order's card comes to the front unless the King is busy. */
function stuckTasksChanged(before) {
  for (const stuck of court.stuckTasks) {
    if (before.some((s) => s.delegationID === stuck.delegationID)) continue;
    fly(stuck.delegationID, "mid");
    tell(heldHeading(stuck));
    const isBusy = ui.card || ui.draft || ui.page || ui.dialog || ui.member;
    if (!isBusy && recordOf(stuck.orderID)) Object.assign(ui, { card: stuck.orderID, cardOpener: null, cardTask: null, front: `held:${stuck.delegationID}` });
  }
}

/* ---------- Keys and buttons ---------- */

/** ⌘1 to ⌘4 on the first Sign-in or Stuck card of the open card. Returns whether the key was one of them. */
function waitKey(record, n) {
  const task = ui.cardTask && record.delegations.find((t) => t.id === ui.cardTask);
  const wait = signInWaitsInView(record, task)[0];
  if (wait) {
    const act = [() => ACTIONS.signIn(wait.accountID), wait.movableTo[0] && (() => ACTIONS.moveTask(`${wait.delegationID}|${wait.movableTo[0]}`)), () => ACTIONS.stopTask(wait.delegationID)][n - 1];
    if (!act) return false;
    act();
    return true;
  }
  const stuck = stuckInView(record, task)[0];
  if (stuck) {
    const act = [
      !stuck.triesAgainAt && (() => ACTIONS.waitOnStuckTask(stuck.delegationID)),
      stuck.movableTo[0] && (() => ACTIONS.moveTask(`${stuck.delegationID}|${stuck.movableTo[0]}`)),
      () => ACTIONS.stopTask(stuck.delegationID),
    ][n - 1];
    if (!act) return false;
    act();
    return true;
  }
  const room = roomWaitsInView(record, task)[0];
  if (room) {
    const act = [() => ACTIONS.startWithoutRoom(room.delegationID), () => ACTIONS.stopTask(room.delegationID)][n - 1];
    if (!act) return false;
    act();
    return true;
  }
  const stall = stallsInView(record, task)[0];
  if (!stall) return false;
  const acts = stall.delegationID
    ? [() => ACTIONS.promptTask(stall.delegationID), () => ACTIONS.keepWaiting(stallKey(stall)), () => ACTIONS.handBack(stall.delegationID), () => ACTIONS.discardTask(stall.delegationID)]
    : [() => ACTIONS.keepWaiting(stallKey(stall)), () => ACTIONS.stopOrder(stall.orderID)];
  if (!acts[n - 1]) return false;
  acts[n - 1]();
  return true;
}

Object.assign(ACTIONS, {
  promptTask(taskID) {
    const task = taskOf(taskID);
    if (!task) return;
    const key = `task:${taskID}`;
    const text = (ui.replies[key] || "").trim() || promptWords(stallOf(taskID));
    ui.replies[key] = "";
    if (ui.replyError?.key === key) ui.replyError = null;
    send({ tellTask: { delegationID: taskID, text } });
    echo(text, recordOf(task.orderID), { kind: "task", task });
    toast(`Prompted ${nameOf(task.persona)}`);
  },
  keepWaiting(key) {
    const stall = court.stalls.find((s) => stallKey(s) === key);
    if (!stall) return;
    send({ keepWaiting: { orderID: stall.orderID, ...(stall.delegationID ? { delegationID: stall.delegationID } : {}) } });
    toast(`Waiting on ${nameOf(stall.persona)}. SARATHI flags it again if it stays quiet.`);
  },
  handBack(taskID) {
    send({ stopTask: { delegationID: taskID, intent: "giveBack" } });
    toast("Handed back to MANTRI");
  },
  discardTask(taskID) {
    send({ stopTask: { delegationID: taskID, intent: "discard" } });
    toast("Discarded. Its work so far is kept aside.");
  },
  startWithoutRoom(taskID) {
    const task = taskOf(taskID);
    send({ startWithoutRoom: { delegationID: taskID } });
    toast(`Starting ${task ? nameOf(task.persona) : "the task"} now`);
  },
  waitOnStuckTask(taskID) {
    const stuck = stuckOf(taskID);
    if (!stuck || stuck.triesAgainAt) return;
    send({ waitOnStuckTask: { delegationID: taskID } });
    toast(`Waiting. ${nameOf(stuck.persona)} tries ${toolName(stuck.backend)} again in a few minutes.`);
  },
  moveTask(value) {
    const [delegationID, backend] = value.split("|");
    send({ moveTask: { delegationID, backend } });
    toast(`Moving the task to ${toolName(backend)}`);
  },
});
