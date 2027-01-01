"use strict";
/* The one way between this page and what holds it. The page posts each of
   its messages (WebCourt.swift's PageMessage lists them all) through
   `Transport.post` and takes each CourtEvent, as JSON, in the global
   `receive(json)`. The Mac app also calls page functions of its own (`setAway`,
   `runCommand`, the terminal pane's and the viewer's among them), as a
   Windows window may; a socket carries only CourtEvents. Which way the
   messages travel is picked here and nowhere else:

   - mac: the Mac app's web view. Messages go to `webkit.messageHandlers.court`;
     the app calls `receive(json)` itself. WebCourt.swift handles them.
   - frame: a Windows window. It puts `mantriHost.postMessage(json)` in the
     page before the page's scripts run, takes the same messages as the Mac
     app, and calls `receive(json)` the same way.
   - socket: a browser or a phone, with the page served over http or https.
     Messages and events travel over a WebSocket to `/court` on the page's own
     server, one JSON text per message. What only the device in hand can do
     is done here: copying, and opening a link. A dropped connection is tried
     again, and the page says `ready` again on each, as the Mac page does
     after it reloads, so the server sends everything afresh. index.html's
     own policy lets the page connect nowhere, as the Mac window needs, so a
     server that serves it must serve it with one that lets it reach `/court`.
   - none: nothing holds the page (it was opened as a file). Nothing is sent. */

const Transport = (() => {
  /** Which way the page in `scope` reaches what holds it. */
  function kindIn(scope) {
    if (scope.webkit?.messageHandlers?.court) return "mac";
    if (typeof scope.mantriHost?.postMessage === "function") return "frame";
    if (/^https?:$/.test(scope.location?.protocol ?? "") && typeof scope.WebSocket === "function") return "socket";
    return "none";
  }

  /** The address of the court beside the page's own server. */
  const socketAddress = (location) => `${location.protocol === "https:" ? "wss:" : "ws:"}//${location.host}/court`;

  /** A connection over a WebSocket that is opened again whenever it drops. */
  function overSocket(scope, deliver) {
    let socket = null;
    let isReady = false; // the page has said `ready`, so every new connection says it too
    let retry = 500;

    function open() {
      socket = new scope.WebSocket(socketAddress(scope.location));
      socket.addEventListener("open", () => {
        retry = 500;
        if (isReady) socket.send(JSON.stringify({ ready: {} }));
      });
      socket.addEventListener("message", (event) => deliver(event.data));
      socket.addEventListener("close", () => {
        scope.setTimeout(open, retry);
        retry = Math.min(retry * 2, 8000);
      });
    }
    open();

    return (name, values) => {
      if (name === "copy") return scope.navigator?.clipboard?.writeText(values._0);
      if (name === "openLink") return void scope.open(values._0, "_blank", "noopener");
      // A browser has no title bar or menu bar of the page's own to work.
      if (name === "titleBarPressed" || name === "menuChanged") return;
      if (name === "ready") isReady = true;
      // A message given while the connection is down is lost, as an event is;
      // `ready` on the next connection brings the page up to date.
      if (socket.readyState === scope.WebSocket.OPEN) socket.send(JSON.stringify({ [name]: values }));
    };
  }

  /** Picks the way for the page in `scope` and returns how to post on it. */
  function connect(scope, deliver) {
    const kind = kindIn(scope);
    const post = {
      mac: (name, values) => scope.webkit.messageHandlers.court.postMessage(JSON.stringify({ [name]: values })),
      frame: (name, values) => scope.mantriHost.postMessage(JSON.stringify({ [name]: values })),
      socket: kind === "socket" ? overSocket(scope, deliver) : null,
      none: () => {},
    }[kind];
    return { kind, post };
  }

  // `receive` is window.js's, which comes later; the server says nothing before `ready`.
  const here = connect(globalThis, (json) => globalThis.receive?.(json));
  return {
    /** "mac", "frame", "socket" or "none": the way this page was given. */
    kind: here.kind,
    /** Sends one of the page's messages to what holds it. */
    post: (name, values = {}) => here.post(name, values),
    kindIn,
    connect,
    socketAddress,
  };
})();
