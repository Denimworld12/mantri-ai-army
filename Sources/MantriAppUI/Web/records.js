"use strict";
/* The Records page of the settings: how long ended orders are kept, clearing
   the records or the whole court, and, in plain words, what goes out from this
   Mac, to whom and when. Also the menus on the Accounts page that choose the
   account MANTRI, and the members' work, go to first on each tool. */

/** How long the King can keep ended orders, in days; `null` keeps them until the King deletes them. */
const KEEP_FOR = [
  [30, "30 days"],
  [90, "90 days"],
  [365, "A year"],
  [null, "Until I delete them"],
];

/**
 * Everything that goes out from this Mac: what, to whom, and when. The README's
 * table under "What goes out from this Mac" says the same, row for row, and a
 * test holds the two together.
 */
const GOES_OUT = [
  {
    what: "Your orders, the files sent with them, and what the members read in the working folder",
    to: "The service of the tool each one runs on: Anthropic for Claude Code, OpenAI for Codex, GitHub for GitHub Copilot",
    when: "While MANTRI or a member works on an order, through your own install of that tool and its sign-in",
  },
  {
    what: "Web searches, and the web pages a member reads",
    to: "The search service of the member's tool, and each site it opens",
    when: "When a member that may read the web, such as ACHARYA, looks something up for an order",
  },
  {
    what: "Checks of each account: whether it is signed in, how much of its allowance is left, and the models it offers",
    to: "The same tool's service",
    when: "As MANTRI opens, when you add an account or finish signing in, and when you choose Check again",
  },
  {
    what: "A GitHub step a member asked for: listing, showing, copying or making a repository",
    to: "GitHub, through your own gh and its sign-in",
    when: "Only when you choose to run it on its card, or when the folder runs safe steps by itself",
  },
  {
    what: "Who is signed in to gh",
    to: "GitHub",
    when: "As MANTRI opens, and when you check GitHub again",
  },
  {
    what: "A sign-in",
    to: "The tool's own sign-in page, in your browser or the Terminal",
    when: "Only when you choose Sign in",
  },
  {
    what: "A link in a report",
    to: "Its address, in your browser",
    when: "Only when you open it",
  },
];

function recordsPage() {
  const days = court.keepForDays;
  const options = KEEP_FOR.map(
    ([value, label]) => `<option value="${value ?? ""}" ${value === days ? "selected" : ""}>${label}</option>`,
  );
  // A span set elsewhere (by an older or newer app) is shown as it is.
  if (days != null && !KEEP_FOR.some(([value]) => value === days)) options.unshift(`<option value="${days}" selected>${plural(days, "day")}</option>`);
  const menu = `<select data-keep-for data-key="keepFor" aria-label="Keep ended orders">${options.join("")}</select>`;
  const summary = days == null ? "Every ended order stays until you delete it" : `Ended orders older than ${plural(days, "day")} are removed each time MANTRI opens`;
  const keeping = group(
    "How long orders are kept",
    "",
    `${item(`<div class="item-row"><div class="words"><span>Keep ended orders</span><span class="note">${escape(summary)}</span></div>${menu}</div>${refusalOf("keepFor")}`, "keepFor")}
    <p class="note">An order goes with its report, its tasks, its activity and the files sent with it. An order whose work still waits for your seal, or is kept in a task folder, stays until you deal with that work. Running and set-aside orders have not ended, so they stay too.</p>`,
  );
  const clearing = group(
    "Clear the records",
    "",
    `${item(`<div class="item-row"><div class="words"><span>Delete every order</span><span class="note">Settings, accounts, directions and saved orders stay</span></div>${button("askToClear", "deleteAllContent", "Delete all\u2026", { look: "button small bad" })}</div>`, "deleteAll")}
    ${item(`<div class="item-row"><div class="words"><span>Reset MANTRI</span><span class="note">Back to how it was when first opened</span></div>${button("askToClear", "resetEverything", "Reset\u2026", { look: "button small bad" })}</div>`, "resetAll")}
    <p class="note">Each asks you first. Neither works while an order is running or set aside, or while work waits for your seal. Your sign-ins stay where each tool keeps them, and so do the conversations Claude Code keeps in its own folder.</p>`,
  );
  const rows = GOES_OUT.map(
    (row) => `<li><b>${escape(row.what)}</b><span><span class="label">To</span> ${escape(row.to)}</span><span><span class="label">When</span> ${escape(row.when)}</span></li>`,
  ).join("");
  const goesOut = group(
    "What goes out from this Mac",
    "",
    `<p>MANTRI works on this Mac. These are the only things that leave it, and only at these times:</p><ul class="goes-out">${rows}</ul>
    <p class="note">MANTRI itself sends no usage figures, crash reports or other diagnostics, opens no port and runs no server. The commands a member runs have no network: a member reaches the web only through its tool's own search and page reading, as above. Each tool may still reach its own service for its own reasons, such as updating itself.</p>`,
    "goesOut",
  );
  return keeping + clearing + goesOut;
}

/** What the dialog says before every order, or the whole court, is cleared. */
function clearingWords(kind) {
  if (kind === "deleteAllContent") {
    return {
      title: "Delete every order?",
      text: "Every order is removed from the records, with its report, tasks, activity and the files sent with it, and so are the task folders kept aside, with their branches. Work there that was never brought in is lost. MANTRI's conversation goes too, so its next order starts afresh, and so do the conversations Codex and GitHub Copilot keep in MANTRI's own folders. Settings, accounts, directions and saved orders stay.",
      yes: "Delete all",
    };
  }
  return {
    title: "Reset MANTRI?",
    text: "Every order goes, as with Delete all, and so do every setting, the accounts you added, the directions, the saved orders, the working folder you chose, and the window's keys, page size and unsent words. Your sign-ins stay with each tool. MANTRI is then as it was when first opened.",
    yes: "Reset",
  };
}

/** For a tool with more than one account: which one MANTRI, and the members' work, go to first. */
function accountChoiceMenus(backend) {
  if (backend.accounts.length < 2) return "";
  const tool = escape(backend.displayName);
  const menu = (use, chosen, name) => {
    const options = backend.accounts.map((a) => `<option value="${escape(a.id)}" ${a.id === chosen ? "selected" : ""}>${escape(a.label)}</option>`);
    options.unshift(`<option value="" ${chosen ? "" : "selected"}>The one with most room</option>`);
    return `<select data-account-for="${use}" data-tool="${escape(backend.id)}" data-key="account:${use}:${escape(backend.id)}" aria-label="${escape(name)}">${options.join("")}</select>`;
  };
  const mantri = escape(nameOf("mantri"));
  const row = (use, chosen, title, note) =>
    item(`<div class="item-row"><div class="words"><span>${title}</span><span class="note">${note}</span></div>${menu(use, chosen, `${title} on ${backend.displayName}`)}</div>${refusalOf(`account:${use}:${backend.id}`)}`, use === "mantri" ? "accountChoice" : "");
  return (
    row("mantri", backend.accountForMantri, `${mantri}'s own account`, `${mantri}'s sessions on ${tool} go here first`) +
    row("members", backend.accountForMembers, "The members' account", `Work given to the members on ${tool} goes here first`) +
    `<p class="note">The chosen account is used while it is signed in and has room; otherwise the one with most room is, as before. A task already at work stays on its account.</p>`
  );
}
