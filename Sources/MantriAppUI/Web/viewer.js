"use strict";
/* What the King sent with an order, after it went. Under the King's words,
   wherever the window shows them (the last exchange above the box, the card),
   each picture shows small, and each text or other file as a row with its name
   and size. Any of them opens in the viewer: a picture fitted to the window or
   at its own size, nearer and further; a PDF page by page; a text; a
   recording. Each can be saved into Downloads, and a picture copied.

   The court keeps the files (AttachmentStore.swift) and sends one whole only
   when the window asks for it (`loadAttachment`). The window keeps the small
   pictures it makes of them, and the latest files whole, up to a limit. The
   pages of a PDF are drawn by the app, which has PDFKit (WebCourt+Viewer.swift). */

const SENT = {
  /** Files shown under the words in the last exchange; the card shows them all. */
  SHOWN_ABOVE_BOX: 4,
  /** The longest side of a small picture, in pixels: twice its size on the screen. */
  THUMB: 144,
  /** How much of the files themselves is held, as base64, before the oldest is let go. */
  HELD: 48 * 1024 * 1024,
  /** The steps of − and +, as a share of the file's own size. */
  ZOOMS: [0.1, 0.25, 0.33, 0.5, 0.67, 0.75, 1, 1.25, 1.5, 2, 3, 4, 6, 8],
  /** The most a PDF is made larger to fit the width of the view. */
  PDF_FIT_MOST: 1.5,
  /** The pages of a PDF drawn at once, before those far from the one on show are let go. */
  PAGES_HELD: 40,
  RECORDINGS: /\.(mp4|m4v|mov|webm)$/i,
};

Object.assign(ICONS, {
  zoomIn: icon('<circle cx="8.5" cy="8.5" r="5"/><path d="M12.2 12.2l4.3 4.3M6.3 8.5h4.4M8.5 6.3v4.4"/>'),
  zoomOut: icon('<circle cx="8.5" cy="8.5" r="5"/><path d="M12.2 12.2l4.3 4.3M6.3 8.5h4.4"/>'),
  copyPicture: icon('<path d="M6.5 6.5h10v10h-10z"/><path d="M13.5 6.5v-3h-10v10h3"/><path d="M6.5 14l3-3 2.5 2.5 1.5-1.5 3 3"/>'),
  picture: icon('<path d="M3 4.5h14v11H3z"/><path d="M3 13l4-4 4 4 2-2 4 4"/><circle cx="13" cy="8" r="1.2"/>'),
  film: icon('<path d="M3 4.5h14v11H3zM6 4.5v11M14 4.5v11M3 8h3M3 12h3M14 8h3M14 12h3"/>'),
});

const sent = {
  whole: new Map(), // "orderID/index" → {name, kind, mimeType, data}, oldest first
  thumbs: {}, // "orderID/index" → a small picture as a data URL, or "" when it cannot be drawn
  sizes: {}, // "orderID/index" → a picture's own {width, height}
  asked: new Set(), // asked of the court and not yet come
  gone: new Set(), // no longer kept by the court
  view: null, // what the viewer shows: {orderID, index, zoom, pdf}
  opener: null, // where the viewer was opened from, as placeOf gives it
};

const fileKey = (orderID, index) => `${orderID}/${index}`;
const sentFiles = (record) => record?.attachments || [];

/** What the viewer makes of a file: "picture", "pdf", "text", "recording" or "file". */
function shapeOf(info) {
  if (info.kind === "picture" || info.kind === "text") return info.kind;
  if (info.mimeType === "application/pdf" || /\.pdf$/i.test(info.name)) return "pdf";
  if (info.mimeType.startsWith("video/") || SENT.RECORDINGS.test(info.name)) return "recording";
  return "file";
}
const SHAPE_WORDS = { picture: "picture", pdf: "PDF", text: "text", recording: "recording", file: "file" };

/* ---------- The files themselves ---------- */

/** Asks the court for one file whole, once, unless it is held or gone. */
function askForFile(orderID, index) {
  const key = fileKey(orderID, index);
  if (sent.whole.has(key) || sent.asked.has(key) || sent.gone.has(key)) return;
  sent.asked.add(key);
  send({ loadAttachment: { orderID, index } });
}

/** Holds a file whole, newest last, and lets the oldest go past SENT.HELD. The one on show stays. */
function holdFile(key, file) {
  sent.whole.delete(key);
  sent.whole.set(key, file);
  const viewing = sent.view && fileKey(sent.view.orderID, sent.view.index);
  let held = [...sent.whole.values()].reduce((total, f) => total + f.data.length, 0);
  for (const [k, f] of sent.whole) {
    if (held <= SENT.HELD) break;
    if (k === key || k === viewing) continue;
    sent.whole.delete(k);
    held -= f.data.length;
  }
}

const dataURL = (file) => `data:${file.mimeType || "application/octet-stream"};base64,${file.data}`;

/** A small picture of a held picture, drawn once; the window is drawn again when it is ready. */
async function makeThumb(key, file) {
  sent.thumbs[key] = null;
  try {
    const picture = new Image();
    picture.src = dataURL(file);
    await picture.decode();
    const { naturalWidth: width, naturalHeight: height } = picture;
    sent.sizes[key] = { width, height };
    const scale = Math.min(1, SENT.THUMB / Math.max(width, height));
    const canvas = document.createElement("canvas");
    canvas.width = Math.max(1, Math.round(width * scale));
    canvas.height = Math.max(1, Math.round(height * scale));
    const pen = canvas.getContext("2d");
    // A clear part of the picture shows on the window's own raised colour.
    pen.fillStyle = "#151b33";
    pen.fillRect(0, 0, canvas.width, canvas.height);
    pen.drawImage(picture, 0, 0, canvas.width, canvas.height);
    sent.thumbs[key] = canvas.toDataURL("image/jpeg", 0.84);
  } catch {
    sent.thumbs[key] = "";
  }
  drawSoon();
  if (sent.view && fileKey(sent.view.orderID, sent.view.index) === key) drawFileView();
}

/** The small picture of a sent picture, or null while it is not made; asked for when needed. */
function thumbOf(orderID, index) {
  const key = fileKey(orderID, index);
  if (key in sent.thumbs) return sent.thumbs[key];
  const file = sent.whole.get(key);
  if (file) makeThumb(key, file);
  else askForFile(orderID, index);
  return null;
}

/** An order the King just gave is on record: what went with it is held already, so it is not asked for. */
function filesSent(orderID, items) {
  (items || []).forEach(({ name, kind, mimeType, data }, i) => holdFile(fileKey(orderID, i), { name, kind, mimeType, data }));
}

/** One file came from the court, or word that it is no longer kept. */
function fileCame({ orderID, index, attachment }) {
  const key = fileKey(orderID, index);
  sent.asked.delete(key);
  if (!attachment) sent.gone.add(key);
  else holdFile(key, attachment);
  if (sent.view && fileKey(sent.view.orderID, sent.view.index) === key) drawFileView();
}

/** An order was deleted: its files go too, and the viewer if it shows one. */
function filesForgotten(orderID) {
  const isOf = (key) => key.startsWith(`${orderID}/`);
  for (const key of [...sent.whole.keys()]) if (isOf(key)) sent.whole.delete(key);
  for (const key of Object.keys(sent.thumbs)) if (isOf(key)) delete sent.thumbs[key];
  if (sent.view?.orderID === orderID) closeFileView();
}

/* ---------- Under the King's words ---------- */

/** One file under the words: a picture small, anything else as its name and size. */
function sentFile(record, info, index, where) {
  const { id } = record.order;
  const shape = shapeOf(info);
  const size = sizeWords(info.byteCount);
  const label = `Open ${info.name}, ${SHAPE_WORDS[shape]}, ${size}`;
  const at = `data-action="openFile" data-value="${escape(id)}|${index}" data-key="${where}File:${escape(id)}|${index}" aria-label="${escape(label)}" data-tip="${escape(`${info.name} · ${size}`)}"`;
  if (shape === "picture") {
    const thumb = thumbOf(id, index);
    const face = thumb ? `<img src="${thumb}" alt="">` : `<span class="thumb-wait${thumb === "" ? " is-blank" : ""}">${ICONS.picture}</span>`;
    return `<li class="is-picture"><button class="sent-thumb" ${at}>${face}</button></li>`;
  }
  const mark = { text: ICONS.lines, pdf: ICONS.page, recording: ICONS.film }[shape] || ICONS.page;
  return `<li class="is-${shape}"><button class="sent-file" ${at}>${mark}<span class="clip">${escape(info.name)}</span><span class="mono mute">${size}</span></button></li>`;
}

/** The files sent with an order, as they sit under the King's words. `limit` keeps the last exchange short. */
function sentStrip(record, { limit = Infinity, where }) {
  const files = sentFiles(record);
  if (!files.length) return "";
  const shown = files.slice(0, limit);
  const rest = files.length - shown.length;
  const more = rest
    ? `<li>${button("openCard", record.order.id, `+${rest} more`, { look: "text-button", name: `${plural(rest, "more file")} sent with this order. Open its card` })}</li>`
    : "";
  return `<ul class="sent-files at-${where}" aria-label="Sent with the order">${shown.map((info, i) => sentFile(record, info, i, where)).join("")}${more}</ul>`;
}

/* ---------- The viewer ---------- */

const viewed = () => sent.view && sentFiles(recordOf(sent.view.orderID))[sent.view.index];
const viewedKey = () => fileKey(sent.view.orderID, sent.view.index);

function openFileView(orderID, index) {
  if (!sentFiles(recordOf(orderID))[index]) return;
  if (!sent.view) sent.opener = placeOf(pressed || document.activeElement);
  showFile(orderID, index);
  $("#file-view [data-view=close]")?.focus();
}

function showFile(orderID, index) {
  leavePDF();
  sent.view = { orderID, index, zoom: "fit", pdf: null };
  askForFile(orderID, index);
  drawFileView();
}

function closeFileView() {
  if (!sent.view) return;
  leavePDF();
  sent.view = null;
  drawFileView();
  returnTo(sent.opener);
  sent.opener = null;
  draw();
}

/** Steps to the next or the last file of the same order. */
function stepFile(by) {
  const count = sentFiles(recordOf(sent.view.orderID)).length;
  if (count < 2) return;
  showFile(sent.view.orderID, (sent.view.index + by + count) % count);
  $("#file-view [data-view=close]")?.focus();
}

/** What the viewer says of the file under its name. */
function fileFacts(info, shape, key) {
  const facts = [SHAPE_WORDS[shape], sizeWords(info.byteCount)];
  const size = sent.sizes[key];
  if (shape === "picture" && size) facts.push(`${size.width} × ${size.height}`);
  if (shape === "pdf" && sent.view.pdf?.pages) facts.push(plural(sent.view.pdf.pages.length, "page"));
  const file = sent.whole.get(key);
  if (shape === "text" && file) facts.push(plural(textOf(file).split("\n").length, "line"));
  const count = sentFiles(recordOf(sent.view.orderID)).length;
  if (count > 1) facts.push(`${sent.view.index + 1} of ${count} files`);
  return facts.join(" · ");
}

const textOf = (file) => (file.text ??= new TextDecoder().decode(Uint8Array.from(atob(file.data), (c) => c.charCodeAt(0))));

const viewButton = (does, label, { name = label, look = "button small", more = "" } = {}) =>
  `<button class="${look}" data-view="${does}" aria-label="${escape(name)}" data-tip="${escape(name)}" ${more}>${label}</button>`;

/** The viewer, drawn whole: when a file opens or comes, and when it closes. Zoom changes only its size. */
function drawFileView() {
  const el = $("#file-view");
  const info = viewed();
  if (!info) sent.view = null;
  el.hidden = !info;
  if (!info) {
    el.replaceChildren();
    el.drawnHTML = "";
    return;
  }
  const key = viewedKey();
  const shape = shapeOf(info);
  const file = sent.whole.get(key);
  const zooms = (shape === "picture" || (shape === "pdf" && sent.view.pdf?.pages)) && file;
  const zoomTools = zooms
    ? `<div class="zoom" role="group" aria-label="Size">${viewButton("out", ICONS.zoomOut, { name: "Smaller (−)", look: "icon-button" })}<output class="mono" aria-live="polite"></output>${viewButton("in", ICONS.zoomIn, { name: "Larger (+)", look: "icon-button" })}${viewButton("fit", "Fit", { name: shape === "pdf" ? "Fit the width (9)" : "Fit the window (9)", more: 'aria-pressed="false"' })}${viewButton("actual", "Actual size", { name: "Actual size (0)", more: 'aria-pressed="false"' })}</div>`
    : "";
  const copying = file && shape === "picture" ? viewButton("copyPicture", `${ICONS.copyPicture}Copy picture`, { name: "Copy picture" }) : file && shape === "text" ? viewButton("copyText", "Copy text") : "";
  const saving = file ? viewButton("save", `${ICONS.tray}Save to Downloads`, { name: "Save to Downloads" }) : "";
  const pages = shape === "pdf" && sent.view.pdf?.pages?.length > 1;
  const pageTools = pages
    ? `<div class="pages-step" role="group" aria-label="Pages">${viewButton("previousPage", ICONS.up, { name: "Previous page (Page Up)", look: "icon-button" })}<output class="mono" aria-live="polite"></output>${viewButton("nextPage", ICONS.down, { name: "Next page (Page Down)", look: "icon-button" })}</div>`
    : "";
  const count = sentFiles(recordOf(sent.view.orderID)).length;
  const keys = [count > 1 ? "<kbd>←</kbd><kbd>→</kbd> files" : "", zooms ? "<kbd>−</kbd><kbd>+</kbd> size · <kbd>0</kbd> actual · <kbd>9</kbd> fit" : "", pages ? "<kbd>Page Up</kbd><kbd>Page Down</kbd> pages" : "", "<kbd>esc</kbd> close"]
    .filter(Boolean)
    .join(" · ");
  const html = `<div class="sheet" role="dialog" aria-modal="true" aria-labelledby="file-view-name" data-shape="${shape}"><header><div class="named"><h2 id="file-view-name" class="clip">${escape(info.name)}</h2><p class="mono mute">${escape(fileFacts(info, shape, key))}</p></div>${zoomTools}${copying}${saving}${viewButton("close", "Close <kbd>esc</kbd>", { name: "Close (Escape)", look: "button main" })}</header><div class="view-body" tabindex="0" aria-label="${escape(info.name)}">${fileBody(info, shape, file)}</div><footer>${pageTools}<p class="keys" aria-hidden="true">${keys}</p></footer></div>`;
  if (el.drawnHTML === html) return;
  const focused = document.activeElement?.dataset.view;
  const body = el.querySelector(".view-body");
  const scroll = body && [body.scrollLeft, body.scrollTop];
  el.innerHTML = html;
  el.drawnHTML = html;
  fillFileBody(info, shape, file);
  if (scroll && el.dataset.drawn === key) [el.querySelector(".view-body").scrollLeft, el.querySelector(".view-body").scrollTop] = scroll;
  el.dataset.drawn = key;
  if (focused) el.querySelector(`[data-view="${focused}"]`)?.focus();
}

/** What is in the viewer, before the picture or the pages are put in. */
function fileBody(info, shape, file) {
  const key = viewedKey();
  if (sent.gone.has(key)) return `<p class="view-note">${ICONS.info}<span>This file is no longer kept with its order.</span></p>`;
  if (!file) return `<p class="view-note">${ICONS.clock}<span>Getting the file from the court…</span></p>`;
  if (shape === "picture") return sent.thumbs[key] === "" ? `<p class="view-note">${ICONS.warning}<span>This picture could not be shown. Save it to Downloads to open it in an app of its own.</span></p>` : `<img class="shown" alt="${escape(info.name)}">`;
  if (shape === "text") return `<pre>${escape(textOf(file))}</pre>`;
  if (shape === "recording") return `<video class="shown" controls preload="metadata" aria-label="${escape(info.name)}"></video>`;
  if (shape === "pdf") {
    const pdf = sent.view.pdf;
    if (pdf?.pages === null) return `<p class="view-note">${ICONS.warning}<span>This PDF could not be read. Save it to Downloads to open it in an app of its own.</span></p>`;
    if (!pdf?.pages) return `<p class="view-note">${ICONS.clock}<span>Opening the PDF…</span></p>`;
    return `<div class="pdf-pages">${pdf.pages.map((_, i) => `<div class="pdf-page" data-page="${i}"><img alt="Page ${i + 1}"></div>`).join("")}</div>`;
  }
  return `<div class="view-note cannot">${ICONS.page}<span>MANTRI does not show this kind of file. Save it to Downloads to open it in an app of its own.</span></div>`;
}

/** Puts the picture, the recording or the pages in, and sizes them. Big data stays out of the HTML. */
function fillFileBody(info, shape, file) {
  if (!file) return;
  const body = $("#file-view .view-body");
  const key = viewedKey();
  if (shape === "picture") {
    const shown = body.querySelector("img.shown");
    if (!shown) return;
    shown.addEventListener("load", () => {
      sent.sizes[key] = { width: shown.naturalWidth, height: shown.naturalHeight };
      setZoom(sent.view.zoom);
      if (!$("#file-view .named p").textContent.includes("×")) $("#file-view .named p").textContent = fileFacts(info, shape, key);
    });
    shown.src = dataURL(file);
    if (!(key in sent.thumbs)) makeThumb(key, file);
  } else if (shape === "recording") {
    const blob = new Blob([Uint8Array.from(atob(file.data), (c) => c.charCodeAt(0))], { type: file.mimeType || "video/mp4" });
    sent.view.recording = URL.createObjectURL(blob);
    body.querySelector("video").src = sent.view.recording;
  } else if (shape === "pdf") {
    if (!sent.view.pdf) {
      sent.view.pdf = { id: key, pages: undefined, drawn: {}, asked: {}, page: 0 };
      post("openPDF", { id: key, data: file.data });
      return;
    }
    if (!sent.view.pdf.pages) return;
    watchPages(body);
    setZoom(sent.view.zoom);
  }
}

/* ---------- Size ---------- */

/** The size the file is shown at now, as a share of its own. */
function shownScale() {
  const { zoom } = sent.view;
  if (zoom !== "fit") return zoom;
  const body = $("#file-view .view-body");
  const room = { width: body.clientWidth - 48, height: body.clientHeight - 48 };
  const own = ownSize();
  if (!own) return 1;
  // A picture fits whole, and is never made larger than it is; a PDF fits its width, up to a little over its own size.
  if (shapeOf(viewed()) === "pdf") return Math.max(0.1, Math.min(SENT.PDF_FIT_MOST, room.width / own.width));
  return Math.max(0.01, Math.min(1, room.width / own.width, room.height / own.height));
}

/** The file's own size: a picture's pixels, or the widest page of a PDF in points. */
function ownSize() {
  if (shapeOf(viewed()) === "pdf") {
    const pages = sent.view.pdf?.pages;
    return pages?.length ? { width: Math.max(...pages.map((p) => p.width)), height: pages[0].height } : null;
  }
  return sent.sizes[viewedKey()] || null;
}

/** Shows the file at `zoom` ("fit" or a share of its own size), keeping the middle of what was seen in the middle. */
function setZoom(zoom) {
  const body = $("#file-view .view-body");
  // Only a picture or a PDF shown has a size to change.
  if (!body || !$("#file-view .zoom")) return;
  const middle = { x: (body.scrollLeft + body.clientWidth / 2) / (body.scrollWidth || 1), y: (body.scrollTop + body.clientHeight / 2) / (body.scrollHeight || 1) };
  sent.view.zoom = zoom;
  const scale = shownScale();
  const shape = shapeOf(viewed());
  if (shape === "picture") {
    const own = ownSize();
    const shown = body.querySelector("img.shown");
    if (!own || !shown) return;
    shown.style.width = `${Math.round(own.width * scale)}px`;
    shown.style.height = `${Math.round(own.height * scale)}px`;
  } else if (shape === "pdf") {
    for (const page of body.querySelectorAll(".pdf-page")) {
      const size = sent.view.pdf.pages[page.dataset.page];
      page.style.width = `${Math.round(size.width * scale)}px`;
      page.style.height = `${Math.round(size.height * scale)}px`;
    }
    drawVisiblePages(body);
  }
  body.scrollLeft = middle.x * body.scrollWidth - body.clientWidth / 2;
  body.scrollTop = middle.y * body.scrollHeight - body.clientHeight / 2;
  const output = $("#file-view .zoom output");
  if (output) output.textContent = `${Math.round(scale * 100)}%`;
  $("#file-view [data-view=fit]")?.setAttribute("aria-pressed", String(zoom === "fit"));
  $("#file-view [data-view=actual]")?.setAttribute("aria-pressed", String(zoom === 1));
}

/** One step larger or smaller from the size shown now. */
function stepZoom(by) {
  const now = shownScale();
  const next = by > 0 ? SENT.ZOOMS.find((z) => z > now + 0.001) : SENT.ZOOMS.findLast((z) => z < now - 0.001);
  if (next) setZoom(next);
}

/* ---------- A PDF, page by page ---------- */

/** The app has read the PDF: the size of each page in points, or null when it could not. */
function pdfOpened(id, pages) {
  const pdf = sent.view?.pdf;
  if (!pdf || pdf.id !== id) return;
  pdf.pages = pages;
  drawFileView();
}

/** The app has drawn one page `width` pixels wide. */
function pdfPageDrawn(id, page, width, url) {
  const pdf = sent.view?.pdf;
  if (!pdf || pdf.id !== id) return;
  delete pdf.asked[page];
  pdf.drawn[page] = { width, url };
  const shown = $(`#file-view .pdf-page[data-page="${page}"] img`);
  if (shown) shown.src = url;
  // Pages far from the one on show are let go, and drawn again if they come back.
  const held = Object.keys(pdf.drawn).map(Number);
  if (held.length <= SENT.PAGES_HELD) return;
  held.sort((a, b) => Math.abs(b - pdf.page) - Math.abs(a - pdf.page));
  for (const far of held.slice(0, held.length - SENT.PAGES_HELD)) {
    delete pdf.drawn[far];
    $(`#file-view .pdf-page[data-page="${far}"] img`)?.removeAttribute("src");
  }
}

function leavePDF() {
  if (sent.view?.pdf) post("closePDF", { id: sent.view.pdf.id });
  if (sent.view?.recording) URL.revokeObjectURL(sent.view.recording);
}

/** The width in pixels a page is drawn at for its size on the screen, in steps, so that a small change draws nothing again. */
const pageWidth = (shown) => Math.min(4096, Math.ceil((shown * devicePixelRatio) / 256) * 256);

function watchPages(body) {
  body.addEventListener("scroll", () => {
    drawVisiblePages(body);
    sayPage(body);
  }, { passive: true });
}

/** Asks for the pages in sight, and those just above and below, at the width they are shown. */
function drawVisiblePages(body) {
  const pdf = sent.view?.pdf;
  if (!pdf?.pages) return;
  const top = body.scrollTop - body.clientHeight;
  const bottom = body.scrollTop + 2 * body.clientHeight;
  for (const page of body.querySelectorAll(".pdf-page")) {
    if (page.offsetTop + page.offsetHeight < top || page.offsetTop > bottom) continue;
    const i = Number(page.dataset.page);
    const width = pageWidth(page.offsetWidth);
    const drawn = pdf.drawn[i];
    if (drawn) page.querySelector("img").src ||= drawn.url;
    if ((drawn && drawn.width >= width) || pdf.asked[i] >= width) continue;
    pdf.asked[i] = width;
    post("drawPDFPage", { id: pdf.id, page: i, width });
  }
  sayPage(body);
}

/** "Page 2 of 12": the page that fills most of the top of the view. */
function sayPage(body) {
  const pdf = sent.view?.pdf;
  const output = $("#file-view .pages-step output");
  if (!pdf?.pages || !output) return;
  const line = body.scrollTop + body.clientHeight / 3;
  const pages = [...body.querySelectorAll(".pdf-page")];
  const on = pages.findLast((p) => p.offsetTop <= line) || pages[0];
  pdf.page = Number(on.dataset.page);
  output.textContent = `Page ${pdf.page + 1} of ${pdf.pages.length}`;
}

function stepPage(by) {
  const body = $("#file-view .view-body");
  const pdf = sent.view?.pdf;
  if (!body || !pdf?.pages) return;
  const next = Math.max(0, Math.min(pdf.pages.length - 1, pdf.page + by));
  const page = body.querySelector(`.pdf-page[data-page="${next}"]`);
  body.scrollTop = page.offsetTop - 16;
  sayPage(body);
}

/* ---------- Saving and copying ---------- */

function saveFile() {
  const file = sent.whole.get(viewedKey());
  if (file) post("saveToDownloads", { name: viewed().name, data: file.data });
}

/** The app saved the file into Downloads as `name`, or says why it could not. */
function fileSaved(name, why) {
  if (why) {
    addNotice(`“${name}” could not be saved into Downloads: ${why}`);
    tell(`“${name}” could not be saved into Downloads.`);
    draw();
  } else toast(`Saved to Downloads as ${name}`);
}

function pictureCopied(isCopied) {
  toast(isCopied ? "Picture copied" : "The picture could not be copied.");
}

const VIEWER_ACTIONS = {
  openFile(value) {
    const [orderID, index] = value.split("|");
    openFileView(orderID, Number(index));
  },
};

/* ---------- The King's hands ---------- */

function startViewer() {
  const el = $("#file-view");
  el.addEventListener("click", (event) => {
    const does = event.target.closest("[data-view]")?.dataset.view;
    if (!does) {
      if (event.target === el) closeFileView();
      return;
    }
    event.stopPropagation();
    if (does === "close") closeFileView();
    else if (does === "in") stepZoom(1);
    else if (does === "out") stepZoom(-1);
    else if (does === "fit") setZoom("fit");
    else if (does === "actual") setZoom(1);
    else if (does === "save") saveFile();
    else if (does === "copyPicture") post("copyPicture", { data: sent.whole.get(viewedKey()).data });
    else if (does === "copyText") copy(textOf(sent.whole.get(viewedKey())));
    else if (does === "previousPage") stepPage(-1);
    else if (does === "nextPage") stepPage(1);
  });

  // A pinch on the trackpad, or Control and the scroll wheel, makes it larger or smaller in place.
  const zoomTo = (scale) => setZoom(Math.max(0.05, Math.min(8, scale)));
  el.addEventListener(
    "wheel",
    (event) => {
      if (!event.ctrlKey || !sent.view || !$("#file-view .zoom")) return;
      event.preventDefault();
      zoomTo(shownScale() * Math.exp(-event.deltaY / 100));
    },
    { passive: false },
  );
  let pinchedFrom = 1;
  el.addEventListener("gesturestart", (event) => {
    if (!sent.view || !$("#file-view .zoom")) return;
    event.preventDefault();
    pinchedFrom = shownScale();
  });
  el.addEventListener("gesturechange", (event) => {
    if (!sent.view || !$("#file-view .zoom")) return;
    event.preventDefault();
    zoomTo(pinchedFrom * event.scale);
  });

  new ResizeObserver(() => sent.view?.zoom === "fit" && setZoom("fit")).observe(el);

  // Ahead of the window's own keys: while a file is open, the keys are the viewer's.
  // Those it does not take do what they do in the page (scroll, select, copy), and
  // nothing behind it hears them.
  document.addEventListener(
    "keydown",
    (event) => {
      if (!sent.view) return;
      event.stopImmediatePropagation();
      const { key, metaKey, ctrlKey, altKey, shiftKey } = event;
      const onText = !!event.target.closest?.("#file-view pre, #file-view video");
      if (key === "Escape") closeFileView();
      else if (metaKey || ctrlKey || altKey) return;
      else if (key === "ArrowRight" && !onText) stepFile(1);
      else if (key === "ArrowLeft" && !onText) stepFile(-1);
      else if ((key === "+" || key === "=") && $("#file-view .zoom")) stepZoom(1);
      else if ((key === "-" || key === "_") && $("#file-view .zoom")) stepZoom(-1);
      else if (key === "0" && $("#file-view .zoom")) setZoom(1);
      else if (key === "9" && $("#file-view .zoom")) setZoom("fit");
      else if (key === "PageDown" && sent.view.pdf?.pages) stepPage(1);
      else if (key === "PageUp" && sent.view.pdf?.pages) stepPage(-1);
      else if (key === "Tab") {
        const stops = [...el.querySelectorAll("button, .view-body, video")].filter((s) => s.checkVisibility());
        const next = stops.indexOf(document.activeElement) + (shiftKey ? -1 : 1);
        stops.at(next % stops.length)?.focus();
      } else return;
      event.preventDefault();
    },
    true,
  );
}
startViewer();
