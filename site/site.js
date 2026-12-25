(function () {
  "use strict";

  document.documentElement.classList.remove("no-js");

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

  // ---- Platform status, drawn from platforms.js ---------------------------
  var data = window.MANTRI_PLATFORMS;
  if (!data || !Array.isArray(data.platforms)) return;

  var STATUS_LABEL = {
    "available": "Available",
    "in-progress": "In progress",
    "not-released": "Not released",
  };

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
        action.appendChild(link(downloadUrl(platform), "btn btn--primary btn--sm", platform.downloadLabel));
      }
      if (platform.moreUrl) {
        action.appendChild(link(platform.moreUrl, "text-link", platform.moreLabel));
      }
      tr.appendChild(action);

      rows.appendChild(tr);
    });
  }

  // The small badges under the hero.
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
