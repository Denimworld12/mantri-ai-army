"use strict";
/* Draws what stands in front of the court: the settings pages, the setup
   screen shown until MANTRI's tool is ready, and the two dialogs that ask
   before something is deleted. */

const PAGES = {
  folder: { title: "Working folder", draw: folderPage },
  tools: { title: "Tools", draw: toolsPage },
  accounts: { title: "Accounts", draw: accountsPage },
  kept: { title: "Kept folders", draw: keptPage },
  orders: { title: "Orders", draw: ordersPage },
};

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
  const tabs = Object.entries(PAGES).map(([id, page]) => button("openPage", id, page.title, { look: "tab", more: `aria-current="${id === ui.page}"` }));
  put(
    el,
    `<header>${iconButton("closePage", "", "Back to the court (Esc)", "back")}<h1>Settings</h1></header><nav aria-label="Settings">${tabs.join("")}</nav><div class="scroll" data-scroll="page-${ui.page}"><div>${PAGES[ui.page].draw()}</div></div>`,
  );
  if (wasHidden) $("#page nav [aria-current=true]").focus();
}

const group = (title, beside, content) => `<section class="group"><header><h2>${title}</h2>${beside}</header>${content}</section>`;
const item = (content) => `<div class="item">${content}</div>`;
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
    )}${path ? mergingSetting() : ""}`,
  );
}

/** Whether the working folder asks before a task's finished work is merged into it. Each folder keeps its own choice. */
function mergingSetting() {
  const asks = court.asksBeforeMerging;
  const menu = `<select data-merging data-key="merging" aria-label="Ask before merging"><option value="on" ${asks ? "selected" : ""}>Ask me first</option><option value="off" ${asks ? "" : "selected"}>Merge by itself</option></select>`;
  const waiting = court.waitingMerges.length ? ` ${plural(court.waitingMerges.length, "piece of work is", "pieces of work are")} waiting now.` : "";
  return `${item(`<div class="item-row"><div class="words"><span>Ask before merging</span><span class="note">${asks ? "Finished work waits on its branch for you" : "Finished work is merged into this folder at once"}</span></div>${menu}</div>`)}
  <p class="note">When this folder asks, a task's finished work is committed on its own branch and shown on a Merge card: why, what changed, and what was checked and what was not. Merge the branch brings it in; Discard keeps it under Kept folders. Changing this leaves work already waiting as it is.${waiting}</p>`;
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
  const row = (persona, title, note, menu) => item(`<div class="item-row">${emblem(persona, 0.07)}<div class="words"><span class="caps">${title}</span><span class="note">${note}</span></div>${menu}</div>`);
  const tools = court.backends.map((b) => {
    const version = b.readiness.ready ? `<span class="mono mute">${escape(shortVersion(b.readiness.ready.version))}</span>` : "";
    return item(
      `<div class="item-row"><div class="words"><span>${escape(b.displayName)} ${version}</span><span class="note">${abilityWords(b.abilities)}</span></div><span class="chip ${b.readiness.ready ? "cyan" : "warm"}">${readinessWords(b.readiness)}</span></div>` +
        (b.defaultModel
          ? `<div class="item-row"><div class="words"><span>Model</span><span class="note">Every member on ${escape(b.displayName)} runs on it</span></div>${modelMenu(b)}</div>`
          : ""),
    );
  });
  return (
    group(
      "Who runs on which tool",
      `<span class="spacer"></span>${checkButton()}`,
      `<p>Every member runs on the court's default tool unless you choose another here.</p>
      ${row("mantri", "Court default", "Used by everyone without a tool of their own", toolMenu("", courtDefault, "Court default tool"))}
      ${members.map((m) => row(m.id, escape(m.name), escape(m.title), toolMenu(m.id, overrides[m.id], `${m.name}'s tool`))).join("")}
      ${item(`<div class="item-row"><div class="words"><span>When a tool runs out</span><span class="note">Every account at its limit, or none signed in</span></div>${switchingMenu()}</div>`)}
      <p class="note">When switching is on, a member whose tool runs out goes on on another tool that is signed in and has room, once for each task, and the order's report says so. This spends that tool's allowance.</p>
      <p class="note">When a member moves to another tool or account, its next session starts afresh there and is given a summary of the work so far from the court's records: the goal, what was decided, where things stand and what is left. Reasoning that was never written down as a decision or a result does not carry over.</p>`,
    ) + group("Tools", "", tools.join(""))
  );
}

function accountRow(account) {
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
  return `<div class="account"><div class="item-row"><span class="account-name"><b>${escape(account.label)}</b>${remove}</span><span class="spacer"></span><span class="note">${state}</span></div>${gauge}<p class="path">${escape(account.configPath || "The tool's own sign-in")}</p></div>`;
}

function accountsPage() {
  const tools = court.backends.map((b) => {
    const id = escape(b.id);
    const name = escape(b.displayName);
    const command = b.signInHint.replace("In the Terminal, run: ", "");
    const hint = command ? `<p class="note">Sign in to it once from the Terminal. For example: <code>${escapeCommand(command)}</code></p>` : "";
    return item(
      `<div class="item-row"><span class="caps cyan">${name}</span><span class="note">${plural(b.accounts.length, "account")}</span></div>${b.accounts.map(accountRow).join("")}
      <details data-opens="add-${id}" ${ui.opened[`add-${b.id}`] ? "open" : ""}><summary data-key="add-${id}">Add another ${name} account</summary><form class="add" data-backend="${id}">
      <label class="field">Name<input name="label" data-key="label-${id}" placeholder="Such as Work"></label>
      <label class="field">Its own configuration folder<input name="folder" data-key="folder-${id}" required placeholder="Such as ~/.${id}-work"></label>${hint}<div><button class="button small">Add account</button></div></form></details>`,
    );
  });
  return group(
    "Accounts",
    `<span class="spacer"></span>${checkButton()}`,
    `<p>The court uses your own sign-ins. When one account reaches its limit, work goes on with the next.</p>${tools.join("")}`,
  );
}

function keptPage() {
  const rows = [...court.keptWorktrees].reverse().map((kept) => {
    const state = TASK_STATES[kept.status];
    return item(
      `<div class="item-row">${emblem(kept.persona, 0.08)}<div class="words"><span>${escape(kept.summary)}</span><span class="note">${escape(nameOf(kept.persona))}</span></div><span class="chip ${state.colour}">${state.word}</span></div><p class="path">${escape(kept.path)}<br>Branch ${escape(kept.branch)}</p>
      <div class="actions">${button("reveal", kept.path, "Show in Finder", { look: "button small", name: `Show in Finder: ${kept.summary}` })}${button("askToRemove", kept.delegationID, "Remove…", { look: "button small bad", name: `Remove… the kept folder of: ${kept.summary}` })}</div>`,
    );
  });
  return group(
    "Kept folders",
    `<span class="mono">${rows.length}</span>`,
    `<p>The work of a task that was stopped, failed, could not be merged into your folder, was not merged at your word, or wrote inside another repository is kept in its own folder and on its own branch. Removing one deletes both.</p>${rows.join("") || '<p class="note">No task folders are kept.</p>'}`,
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
    rows.join("") || '<p class="note">No orders yet.</p>',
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
  if (!ui.dialog) {
    put(el, "");
    if (!wasHidden) focusAfterDialog();
    return;
  }
  const { title, text, yes } = dialogWords(ui.dialog);
  put(
    el,
    `<div class="dialog" role="alertdialog" aria-modal="true" aria-labelledby="dialog-title" aria-describedby="dialog-text"><h2 id="dialog-title">${title}</h2><p class="note" id="dialog-text">${escape(text)}</p><footer>${button("cancel", "", "Cancel")}${button("confirm", "", yes, { look: "button bad" })}</footer></div>`,
  );
  if (wasHidden) el.querySelector("button").focus();
}
