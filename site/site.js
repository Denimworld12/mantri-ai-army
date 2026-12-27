(function () {
  "use strict";

  var root = document.documentElement;
  root.classList.remove("no-js");
  root.classList.add("js");

  var reducedMotion = window.matchMedia("(prefers-reduced-motion: reduce)");
  function calm() { return reducedMotion.matches; }

  function el(tag, className, text) {
    var node = document.createElement(tag);
    if (className) node.className = className;
    if (text != null) node.textContent = text;
    return node;
  }

  function link(href, className, text) {
    var a = el("a", className, text);
    a.href = href;
    return a;
  }

  // ---- Header: a hairline once the page has moved ---------------------------
  var header = document.querySelector("[data-header]");
  if (header) {
    var setScrolled = function () { header.classList.toggle("is-scrolled", window.scrollY > 4); };
    setScrolled();
    window.addEventListener("scroll", setScrolled, { passive: true });
  }

  // ---- Mobile navigation -------------------------------------------------
  var toggle = document.querySelector("[data-nav-toggle]");
  var menu = document.getElementById("site-menu");
  if (toggle && menu) {
    var setOpen = function (open) {
      toggle.setAttribute("aria-expanded", String(open));
      menu.classList.toggle("is-open", open);
    };
    toggle.addEventListener("click", function () {
      setOpen(toggle.getAttribute("aria-expanded") !== "true");
    });
    menu.addEventListener("click", function (event) {
      if (event.target.closest("a")) setOpen(false);
    });
    document.addEventListener("keydown", function (event) {
      if (event.key === "Escape" && toggle.getAttribute("aria-expanded") === "true") {
        setOpen(false);
        toggle.focus();
      }
    });
  }

  // ---- The sample Decision card ------------------------------------------
  // Nothing is sent anywhere: this only shows what answering a card feels like.
  var card = document.querySelector("[data-decision]");
  if (card) {
    var ask = card.querySelector("[data-decision-ask]");
    var sent = card.querySelector("[data-decision-sent]");
    var send = card.querySelector("[data-decision-send]");
    var reset = card.querySelector("[data-decision-reset]");
    var title = card.querySelector("[data-decision-title]");
    var choiceOut = card.querySelector("[data-decision-choice]");
    var live = card.querySelector("[data-decision-live]");

    var showSent = function () {
      var picked = card.querySelector('input[type="radio"]:checked');
      choiceOut.textContent = picked ? picked.value : "";
      ask.hidden = true;
      ask.classList.remove("is-leaving", "is-back");
      sent.hidden = false;
      title.focus({ preventScroll: true });
      live.textContent = "Sample answer sent: " + choiceOut.textContent + ".";
    };

    send.addEventListener("click", function () {
      if (calm()) { showSent(); return; }
      ask.classList.add("is-leaving");
      window.setTimeout(showSent, 160);
    });

    reset.addEventListener("click", function () {
      sent.hidden = true;
      ask.hidden = false;
      if (!calm()) ask.classList.add("is-back");
      live.textContent = "";
      var picked = card.querySelector('input[type="radio"]:checked') || card.querySelector('input[type="radio"]');
      if (picked) picked.focus({ preventScroll: true });
    });
  }

  // ---- Sample folders: an ARIA tabs widget ----------------------------------
  var folders = document.querySelector("[data-folders]");
  if (folders) {
    var tabs = Array.prototype.slice.call(folders.querySelectorAll('[role="tab"]'));
    var ink = folders.querySelector("[data-folders-ink]");

    var panelFor = function (tab) { return document.getElementById(tab.getAttribute("aria-controls")); };

    var placeInk = function (tab) {
      if (!ink || !tab) return;
      ink.style.setProperty("--ink-x", tab.offsetLeft + "px");
      ink.style.setProperty("--ink-w", String(tab.offsetWidth / 100));
    };

    var select = function (tab, byKey) {
      folders.classList.toggle("is-keyed", !!byKey);
      tabs.forEach(function (t) {
        var on = t === tab;
        t.setAttribute("aria-selected", String(on));
        t.tabIndex = on ? 0 : -1;
        var panel = panelFor(t);
        if (!panel) return;
        panel.hidden = !on;
        panel.classList.toggle("is-entering", on && !byKey);
      });
      placeInk(tab);
    };

    var current = tabs.filter(function (t) { return t.getAttribute("aria-selected") === "true"; })[0] || tabs[0];
    tabs.forEach(function (t) {
      var panel = panelFor(t);
      if (panel) panel.hidden = t !== current;
    });
    placeInk(current);

    tabs.forEach(function (tab, i) {
      tab.addEventListener("click", function () { select(tab, false); });
      tab.addEventListener("keydown", function (event) {
        var next = null;
        if (event.key === "ArrowRight") next = tabs[(i + 1) % tabs.length];
        else if (event.key === "ArrowLeft") next = tabs[(i - 1 + tabs.length) % tabs.length];
        else if (event.key === "Home") next = tabs[0];
        else if (event.key === "End") next = tabs[tabs.length - 1];
        if (!next) return;
        event.preventDefault();
        next.focus();
        select(next, true);
      });
    });

    window.addEventListener("resize", function () {
      placeInk(tabs.filter(function (t) { return t.getAttribute("aria-selected") === "true"; })[0]);
    });
    if (document.fonts && document.fonts.ready) {
      document.fonts.ready.then(function () { placeInk(tabs.filter(function (t) { return t.getAttribute("aria-selected") === "true"; })[0]); });
    }
  }

  // ---- Copy buttons ---------------------------------------------------------
  var copyLive = document.querySelector("[data-copy-live]");
  document.querySelectorAll("[data-copy]").forEach(function (button) {
    var source = button.parentNode.querySelector("[data-copy-source]");
    if (!source) return;
    var timer = null;
    button.addEventListener("click", function () {
      var text = source.textContent.trim();
      var done = function () {
        button.classList.add("is-done");
        if (copyLive) copyLive.textContent = "Copied.";
        window.clearTimeout(timer);
        timer = window.setTimeout(function () {
          button.classList.remove("is-done");
          if (copyLive) copyLive.textContent = "";
        }, 1800);
      };
      var fallback = function () {
        var range = document.createRange();
        range.selectNodeContents(source);
        var selection = window.getSelection();
        selection.removeAllRanges();
        selection.addRange(range);
        if (copyLive) copyLive.textContent = "Selected. Press Command C to copy.";
      };
      if (navigator.clipboard && navigator.clipboard.writeText) {
        navigator.clipboard.writeText(text).then(done, fallback);
      } else {
        fallback();
      }
    });
  });

  // ---- How an order runs: the rail fills as you read ------------------------
  var steps = document.querySelector("[data-steps]");
  if (steps) {
    var stepItems = Array.prototype.slice.call(steps.querySelectorAll(".step"));
    var ticking = false;
    // A step stays lit once reached, so scrolling back up does not undo it.
    var furthest = -1;
    var track = function () {
      ticking = false;
      var line = window.innerHeight * 0.6;
      stepItems.forEach(function (step, i) {
        if (i > furthest && step.getBoundingClientRect().top < line) furthest = i;
      });
      var reached = furthest;
      stepItems.forEach(function (step, i) { step.classList.toggle("is-reached", i <= reached); });
      var last = stepItems[stepItems.length - 1];
      var span = last ? last.offsetTop : 0;
      var progress = reached < 0 || !span ? 0 : stepItems[reached].offsetTop / span;
      steps.style.setProperty("--progress", String(progress));
    };
    steps.setAttribute("data-tracking", "");
    track();
    window.addEventListener("scroll", function () {
      if (!ticking) { ticking = true; window.requestAnimationFrame(track); }
    }, { passive: true });
    window.addEventListener("resize", track);
  }

  // ---- Arrive when scrolled into view -----------------------------------------
  if (!calm() && "IntersectionObserver" in window) {
    var waiting = Array.prototype.slice.call(document.querySelectorAll("[data-reveal]")).filter(function (node) {
      return node.getBoundingClientRect().top > window.innerHeight;
    });
    if (waiting.length) {
      var observer = new IntersectionObserver(function (entries) {
        entries.forEach(function (entry) {
          if (!entry.isIntersecting) return;
          entry.target.classList.remove("is-waiting");
          observer.unobserve(entry.target);
        });
      }, { rootMargin: "0px 0px -12% 0px" });
      waiting.forEach(function (node) {
        node.classList.add("is-waiting");
        observer.observe(node);
      });
    }
  }

  // ---- Platform status, drawn from platforms.js -----------------------------
  var data = window.MANTRI_PLATFORMS;
  if (!data || !Array.isArray(data.platforms)) return;

  var STATUS_LABEL = {
    "available": "Available",
    "in-progress": "In progress",
    "not-released": "Not released",
  };

  function said(platform) {
    var says = platform.says || {};
    return says[platform.status] || { short: STATUS_LABEL[platform.status] || platform.status, detail: "" };
  }

  function downloadUrl(platform) {
    return platform.download || data.releasesUrl;
  }

  function icon(id) {
    var svg = document.querySelector('template[data-os-icon="' + id + '"]');
    return svg ? svg.content.cloneNode(true) : document.createTextNode("");
  }

  function statusPill(platform) {
    var pill = el("span", "status status--" + platform.status);
    var mark = el("span", "status__mark");
    mark.setAttribute("aria-hidden", "true");
    pill.appendChild(mark);
    pill.appendChild(document.createTextNode(STATUS_LABEL[platform.status] || platform.status));
    return pill;
  }

  // The platform table.
  var rows = document.querySelector("[data-platform-rows]");
  if (rows) {
    rows.textContent = "";
    data.platforms.forEach(function (platform) {
      var words = said(platform);
      var tr = el("tr", "platform-row platform-row--" + platform.status);

      var system = el("th", "platform-row__system");
      system.scope = "row";
      var name = el("span", "platform-row__name");
      name.appendChild(icon(platform.id));
      name.appendChild(el("span", null, platform.name));
      system.appendChild(name);
      tr.appendChild(system);

      var status = el("td", "platform-row__status");
      status.appendChild(statusPill(platform));
      if (words.short !== STATUS_LABEL[platform.status]) {
        status.appendChild(el("span", "platform-row__short", words.short));
      }
      tr.appendChild(status);

      var detail = el("td", "platform-row__detail");
      detail.appendChild(el("p", null, words.detail));
      tr.appendChild(detail);

      var action = el("td", "platform-row__action");
      if (platform.status === "available") {
        action.appendChild(link(downloadUrl(platform), "btn btn--ink btn--sm", platform.downloadLabel));
      }
      if (platform.moreUrl) {
        action.appendChild(link(platform.moreUrl, "text-link", platform.moreLabel));
      }
      tr.appendChild(action);

      rows.appendChild(tr);
    });
  }

  // The platform line under the hero.
  var badges = document.querySelector("[data-platform-badges]");
  if (badges) {
    badges.textContent = "";
    data.platforms.forEach(function (platform) {
      var li = el("li", "os-badge os-badge--" + platform.status);
      li.appendChild(icon(platform.id));
      li.appendChild(el("span", "os-badge__name", platform.name));
      li.appendChild(el("span", "os-badge__state", said(platform).short));
      badges.appendChild(li);
    });
  }

  // Every download button that names a system.
  document.querySelectorAll("[data-download]").forEach(function (button) {
    var platform = data.platforms.filter(function (p) { return p.id === button.getAttribute("data-download"); })[0];
    if (!platform) return;
    if (platform.status === "available") {
      button.href = downloadUrl(platform);
      button.hidden = false;
    } else {
      button.hidden = true;
    }
  });

  // One plain sentence for the FAQ.
  var summary = document.querySelector("[data-platform-summary]");
  if (summary) {
    var available = data.platforms.filter(function (p) { return p.status === "available"; });
    var others = data.platforms.filter(function (p) { return p.status !== "available"; });
    var names = function (list) {
      var n = list.map(function (p) { return p.name; });
      return n.length > 1 ? n.slice(0, -1).join(", ") + " and " + n[n.length - 1] : n.join("");
    };
    var text = available.length
      ? "Today you can download MANTRI for " + names(available) + "."
      : "No build is available to download yet.";
    others.forEach(function (p) {
      text += " " + p.name + ": " + said(p).short.toLowerCase() + ".";
    });
    summary.textContent = text;
  }
})();
