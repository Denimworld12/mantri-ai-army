"use strict";
/* What goes with an order: pictures, text files and other files, added with the
   clip in the order box, by dropping them on the window, or by pasting. Each
   waits in the box as a chip until the order is given. A picture or a text can
   be opened to look at before it goes. What may go is held to the same limits
   as the court's (AttachmentLimits in Attachments.swift), and the box says at
   once when something was not added, and why.

   Given with the order, the files go to the court whole. If the court refuses
   the order, they come back into the box with its words. */

const MB = 1024 * 1024;
const ATTACH = {
  PICTURE: 5 * MB,
  PICTURES: 25 * MB,
  PICTURE_COUNT: 20,
  TEXT_FILE: 5 * MB,
  TEXT_FILES: 4,
  FILES: 25 * MB,
  /** A paste longer than this waits as a chip, not in the words of the order. */
  LONG_PASTE: 2000,
  PICTURE_TYPES: ["image/png", "image/jpeg", "image/gif", "image/webp"],
  TEXT_NAMES:
    /\.(txt|text|md|markdown|csv|tsv|json|jsonl|ya?ml|toml|ini|cfg|conf|xml|html?|css|scss|js|mjs|cjs|jsx|ts|tsx|py|rb|go|rs|swift|java|kt|kts|c|h|cc|cpp|hpp|m|mm|cs|php|pl|lua|r|sql|sh|bash|zsh|fish|ps1|bat|diff|patch|log|tex|rst|org|adoc|svg|gradle|properties|lock|plist|dockerfile|makefile|gitignore)$/i,
};

Object.assign(ICONS, {
  clip: icon('<path d="M14.5 8.5l-5.2 5.2a2 2 0 0 1-2.8-2.8l5.8-5.8a3.3 3.3 0 0 1 4.7 4.7l-6.3 6.3a4.6 4.6 0 0 1-6.5-6.5l5.3-5.3"/>'),
  lines: icon('<path d="M5.5 2.5h6l3.5 3.5v11.5h-9.5zM11.5 2.5V6H15M8 10h4.5M8 13h4.5"/>'),
  page: icon('<path d="M5.5 2.5h6l3.5 3.5v11.5h-9.5zM11.5 2.5V6H15"/>'),
});

const attached = {
  /** Waiting in the box, in the order added: {id, name, kind, mimeType, size, data, url?, text?}. */
  items: [],
  /** Why the last thing was not added, until the box changes again. */
  note: "",
  /** The one open to look at, by id. */
  viewing: null,
  /** Given with an order and not yet on record: [{text, items}], oldest first. */
  sent: [],
  made: 0,
};

/* ---------- Telling the kinds apart ---------- */

/** "picture", "text" or "file", from the type the Mac gave, the name, and for an unknown type the bytes. */
function kindOf(name, type, size, bytes) {
  if (ATTACH.PICTURE_TYPES.includes(type)) return "picture";
  if (size > ATTACH.TEXT_FILE) return "file";
  const named = type.startsWith("text/") || /^application\/(json|xml|x-yaml|yaml|javascript|x-sh|toml)/.test(type) || ATTACH.TEXT_NAMES.test(name);
  if ((named || !type) && bytes && isText(bytes)) return "text";
  return "file";
}

/** Whether bytes read as UTF-8 words: no nulls, nothing that is not UTF-8. */
function isText(bytes) {
  if (bytes.includes(0)) return false;
  try {
    new TextDecoder("utf-8", { fatal: true }).decode(bytes);
    return true;
  } catch {
    return false;
  }
}

function base64Of(bytes) {
  let binary = "";
  for (let i = 0; i < bytes.length; i += 0x8000) binary += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
  return btoa(binary);
}

/** A size as the King reads it, as the court writes it (readableSize). */
function sizeWords(bytes) {
  if (bytes < 1024) return bytes === 1 ? "1 byte" : `${bytes} bytes`;
  const units = ["KB", "MB", "GB"];
  let value = bytes / 1024;
  let unit = 0;
  // Rounded first, then the unit picked, so 1,048,575 bytes reads "1.0 MB", not "1024 KB".
  while (unit < units.length - 1 && Math.round(value) >= 1024) {
    value /= 1024;
    unit += 1;
  }
  return value < 9.95 ? `${value.toFixed(1)} ${units[unit]}` : `${Math.round(value)} ${units[unit]}`;
}

/** Why `item` cannot join what is waiting, or null when it can. */
function attachRefusal(item, waiting = attached.items) {
  const name = `“${item.name}”`;
  const sum = (kinds) => waiting.filter((i) => kinds.includes(i.kind)).reduce((total, i) => total + i.size, 0);
  if (item.kind === "picture") {
    if (item.size > ATTACH.PICTURE) return `${name} was not added: a picture may be up to 5 MB.`;
    if (sum(["picture"]) + item.size > ATTACH.PICTURES) return `${name} was not added: pictures may be up to 25 MB together.`;
    if (waiting.filter((i) => i.kind === "picture").length >= ATTACH.PICTURE_COUNT)
      return `${name} was not added: up to 20 pictures go with one order.`;
    return null;
  }
  if (item.kind === "text" && waiting.filter((i) => i.kind === "text").length >= ATTACH.TEXT_FILES)
    return `${name} was not added: up to 4 text files go with one order.`;
  if (sum(["text", "file"]) + item.size > ATTACH.FILES) return `${name} was not added: files other than pictures may be up to 25 MB together.`;
  return null;
}

/* ---------- Adding and taking away ---------- */

function readAs(file, how) {
  return new Promise((resolve, reject) => {
    const reader = new FileReader();
    reader.onload = () => resolve(reader.result);
    reader.onerror = () => reject(reader.error);
    reader[how](file);
  });
}

/** Reads one file into what waits in the box, or says why it cannot go. */
async function itemFrom(file) {
  const name = file.name || "Pasted picture.png";
  const type = file.type || "";
  // Text is looked into; anything that may be text is small enough to read twice.
  const mayBeText = !ATTACH.PICTURE_TYPES.includes(type) && file.size <= ATTACH.TEXT_FILE;
  const bytes = mayBeText ? new Uint8Array(await file.arrayBuffer()) : null;
  const kind = kindOf(name, type, file.size, bytes);
  const item = { id: `a${++attached.made}`, name, kind, mimeType: type, size: file.size };
  if (attachRefusal(item)) return item;
  if (kind === "text") {
    item.text = new TextDecoder().decode(bytes);
    item.data = base64Of(bytes);
    item.mimeType = type || "text/plain";
  } else {
    const url = await readAs(file, "readAsDataURL");
    item.data = url.slice(url.indexOf(",") + 1);
    if (kind === "picture") item.url = url;
  }
  return item;
}

/** Adds files, one at a time, in the order given. Each that cannot go is said, and the rest still go. */
async function addFiles(files) {
  const notes = [];
  for (const file of [...files]) {
    let item;
    try {
      item = await itemFrom(file);
    } catch {
      notes.push(`“${file.name}” could not be read.`);
      continue;
    }
    const refusal = attachRefusal(item);
    if (refusal) notes.push(refusal);
    else attached.items.push(item);
  }
  attachmentsChanged(notes.join(" "));
}

/** A long paste waits as a chip of its own and is sent whole. */
function addPastedText(text) {
  const bytes = new TextEncoder().encode(text);
  const pastes = attached.items.filter((i) => i.name.startsWith("Pasted text")).length;
  const item = { id: `a${++attached.made}`, name: pastes ? `Pasted text ${pastes + 1}` : "Pasted text", kind: "text", mimeType: "text/plain", size: bytes.length, text };
  if (item.size > ATTACH.TEXT_FILE) return attachmentsChanged("The pasted text was not added: a text may be up to 5 MB.");
  const refusal = attachRefusal(item);
  if (refusal) return attachmentsChanged(refusal);
  item.data = base64Of(bytes);
  attached.items.push(item);
  attachmentsChanged();
}

function removeAttachment(id) {
  const i = attached.items.findIndex((item) => item.id === id);
  if (i < 0) return;
  attached.items.splice(i, 1);
  attachmentsChanged();
  // The focus goes to the chip that took its place, or back to the words.
  const next = attached.items[Math.min(i, attached.items.length - 1)];
  (next ? $(`#attached [data-open="${next.id}"], #attached [data-remove="${next.id}"]`) : $("#order-text"))?.focus();
}

/** What goes with the order being given, as the court takes it, or undefined for nothing.
    The box is emptied; the files are held until the order is on record or refused. */
function takeAttachments(text) {
  if (!attached.items.length) return undefined;
  const items = attached.items;
  attached.items = [];
  attached.sent.push({ text, items });
  // An order the court let go of without a word is not held for ever.
  if (attached.sent.length > 5) attached.sent.shift();
  attachmentsChanged();
  return items.map(({ name, kind, mimeType, data }) => ({ name, kind, mimeType, data }));
}

/** An order is on record: what went with it is the court's now. Returns it, for the viewer to hold (viewer.js). */
function attachmentsGiven(text) {
  const i = attached.sent.findIndex((s) => s.text === text);
  return i >= 0 ? attached.sent.splice(i, 1)[0].items : [];
}

/** What went with each of the last orders given, by order id, while it may still be taken back to change (exchange.js). */
const givenFiles = new Map();
function keepGivenFiles(orderID, items) {
  if (!items.length) return;
  givenFiles.set(orderID, items);
  if (givenFiles.size > 5) givenFiles.delete(givenFiles.keys().next().value);
}
function takeGivenFiles(orderID) {
  const items = givenFiles.get(orderID) || [];
  givenFiles.delete(orderID);
  return items;
}
/** Files back into the box, before anything added since. */
function filesBack(items) {
  if (!items.length) return;
  attached.items = [...items, ...attached.items];
  attachmentsChanged();
}

/** An order was refused: what went with it comes back into the box, before anything added since. */
function attachmentsBack(text) {
  const i = attached.sent.findIndex((s) => s.text === text);
  if (i < 0) return;
  const [{ items }] = attached.sent.splice(i, 1);
  filesBack(items);
}

function attachmentsChanged(note = "") {
  attached.note = note;
  if (note) tell(note);
  drawAttached();
  drawOrderBox();
}

/* ---------- Drawing ---------- */

function chip(item) {
  const label = `${item.name}, ${item.kind === "file" ? "file" : item.kind}, ${sizeWords(item.size)}`;
  const face =
    item.kind === "picture"
      ? `<img class="thumb" data-picture="${item.id}" alt=""><img class="peek" data-picture="${item.id}" alt="">`
      : `<span class="thumb">${ICONS[item.kind === "text" ? "lines" : "page"]}</span>`;
  const words = `${face}<span class="chip-words"><span class="clip">${escape(item.name)}</span><span class="mono mute">${sizeWords(item.size)}</span></span>`;
  // A picture or a text opens to be looked at; other files do not open from the box.
  const body =
    item.kind === "file"
      ? `<span class="chip-face" tabindex="0" role="note" aria-label="${escape(label)}" data-tip="${escape(item.name)}">${words}</span>`
      : `<button class="chip-face" data-open="${item.id}" data-key="open:${item.id}" aria-label="Look at ${escape(label)}" data-tip="${escape(item.name)}">${words}</button>`;
  return `<li class="attachment is-${item.kind}">${body}<button class="chip-remove" data-remove="${item.id}" data-key="remove:${item.id}" aria-label="Remove ${escape(item.name)} from the order" data-tip="Remove ${escape(item.name)} from the order">${ICONS.remove}</button></li>`;
}

function drawAttached() {
  const el = $("#attached");
  const { items, note } = attached;
  const list = items.length ? `<ul aria-label="Going with the order">${items.map(chip).join("")}</ul>` : "";
  put(el, list + (note ? `<p class="attach-note">${ICONS.warning}<span>${escape(note)}</span></p>` : ""));
  el.hidden = !items.length && !note;
  $("#order-box").classList.toggle("has-files", !el.hidden);
  showPictures(el);
  drawAttachmentView();
}

/** Pictures are put in after the HTML, so that a big one is not copied into it. */
function showPictures(within) {
  for (const img of within.querySelectorAll("img[data-picture]:not([src])")) {
    const item = attached.items.find((i) => i.id === img.dataset.picture);
    if (item) img.src = item.url;
  }
}

/** The picture or text open to look at, over the window. */
function drawAttachmentView() {
  const el = $("#attach-view");
  const item = attached.items.find((i) => i.id === attached.viewing);
  if (!item) attached.viewing = null;
  el.hidden = !item;
  if (!item) return put(el, "");
  const pictures = attached.items.filter((i) => i.kind === "picture");
  const place = item.kind === "picture" && pictures.length > 1 ? ` · ${pictures.indexOf(item) + 1} of ${pictures.length}` : "";
  const lines = item.kind === "text" ? `${item.text.split("\n").length.toLocaleString()} lines · ` : "";
  const body = item.kind === "picture" ? `<img data-picture="${item.id}" alt="${escape(item.name)}">` : `<pre tabindex="0">${escape(item.text)}</pre>`;
  put(
    el,
    `<div class="sheet" role="dialog" aria-modal="true" aria-labelledby="attach-view-name"><header><div><h2 id="attach-view-name" class="clip">${escape(item.name)}</h2><p class="mono mute">${lines}${sizeWords(item.size)}${place}</p></div><button class="button" data-remove="${item.id}" data-key="viewRemove">Remove from the order</button><button class="button main" data-close-view data-key="viewClose">Close <kbd>esc</kbd></button></header><div class="view-body">${body}</div></div>`,
  );
  showPictures(el);
}

function openAttachment(id) {
  attached.viewing = id;
  drawAttachmentView();
  $("#attach-view [data-close-view]")?.focus();
}

function closeAttachment() {
  const id = attached.viewing;
  attached.viewing = null;
  drawAttachmentView();
  ($(`#attached [data-open="${id}"]`) || $("#order-text"))?.focus();
}

/** Steps to the next or the last picture waiting. */
function stepPicture(by) {
  const pictures = attached.items.filter((i) => i.kind === "picture");
  const i = pictures.findIndex((p) => p.id === attached.viewing);
  if (i < 0 || pictures.length < 2) return;
  attached.viewing = pictures[(i + by + pictures.length) % pictures.length].id;
  drawAttachmentView();
}

/* ---------- A folder dropped on the window ---------- */

/** A folder the King dropped, offered as the working folder until taken or let go: {path, files}.
    The page is never told where a dropped folder is, so the app tells it (`folderDropped` in WebCourt+Files.swift). */
let droppedFolder = null;

/** The app says a folder was dropped, with how many files came with it. */
function folderDropped(path, files) {
  endDropLook();
  if (!takesDrops()) return;
  if (path === court.workspacePath) {
    droppedFolder = null;
    toast("That is the working folder already");
    tell(`${folderName(path)} is the working folder already.`);
    return draw();
  }
  droppedFolder = { path, files };
  draw();
  $("[data-key^='useDroppedFolder:']")?.focus();
  tell(`Make ${folderName(path)} the working folder?`);
}

const folderName = (path) => path.split("/").filter(Boolean).at(-1) || path;

/** The offer, above the order box. While an order is at work the folder cannot change, and it says so. */
function folderOfferRows() {
  if (!droppedFolder) return [];
  const { path, files } = droppedFolder;
  const name = escape(folderName(path));
  const left = files ? ` The ${files === 1 ? "file" : `${files} files`} dropped with it ${files === 1 ? "was" : "were"} not added: drop files on their own to send them.` : "";
  const isBusy = runningRecords().length > 0;
  const asks = isBusy
    ? `<b>${name}</b> can be the working folder once the orders at work have ended.`
    : `Make <b>${name}</b> the working folder?`;
  const use = isBusy ? "" : button("useDroppedFolder", "", "Use this folder", { look: "button small main", name: `Make ${folderName(path)} the working folder` });
  const no = button("dropFolderOffer", "", isBusy ? "Dismiss" : "Leave it", { look: "button small" });
  return [
    `<div class="says wraps folder-offer">${ICONS.folder}<p>${asks} <span class="mono mute">${escape(path)}</span>${escape(left)}</p><span class="spacer"></span>${use}${no}</div>`,
  ];
}

const FOLDER_ACTIONS = {
  useDroppedFolder() {
    if (!droppedFolder) return;
    send({ chooseWorkspace: { path: droppedFolder.path } });
    droppedFolder = null;
    $("#order-text").focus();
  },
  dropFolderOffer() {
    droppedFolder = null;
    $("#order-text").focus();
  },
};

/* ---------- The King's hands ---------- */

/** Files may be dropped while the order box is on show: nothing covers the court. */
const takesDrops = () => showsCourt() && !$("#court").classList.contains("covered") && !ui.dialog;
const carriesFiles = (event) => [...(event.dataTransfer?.types || [])].includes("Files");
/** How deep a drag is over the window, and the box's look while it is. A dropped folder never reaches the page as a drop. */
let dragsOver = 0;
const showDrop = (isOn) => $("#order-box").classList.toggle("dropping", isOn && takesDrops());
function endDropLook() {
  dragsOver = 0;
  showDrop(false);
}

function startAttaching() {
  $("#clip").innerHTML = ICONS.clip;
  $("#clip").addEventListener("click", () => $("#files").click());
  $("#files").addEventListener("change", (event) => {
    const { files } = event.target;
    if (files.length) addFiles(files).then(() => $("#order-text").focus());
    event.target.value = "";
  });

  $("#attached").addEventListener("click", (event) => {
    const open = event.target.closest("[data-open]");
    const remove = event.target.closest("[data-remove]");
    if (remove) removeAttachment(remove.dataset.remove);
    else if (open) openAttachment(open.dataset.open);
  });
  $("#attach-view").addEventListener("click", (event) => {
    const remove = event.target.closest("[data-remove]");
    if (remove) {
      attached.viewing = null;
      removeAttachment(remove.dataset.remove);
    } else if (event.target.closest("[data-close-view]") || event.target === event.currentTarget) closeAttachment();
  });

  // Ahead of the window's own keys: while a file is open, its keys are the viewer's.
  document.addEventListener(
    "keydown",
    (event) => {
      if (!attached.viewing) return;
      const { key, shiftKey } = event;
      if (key === "Escape") closeAttachment();
      else if (key === "ArrowRight" && !event.target.matches("pre")) stepPicture(1);
      else if (key === "ArrowLeft" && !event.target.matches("pre")) stepPicture(-1);
      else if (key === "Tab") {
        const stops = [...$("#attach-view").querySelectorAll("button, pre")];
        const next = stops.indexOf(document.activeElement) + (shiftKey ? -1 : 1);
        stops.at(next % stops.length).focus();
      } else return;
      event.preventDefault();
      event.stopImmediatePropagation();
    },
    true,
  );

  $("#order-text").addEventListener("paste", (event) => {
    const data = event.clipboardData;
    if (!data) return;
    const files = [...data.files];
    if (files.length) {
      event.preventDefault();
      addFiles(files);
      return;
    }
    const text = data.getData("text/plain");
    if (text.length > ATTACH.LONG_PASTE) {
      event.preventDefault();
      addPastedText(text);
    }
  });

  // Dropped anywhere on the window, files go into the order box.
  document.addEventListener("dragenter", (event) => {
    if (!carriesFiles(event)) return;
    dragsOver++;
    showDrop(true);
  });
  document.addEventListener("dragleave", (event) => {
    if (!carriesFiles(event)) return;
    dragsOver = Math.max(0, dragsOver - 1);
    if (!dragsOver) showDrop(false);
  });
  document.addEventListener("dragover", (event) => {
    if (!carriesFiles(event)) return;
    // The page never opens a dropped file itself.
    event.preventDefault();
    event.dataTransfer.dropEffect = takesDrops() ? "copy" : "none";
  });
  document.addEventListener("drop", (event) => {
    if (!carriesFiles(event)) return;
    event.preventDefault();
    endDropLook();
    if (!takesDrops()) return;
    addFiles(event.dataTransfer.files).then(() => $("#order-text").focus());
  });
}
startAttaching();
