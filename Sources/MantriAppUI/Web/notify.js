"use strict";
/* What is new, and what the Mac is short of.

   - What waits on the King is new until a card has shown it (cards.js keeps
     what was seen). A card that comes to the front with something new on it
     says "New" in its head for as long as it stays in front, so each new card
     is marked once and only once.
   - While the King is away (the app is in the background, or its window is in
     the Dock: WebCourt.swift says which) nothing is counted as seen, even on
     the card in front. Coming back, the King is told how many came meanwhile.
   - When a disk the court writes to runs short of room, or macOS says memory
     is pressed, the window says so above everything, with what to do about it
     (MachineWatch.swift measures). Put away, a warning comes back only if it
     grows worse.

   This file comes before window.js, so that the app can tell the page of
   both as soon as the page says it is ready. */

/* ---------- Away, and back ---------- */

/** What was new when the King went away, by key and stamp: what is new on coming back and is not among them came meanwhile. */
let newWhenLeft = null;

/** The app says the King has gone away from the window, or come back to it. */
function setAway(isAway) {
  const was = !!ui.isAway;
  ui.isAway = !!isAway;
  if (!was && ui.isAway) newWhenLeft = new Set(newItems().map(itemStamp));
  if (was && !ui.isAway) cameBack();
  if (court.isLoaded) draw();
}

const itemStamp = (item) => `${item.key}|${item.stamp}`;
/** Everything waiting on the King that no card has shown yet. */
const newItems = () => (court.isLoaded ? stack().filter((i) => !isSeen(i)) : []);

/** Tells the King what came while the window was left. The card in front is seen once it is drawn again. */
function cameBack() {
  const left = newWhenLeft || new Set();
  newWhenLeft = null;
  const came = newItems().filter((i) => !left.has(itemStamp(i))).length;
  if (came) toast(`${came} new while you were away`);
}

/* ---------- New on a card ---------- */

/** The open card's order, and those of what waits on it: whatever its card shows. */
const isOnCard = (item, orderID) => item.orderID === orderID || isInThreadOf(orderID, item.orderID);

/** Whether the card of `record` came to the front with something new on it, or has something new on it now. */
function isNewOnCard(record) {
  const id = record.order.id;
  return ui.freshCard === id || waitingItems().some((i) => isOnCard(i, id) && !isSeen(i));
}

/** Whether what the card of `record` shows came back from sleep (sleep.js). */
const isBackOnCard = (record) => waitingItems().some((i) => isOnCard(i, record.order.id) && ui.back[i.key] === i.stamp);

/** The "New" mark in a card's head: "Back" for a card that came back from sleep. */
const newTag = (record) => (isNewOnCard(record) ? `<span class="new-tag" role="note">${isBackOnCard(record) ? "Back" : "New"}</span> ` : "");

/* ---------- What the Mac is short of ---------- */

/** The app's last word on the Mac: {disks: [{name, free, total, isNearlyFull, holds}], memory: null, "warning" or "critical"}. */
let machine = { disks: [], memory: null };
/** Warnings the King put away, by what they are about: the level each had then. */
const putAway = {};

/** The app says what the Mac is short of: see MachineStrain in MachineWatch.swift. */
function machineChanged(json) {
  const before = machineWarnings().map((w) => w.text);
  machine = JSON.parse(json);
  // One that went away and comes back is new again.
  for (const key of Object.keys(putAway)) if (!allWarnings().some((w) => w.key === key)) delete putAway[key];
  for (const w of machineWarnings()) if (!before.includes(w.text)) tell(`${w.title}. ${w.text}`);
  if (court.isLoaded) draw();
  else drawWindowState();
}

const GB = 1e9;
const room = (bytes) => (bytes >= 10 * GB ? `${Math.round(bytes / GB)} GB` : `${(bytes / GB).toFixed(1)} GB`);
/** How bad each warning is, so one put away comes back only when it grows worse. */
const LEVELS = { low: 1, nearlyFull: 2, warning: 1, critical: 2 };

/** Each warning to show: {key, level, title, text, isRed}. */
const machineWarnings = () => allWarnings().filter((w) => !(putAway[w.key] >= LEVELS[w.level]));

/** Each warning, shown or put away. */
function allWarnings() {
  const warnings = machine.disks.map((disk) => {
    const level = disk.isNearlyFull ? "nearlyFull" : "low";
    const what = disk.holds.includes("tasks")
      ? "Each task works in its own copy of your folder, and copies need room."
      : "Merged work and new files go into your working folder.";
    const help = court.keptWorktrees.length
      ? " Kept folders you no longer need can be removed in Settings."
      : " Free some room before giving work that writes much.";
    return {
      key: `disk:${disk.name}`,
      level,
      isRed: disk.isNearlyFull,
      title: disk.isNearlyFull ? `${disk.name} is nearly full` : `${disk.name} is running low on room`,
      text: `${room(disk.free)} free of ${room(disk.total)}. ${disk.isNearlyFull ? "A new task may fail for want of room. " : ""}${what}${help}`,
    };
  });
  if (machine.memory) {
    const isCritical = machine.memory === "critical";
    warnings.push({
      key: "memory",
      level: machine.memory,
      isRed: isCritical,
      title: isCritical ? "This Mac is out of memory" : "This Mac is short of memory",
      text: `Tasks run slower, and ${isCritical ? "may stop" : "may slow further"}. Quitting apps you do not need gives the court room to work.`,
    });
  }
  return warnings;
}

/** The warnings, for the window's own states (states.js). */
function machineNotices() {
  return machineWarnings().map((w) => {
    const kept = court.isLoaded && w.key.startsWith("disk:") && court.keptWorktrees.length
      ? stateButton("openKeptFolders", "", "Kept folders", { look: "button small", name: "Open Kept folders in Settings" })
      : "";
    return (
      `<div class="state-notice machine${w.isRed ? " red" : " warm"}" role="alert" data-machine="${escape(w.key)}">${ICONS.warning}<div><h2>${escape(w.title)}</h2>` +
      `<p>${escape(w.text)}</p></div>${kept}` +
      `${stateButton("putMachineAway", w.key, ICONS.remove, { look: "icon-button", name: `Dismiss: ${w.title}` })}</div>`
    );
  });
}

Object.assign(STATE_ACTIONS, {
  putMachineAway(key) {
    const w = machineWarnings().find((x) => x.key === key);
    if (w) putAway[key] = LEVELS[w.level];
  },
  openKeptFolders() {
    ACTIONS.openPage("kept");
    draw();
  },
});
