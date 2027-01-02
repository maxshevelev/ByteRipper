// ByteRipper Server — the console. No framework and no build step: the page
// is drawn with DOM calls, text always through textContent, and everything it
// shows comes from /admin/api/*, polled while the tab is visible
// (Design/SERVER_HEADLESS_PLAN.md §8). Activity is asked every second — it is
// the page that shows what a tool is doing right now — and the rest every two.
"use strict";

(() => {
  const POLL_MS = 2000;

  // ---------- DOM ----------

  function h(tag, props, ...children) {
    const el = document.createElement(tag);
    for (const [key, value] of Object.entries(props || {})) {
      if (value === undefined || value === null || value === false) continue;
      if (key === "class") el.className = value;
      else if (key === "text") el.textContent = value;
      else if (key.startsWith("on")) { listen(el, key.slice(2)); el.__on[key.slice(2)] = value; el.__handlers = true; }
      else if (key === "value") el.value = value;
      else el.setAttribute(key, value === true ? "" : value);
    }
    append(el, children);
    return el;
  }

  // An element's handlers sit in `__on`, called through one listener per
  // event: a node `refill` keeps takes the new copy's handlers, so a button
  // acts on what the page shows now, not on what it showed when first drawn.
  function listen(el, type) {
    if (!el.__on) el.__on = {};
    if (!(type in el.__on)) el.addEventListener(type, (event) => el.__on[type](event));
  }

  function adopt(was, node) {
    if (node.__on) {
      for (const type of Object.keys(node.__on)) listen(was, type);
      was.__on = { ...node.__on };
      was.__handlers = true;
    }
    const kept = was.childNodes, fresh = node.childNodes;
    for (let i = 0; i < fresh.length && i < kept.length; i++) adopt(kept[i], fresh[i]);
  }

  function append(el, children) {
    for (const child of [children].flat(Infinity)) {
      if (child === undefined || child === null || child === false) continue;
      el.append(child instanceof Node ? child : document.createTextNode(String(child)));
    }
    return el;
  }

  // `refill` puts `children` in `el`, keeping every node that reads the same
  // as its new copy: a poll that rebuilds a table every second then leaves the rows
  // that did not change where they are, so the row under the pointer does not
  // flicker its hover and a selection or a focus inside it survives.
  function fill(el, ...children) {
    el.replaceChildren();
    return append(el, children);
  }

  // For a table a poll rebuilds: only nodes built fresh for this call, none a
  // view keeps a reference to — a kept node would leave that reference outside
  // the page.
  function refill(el, ...children) {
    const fresh = append(document.createDocumentFragment(), children);
    morph(el, [...fresh.childNodes]);
    return el;
  }

  function sameNode(a, b) {
    if (a.nodeType !== b.nodeType) return false;
    if (a.nodeType !== Node.ELEMENT_NODE) return a.nodeValue === b.nodeValue;
    return a.outerHTML === b.outerHTML;
  }

  // An element the new copy only changes inside, with no handlers of its own,
  // takes the new attributes and is filled the same way; anything else that
  // differs is replaced. A node that reads the same stays, with the new
  // copy's handlers.
  function morph(el, wanted) {
    const old = [...el.childNodes];
    wanted.forEach((node, i) => {
      const was = old[i];
      if (!was) { el.append(node); return; }
      if (sameNode(was, node)) { adopt(was, node); return; }
      if (was.nodeType === Node.ELEMENT_NODE && node.nodeType === Node.ELEMENT_NODE
          && was.tagName === node.tagName && !node.__handlers && !was.__handlers
          && !(was instanceof HTMLInputElement) && !(was instanceof HTMLTextAreaElement)
          && !(was instanceof HTMLSelectElement)) {
        for (const attr of [...was.attributes]) if (!node.hasAttribute(attr.name)) was.removeAttribute(attr.name);
        for (const attr of [...node.attributes]) if (was.getAttribute(attr.name) !== attr.value) was.setAttribute(attr.name, attr.value);
        morph(was, [...node.childNodes]);
        return;
      }
      el.replaceChild(node, was);
    });
    for (let i = wanted.length; i < old.length; i++) old[i].remove();
  }

  const ICONS = {
    file: "M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8z M14 3v5h5",
    chip: "M7 7h10v10H7z M9 3v4 M15 3v4 M9 17v4 M15 17v4 M3 9h4 M3 15h4 M17 9h4 M17 15h4",
    activity: "M3 12h4l3-8 4 16 3-8h4",
    key: "M7.5 21a4.5 4.5 0 1 0 0-9 4.5 4.5 0 0 0 0 9z M10.7 13.3 21 3 M18 6l2.5 2.5 M15.5 8.5 18 11",
    gauge: "M12 14l4-4 M3.5 18a9 9 0 1 1 17 0",
    logout: "M9 21H5a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2h4 M16 17l5-5-5-5 M21 12H9",
    upload: "M12 16V4 M7 9l5-5 5 5 M4 16v3a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-3",
    folder: "M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z",
    refresh: "M21 12a9 9 0 1 1-2.64-6.36 M21 3v6h-6",
    x: "M18 6 6 18 M6 6l12 12",
    pencil: "M12 20h9 M16.5 3.5a2.12 2.12 0 0 1 3 3L7 19l-4 1 1-4z",
    trash: "M3 6h18 M8 6V4h8v2 M6 6l1 14h10l1-14 M10 11v6 M14 11v6",
    up: "M12 19V5 M5 12l7-7 7 7",
    down: "M12 5v14 M19 12l-7 7-7-7",
    copy: "M9 9h11v11H9z M5 15H4V4h11v1",
    check: "M20 6 9 17l-5-5",
    alert: "M12 9v4 M12 17h.01 M10.3 3.9 1.8 18a2 2 0 0 0 1.7 3h17a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0z",
    eye: "M2 12s3.5-7 10-7 10 7 10 7-3.5 7-10 7S2 12 2 12z M12 15a3 3 0 1 0 0-6 3 3 0 0 0 0 6z",
    eyeOff: "M3 3l18 18 M10.6 5.1A10 10 0 0 1 12 5c6.5 0 10 7 10 7a17 17 0 0 1-3.2 4.2 M6.6 6.6A17 17 0 0 0 2 12s3.5 7 10 7a9.8 9.8 0 0 0 5.4-1.6 M9.9 9.9a3 3 0 0 0 4.2 4.2",
    plus: "M12 5v14 M5 12h14",
    ban: "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18z M5.6 5.6l12.8 12.8",
    bot: "M5 8h14v11H5z M12 8V4 M9 13h.01 M15 13h.01 M9 16h6",
    globe: "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18z M3 12h18 M12 3a14 14 0 0 1 0 18 M12 3a14 14 0 0 0 0 18",
    server: "M4 4h16v6H4z M4 14h16v6H4z M8 7h.01 M8 17h.01",
    clock: "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18z M12 7v5l3 2",
    users: "M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2 M9 11a4 4 0 1 0 0-8 4 4 0 0 0 0 8z M22 21v-2a4 4 0 0 0-3-3.9 M16 3.1a4 4 0 0 1 0 7.8",
    plug: "M9 2v6 M15 2v6 M6 8h12v4a6 6 0 0 1-12 0z M12 18v4",
    layers: "M12 2 2 7l10 5 10-5z M2 17l10 5 10-5 M2 12l10 5 10-5",
    database: "M12 8c5 0 9-1.3 9-3s-4-3-9-3-9 1.3-9 3 4 3 9 3z M3 5v14c0 1.7 4 3 9 3s9-1.3 9-3V5 M3 12c0 1.7 4 3 9 3s9-1.3 9-3",
    terminal: "M4 17l6-6-6-6 M12 19h8",
    search: "M11 19a8 8 0 1 0 0-16 8 8 0 0 0 0 16z M21 21l-4.3-4.3",
    // SF Symbols' exclamationmark.magnifyingglass: a review's findings.
    // slider.horizontal.2.arrow.trianglehead.counterclockwise: two sliders in a
    // counterclockwise arrow — a proposal to change a shared definition.
    proposals: "M3.6 12a8.4 8.4 0 1 0 2.46-5.94 M6.06 2.9v3.16h3.16 M8 9.5h1.6 M12.6 9.5H16 M9.6 9.5a1.5 1.5 0 1 0 3 0a1.5 1.5 0 1 0-3 0 M8 14.5h3.4 M14.4 14.5H16 M11.4 14.5a1.5 1.5 0 1 0 3 0a1.5 1.5 0 1 0-3 0",
    reviewFindings: "M10.5 18a7.5 7.5 0 1 0 0-15 7.5 7.5 0 0 0 0 15z M21 21l-5.2-5.2 M10.5 6.8v4.4 M10.5 14.2h.01",
    pause: "M8 5v14 M16 5v14",
    play: "M7 4l13 8-13 8z",
    scroll: "M8 6h13 M8 12h13 M8 18h9 M3 6h.01 M3 12h.01 M3 18h.01",
    braces: "M8 3H7a2 2 0 0 0-2 2v5a2 2 0 0 1-2 2 2 2 0 0 1 2 2v5a2 2 0 0 0 2 2h1 M16 3h1a2 2 0 0 1 2 2v5a2 2 0 0 0 2 2 2 2 0 0 0-2 2v5a2 2 0 0 1-2 2h-1",
    list: "M8 6h13 M8 12h13 M8 18h13 M3 6h.01 M3 12h.01 M3 18h.01",
    arrowRight: "M5 12h14 M13 5l7 7-7 7",
    sliders: "M4 21v-7 M4 10V3 M12 21v-9 M12 8V3 M20 21v-5 M20 12V3 M1 14h6 M9 8h6 M17 16h6",
    link: "M10 13a5 5 0 0 0 7.5.5l3-3a5 5 0 0 0-7-7l-1.7 1.7 M14 11a5 5 0 0 0-7.5-.5l-3 3a5 5 0 0 0 7 7l1.7-1.7",
    // A circle with an i: the module's summary, as the app's (i) shows it.
    info: "M12 21a9 9 0 1 0 0-18 9 9 0 0 0 0 18z M12 8h.01 M12 11v5",
  };

  function icon(name, size = 18) {
    const ns = "http://www.w3.org/2000/svg";
    const svg = document.createElementNS(ns, "svg");
    svg.setAttribute("viewBox", "0 0 24 24");
    svg.setAttribute("width", size);
    svg.setAttribute("height", size);
    svg.setAttribute("fill", "none");
    svg.setAttribute("stroke", "currentColor");
    svg.setAttribute("stroke-width", "1.9");
    svg.setAttribute("stroke-linecap", "round");
    svg.setAttribute("stroke-linejoin", "round");
    svg.setAttribute("aria-hidden", "true");
    for (const d of ICONS[name].split(" M").map((part, index) => (index ? "M" + part : part))) {
      const path = document.createElementNS(ns, "path");
      path.setAttribute("d", d);
      svg.append(path);
    }
    return svg;
  }

  function iconButton(name, title, onclick, extra = "") {
    return h("button", { class: `icon-btn ${extra}`, title, "aria-label": title, type: "button", onclick }, icon(name, 17));
  }

  // ---------- Formatting ----------

  function bytes(n) {
    if (n === undefined || n === null) return "—";
    if (n < 1024) return `${n} B`;
    const units = ["KiB", "MiB", "GiB", "TiB"];
    let value = n / 1024;
    let unit = 0;
    while (value >= 1024 && unit < units.length - 1) { value /= 1024; unit++; }
    return `${value < 10 ? value.toFixed(1) : Math.round(value)} ${units[unit]}`;
  }

  function ago(iso) {
    if (!iso) return "never";
    const seconds = Math.max(0, Math.round((Date.now() - Date.parse(iso)) / 1000));
    if (seconds < 5) return "just now";
    if (seconds < 60) return `${seconds} s ago`;
    if (seconds < 3600) return `${Math.floor(seconds / 60)} min ago`;
    if (seconds < 86400) return `${Math.floor(seconds / 3600)} h ago`;
    return when(iso);
  }

  function when(iso) {
    return new Date(iso).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" });
  }

  function duration(seconds) {
    seconds = Math.max(0, Math.round(seconds));
    const d = Math.floor(seconds / 86400);
    const hh = Math.floor((seconds % 86400) / 3600);
    const m = Math.floor((seconds % 3600) / 60);
    if (d) return `${d} d ${hh} h`;
    if (hh) return `${hh} h ${m} min`;
    if (m) return `${m} min`;
    return `${seconds} s`;
  }

  function plural(n, one, many) {
    return `${n} ${n === 1 ? one : many}`;
  }

  // ---------- Talking to the server ----------

  class ApiError extends Error {
    constructor(message, status) {
      super(message);
      this.status = status;
    }
  }

  function csrf() {
    const found = document.cookie.split(";").map((c) => c.trim()).find((c) => c.startsWith("br_csrf="));
    return found ? found.slice("br_csrf=".length) : "";
  }

  async function call(method, path, body) {
    const headers = { Accept: "application/json" };
    if (method !== "GET") headers["X-CSRF-Token"] = csrf();
    let payload;
    if (body !== undefined) {
      headers["Content-Type"] = "application/json";
      payload = JSON.stringify(body);
    }
    let response;
    try {
      response = await fetch(path, { method, headers, body: payload, credentials: "same-origin", cache: "no-store" });
    } catch {
      throw new ApiError("The server cannot be reached.", 0);
    }
    let data = null;
    try { data = await response.json(); } catch { /* an empty answer */ }
    if (response.status === 401 && path !== "/admin/login" && path !== "/admin/setup" && path !== "/admin/api/password") {
      signedOut();
      throw new ApiError("Signed out.", 401);
    }
    if (!response.ok) throw new ApiError((data && data.error) || response.statusText, response.status);
    return data;
  }

  // An upload goes by XMLHttpRequest, which reports its progress.
  function upload(file, name, note, onProgress) {
    return new Promise((resolve, reject) => {
      const request = new XMLHttpRequest();
      const query = `name=${encodeURIComponent(name)}&file=${encodeURIComponent(file.name)}`
        + (note ? `&note=${encodeURIComponent(note)}` : "");
      request.open("POST", `/admin/api/uploads?${query}`);
      request.setRequestHeader("X-CSRF-Token", csrf());
      request.setRequestHeader("Content-Type", "application/octet-stream");
      request.upload.onprogress = (event) => { if (event.lengthComputable) onProgress(event.loaded / event.total); };
      request.onload = () => {
        let data = null;
        try { data = JSON.parse(request.responseText); } catch { /* none */ }
        if (request.status === 401) { signedOut(); reject(new ApiError("Signed out.", 401)); return; }
        if (request.status >= 200 && request.status < 300) resolve(data);
        else reject(new ApiError((data && data.error) || request.statusText, request.status));
      };
      request.onerror = () => reject(new ApiError("The upload did not reach the server.", 0));
      request.send(file);
    });
  }

  // The clipboard API lives only in a secure context — https, or a loopback
  // address. The console is opened on a LAN or tailnet name over plain HTTP,
  // which is not one; there the old gesture — a selection and execCommand —
  // is the only clipboard the page has.
  async function copy(text, what) {
    let copied = false;
    if (window.isSecureContext && navigator.clipboard) {
      try {
        await navigator.clipboard.writeText(text);
        copied = true;
      } catch { /* the selection below may still work */ }
    }
    if (!copied) copied = copyBySelection(text);
    if (copied) toast(`Copied ${what}`, "ok");
    else toast("The browser did not allow copying; select the text instead.", "error");
  }

  function copyBySelection(text) {
    const area = document.createElement("textarea");
    area.value = text;
    area.setAttribute("readonly", "");
    area.style.position = "fixed";
    area.style.top = "-1000px";
    area.style.opacity = "0";
    document.body.append(area);
    const selection = document.getSelection();
    const previous = selection && selection.rangeCount ? selection.getRangeAt(0) : null;
    area.select();
    area.setSelectionRange(0, text.length);
    let copied = false;
    try { copied = document.execCommand("copy"); } catch { copied = false; }
    area.remove();
    if (previous && selection) {
      selection.removeAllRanges();
      selection.addRange(previous);
    }
    return copied;
  }

  // ---------- Toasts and dialogs ----------

  function toast(message, kind = "ok") {
    const el = h("div", { class: `toast ${kind}` }, icon(kind === "ok" ? "check" : "alert", 17), h("div", { text: message }));
    document.getElementById("toasts").append(el);
    setTimeout(() => {
      el.classList.add("leaving");
      setTimeout(() => el.remove(), 250);
    }, kind === "ok" ? 2600 : 5200);
  }

  function dialog({ icon: iconName, tone = "", title, text, body, actions, wide = false }) {
    const el = h("dialog", wide ? { class: "wide" } : {});
    const close = (value) => { el.close(); el.remove(); return value; };
    let resolveResult;
    const result = new Promise((resolve) => { resolveResult = resolve; });
    el.addEventListener("cancel", () => resolveResult(close(null)));
    append(el, [
      h("div", { class: "dialog-head" },
        h("div", { class: `dialog-icon ${tone}` }, icon(iconName, 20)),
        h("div", {}, h("h3", { text: title }), text ? h("p", { text }) : null)),
      body ? h("div", { class: "dialog-body" }, body) : null,
      h("div", { class: "dialog-foot" },
        actions.map((action) => h("button", {
          class: `btn ${action.kind || ""}`,
          type: "button",
          autofocus: action.focus,
          "data-action": action.label,
          onclick: async () => {
            if (action.run) {
              const outcome = await action.run();
              if (outcome === false) return;
              resolveResult(close(outcome === undefined ? action.value : outcome));
            } else {
              resolveResult(close(action.value));
            }
          },
        }, action.label))),
    ]);
    // An action with `missing` stays disabled while it names what is not
    // filled in, the name in its tooltip: a message under the modal dialog
    // would not be seen.
    const gated = actions.filter((action) => action.missing);
    const check = () => {
      for (const action of gated) {
        const button = el.querySelector(`button[data-action="${CSS.escape(action.label)}"]`);
        const missing = action.missing();
        button.disabled = Boolean(missing);
        button.title = missing ? `Fill in ${missing} first.` : "";
      }
    };
    if (gated.length) {
      el.addEventListener("input", check);
      el.addEventListener("change", check);
      check();
    }
    document.body.append(el);
    el.showModal();
    return result;
  }

  function confirmAction({ title, text, label, danger = true, iconName = "alert" }) {
    return dialog({
      icon: iconName,
      tone: danger ? "danger" : "",
      title,
      text,
      actions: [
        { label: "Cancel", kind: "ghost", value: false },
        { label, kind: danger ? "danger" : "primary", value: true, focus: true },
      ],
    });
  }

  function showSecret({ title, name, secret, preset }) {
    const usage = preset === "app"
      ? "Paste it into ByteRipper ▸ Settings ▸ Code Analysis on the Mac that uses this server."
      : preset === "agent"
        ? "The agent's MCP client connects to /mcp on this server's address and sends it as Authorization: Bearer <secret>."
      : preset === "admin"
        ? "It opens every route, the console's API included: for an administrator's scripts."
        : "A client sends it as Authorization: Bearer <secret>.";
    return dialog({
      icon: "key",
      tone: "ok",
      title,
      text: `The secret of “${name}”.`,
      body: h("div", {},
        h("div", { class: "secret" }, h("span", { text: secret }),
          iconButton("copy", "Copy the secret", () => copy(secret, "the secret"))),
        h("div", { class: "notice" }, icon("alert", 16),
          h("div", { text: "This is the only time the secret is shown: the server keeps nothing but its hash. Store it now." })),
        h("p", { class: "hint", text: usage })),
      actions: [{ label: "Done", kind: "primary", value: true, focus: true }],
    });
  }

  // ---------- State and routing ----------

  const state = {
    session: null,
    page: null,
    timer: null,
    live: null,
    // The sidebar's counts: their elements by page, and the timer that asks.
    counts: {},
    countTimer: null,
    // Which request logs the operator has opened, by token: the page is drawn
    // again on every poll, and a log that shut itself would be unreadable.
    // Which reports the Issues page shows: open, waiting on us or on the
    // reporter, closed, or all.
    issueFilter: "open",
    // The record shown in the detail sheet: its key, and how to draw it from
    // the rows the page last read.
    detail: null,
    ticketState: "open",
  };

  const PAGES = {
    "/admin/documents": { needs: "console.read", title: "Documents", subtitle: "The firmware images the local MCP serves.", icon: "chip", endpoint: "/admin/api/documents", count: "documents", mount: mountDocuments },
    "/admin/activity": { needs: "console.read", title: "Activity", subtitle: "Who is connected now, and what each connection is doing.", icon: "activity", endpoint: "/admin/api/activity", interval: 1000, mount: mountActivity },
    "/admin/tickets": { needs: "records.own", title: "Review Tickets", subtitle: "What verifying agents found in each module's review, and the replies.", icon: "reviewFindings", endpoint: "/admin/api/tickets", interval: 10000, count: "tickets", mount: mountTickets },
    "/admin/issues": { needs: "records.own", title: "Server Issues", subtitle: "What agents reported about the server's tools.", icon: "alert", endpoint: "/admin/api/issues?all=1", interval: 10000, count: "issues", mount: mountIssues },
    "/admin/tokens": { needs: "tokens.own", title: "My tokens", subtitle: "What your Macs, scripts and agents connect with.", icon: "key", endpoint: "/admin/api/tokens", mount: mountTokens },
    "/admin/accounts": { needs: "accounts.manage", title: "Users", subtitle: "Who signs in here, and the tokens of everybody.", icon: "users", endpoint: "/admin/api/accounts", mount: mountAccounts },
    "/admin/catalogue": { needs: "tokens.own", title: "Catalogue", subtitle: "What this server reviewed, by board, firmware and module.", icon: "list", endpoint: "/admin/api/catalog/book", interval: 15000, mount: mountCatalogue },
    "/admin/entrance": { needs: "console.read", title: "Public entrance", subtitle: "What each user reads from outside, and how much they may.", icon: "globe", endpoint: "/admin/api/entrance", interval: 15000, mount: mountEntrance },
    "/admin/configuration": { needs: "console.manage", title: "Configuration", subtitle: "How an agent on this machine connects to the server.", icon: "sliders", endpoint: "/admin/api/configuration", interval: 15000, mount: mountConfiguration },
    "/admin/status": { needs: "console.read", title: "Status", subtitle: "The server, its roles, its limits.", icon: "gauge", endpoint: "/admin/api/status", mount: mountStatus },
  };

  // What the person signed in may do; the server refuses the rest whatever
  // the page shows.
  function can(permission) {
    return Boolean(state.session && state.session.permissions.includes(permission));
  }

  function firstPage() {
    return Object.keys(PAGES).find((path) => can(PAGES[path].needs)) || "/admin/tokens";
  }

  function go(path, replace = false) {
    if (location.pathname + location.search !== path) {
      history[replace ? "replaceState" : "pushState"]({}, "", path);
    }
    render();
  }

  function signedOut() {
    if (location.pathname === "/admin/login") return;
    state.session = null;
    stopPolling();
    const next = location.pathname in PAGES ? `?next=${encodeURIComponent(location.pathname)}` : "";
    go(`/admin/login${next}`, true);
  }

  window.addEventListener("popstate", render);
  document.addEventListener("visibilitychange", () => {
    if (!state.page) return;
    if (document.hidden) { stopPolling(); setLive("paused"); } else { poll(); pollCounts(); }
  });

  async function render() {
    stopPolling();
    const path = location.pathname.replace(/\/+$/, "") || "/admin";
    const app = document.getElementById("app");
    if (path === "/admin/login") { state.page = null; renderLogin(app); return; }
    if (!state.session) {
      fill(app, h("div", { class: "loading" }, h("div", { class: "spinner" })));
      try {
        state.session = await call("GET", "/admin/api/session");
      } catch (error) {
        if (error.status !== 401) fill(app, h("div", { class: "loading", text: error.message }));
        return;
      }
    }
    if (state.session.must_change_password) { state.page = null; renderNewPassword(app); return; }
    if (!(path in PAGES) || !can(PAGES[path].needs)) { go(firstPage(), true); return; }
    renderShell(app, path);
  }

  // ---------- Sign-in ----------

  // A password or a token, with an eye that shows it.
  function secretField(id, label, attributes = {}) {
    const input = h("input", { class: "field", type: "password", id, spellcheck: "false", ...attributes });
    const toggle = iconButton("eye", "Show it", () => {
      const shown = input.type === "text";
      input.type = shown ? "password" : "text";
      toggle.replaceChildren(icon(shown ? "eye" : "eyeOff", 17));
    });
    return { input, root: h("div", {}, h("label", { class: "label", for: id, text: label }), h("div", { class: "reveal" }, input, toggle)) };
  }

  function textField(id, label, attributes = {}) {
    const input = h("input", { class: "field", id, spellcheck: "false", ...attributes });
    return { input, root: h("div", {}, h("label", { class: "label", for: id, text: label }), input) };
  }

  // The card in the middle of an empty page: signing in, the first
  // administrator, a new password. `send` gives what to call, or throws what
  // to say.
  function entryCard(app, { lead, fields, label, send, done, foot }) {
    const error = h("div", {});
    const button = h("button", { class: "btn primary wide", type: "submit" }, label);
    const form = h("form", { class: "form", onsubmit: async (event) => {
      event.preventDefault();
      const missing = fields.find((field) => field.input.required && !field.input.value);
      if (missing) { missing.input.focus(); return; }
      button.disabled = true;
      fill(button, h("span", { class: "spinner" }), label);
      fill(error);
      try {
        await send();
        state.session = null;
        done();
      } catch (failure) {
        fill(error, h("div", { class: "error", text: failure.message }));
        button.disabled = false;
        fill(button, label);
      }
    } }, fields.map((field) => field.root), error, button);
    fill(app, h("div", { class: "login" },
      h("div", { class: "login-card" },
        h("img", { class: "login-logo", src: "/admin/assets/icon.png", alt: "" }),
        h("h1", { text: "ByteRipper Server" }),
        h("p", { class: "lead", text: lead }),
        form,
        foot ? h("div", { class: "login-foot" }, foot) : null)));
    fields[0].input.focus();
  }

  const PASSWORD_HINT = "At least 10 characters.";

  function twice(first, second) {
    if (first.input.value !== second.input.value) throw new ApiError("The two passwords differ.", 0);
  }

  function enter() {
    const next = new URLSearchParams(location.search).get("next");
    go(next && next in PAGES ? next : "/admin", true);
  }

  async function renderLogin(app) {
    fill(app, h("div", { class: "loading" }, h("div", { class: "spinner" })));
    let welcome;
    try {
      welcome = await call("GET", "/admin/api/welcome");
    } catch (error) {
      fill(app, h("div", { class: "loading", text: error.message }));
      return;
    }
    if (location.pathname !== "/admin/login") return;
    if (!welcome.set_up) { renderSetup(app); return; }
    const login = textField("login", "Login", { autocomplete: "username", autocapitalize: "none", required: true });
    const password = secretField("password", "Password", { autocomplete: "current-password", required: true });
    entryCard(app, {
      lead: "Sign in to the console.", fields: [login, password], label: "Sign in",
      send: () => call("POST", "/admin/login", { login: login.input.value, password: password.input.value }),
      done: enter,
      foot: "No account, or a forgotten password? Ask an administrator of this server.",
    });
  }

  // No administrator yet: whoever holds an admin token makes the first one.
  function renderSetup(app) {
    const token = secretField("token", "Admin token", { autocomplete: "off", required: true });
    const login = textField("login", "Login", { autocomplete: "username", autocapitalize: "none", required: true });
    const name = textField("name", "Name", { autocomplete: "name" });
    const password = secretField("password", "Password", { autocomplete: "new-password", placeholder: PASSWORD_HINT, required: true });
    const again = secretField("again", "Password again", { autocomplete: "new-password", required: true });
    entryCard(app, {
      lead: "This server has no administrator yet. Make the first account with its admin token; from then on the console is opened by login and password.",
      fields: [token, login, name, password, again], label: "Make the account",
      send: async () => {
        twice(password, again);
        await call("POST", "/admin/setup", { token: token.input.value.trim(), login: login.input.value,
          name: name.input.value, password: password.input.value });
      },
      done: enter,
      foot: ["No admin token? Make one on the server:", h("code", { text: "byteripper-server token add --name setup --rights admin" })],
    });
  }

  // Signed in with a password an administrator gave.
  function renderNewPassword(app) {
    const old = secretField("old", "Temporary password", { autocomplete: "current-password", required: true });
    const password = secretField("password", "New password", { autocomplete: "new-password", placeholder: PASSWORD_HINT, required: true });
    const again = secretField("again", "New password again", { autocomplete: "new-password", required: true });
    entryCard(app, {
      lead: `Choose a password of your own, ${state.session.name}.`, fields: [old, password, again], label: "Change the password",
      send: async () => {
        twice(password, again);
        await call("POST", "/admin/api/password", { old: old.input.value, new: password.input.value });
      },
      done: () => render(),
      foot: h("button", { class: "btn ghost small", type: "button", onclick: signOut }, "Sign out"),
    });
  }

  async function changePassword() {
    const old = secretField("old", "Current password", { autocomplete: "current-password" });
    const password = secretField("new", "New password", { autocomplete: "new-password", placeholder: PASSWORD_HINT });
    const again = secretField("again", "New password again", { autocomplete: "new-password" });
    const error = h("div", {});
    await dialog({
      icon: "key", title: "Change your password", text: "You are signed out everywhere else. Your tokens go on working.",
      body: h("div", { class: "form" }, old.root, password.root, again.root, error),
      actions: [{ label: "Cancel", kind: "ghost", value: null }, { label: "Change", kind: "primary", run: async () => {
        try {
          twice(password, again);
          await call("POST", "/admin/api/password", { old: old.input.value, new: password.input.value });
          toast("Password changed", "ok");
          return true;
        } catch (failure) {
          fill(error, h("div", { class: "notice", text: failure.message }));
          return false;
        }
      } }],
    });
  }

  // ---------- The shell ----------

  function renderShell(app, path) {
    closeLog();
    closeDetail();
    const page = PAGES[path];
    const name = state.session.name || "admin";
    state.counts = {};
    const nav = h("nav", { class: "nav" }, Object.entries(PAGES).filter(([, info]) => can(info.needs)).map(([target, info]) =>
      h("a", { href: target, class: target === path ? "active" : "", onclick: (event) => { event.preventDefault(); go(target); } },
        icon(info.icon), h("span", { class: "nav-label", text: info.title }),
        info.count ? (state.counts[info.count] = h("span", { class: "count" })) : null)));
    const live = h("span", { class: "live" }, h("span", { class: "dot" }), h("span", { text: "Live" }));
    const actions = h("div", { class: "topbar-actions" });
    const content = h("div", { class: "stack" }, h("div", { class: "loading" }, h("div", { class: "spinner" })));
    fill(app, h("div", { class: "shell" },
      h("aside", { class: "sidebar" },
        h("div", { class: "brand" },
          h("img", { src: "/admin/assets/icon.png", alt: "" }),
          h("div", { class: "brand-text" }, h("div", { class: "brand-name", text: "ByteRipper" }), h("div", { class: "brand-sub", text: "Server console" }))),
        nav,
        h("div", { class: "sidebar-foot" },
          h("div", { class: "who" },
            h("div", { class: "avatar", text: name.slice(0, 1).toUpperCase() }),
            h("div", { class: "who-text" }, h("div", { class: "who-name", text: name }), h("div", { class: "who-role", text: state.session.role || "admin token" })),
            iconButton("key", "Change your password", changePassword)),
          h("button", { class: "btn ghost small", type: "button", onclick: signOut }, icon("logout", 16), h("span", { class: "who-text", text: "Sign out" })))),
      h("main", { class: "main" },
        h("div", { class: "topbar" },
          h("div", {}, h("h1", { text: page.title }), h("p", { text: page.subtitle })),
          h("div", { class: "topbar-actions" }, actions, live)),
        content)));
    document.title = `${page.title} · ByteRipper Server`;
    state.live = live;
    const view = page.mount(actions);
    state.page = { endpoint: page.endpoint, view, content, first: true, interval: page.interval || POLL_MS };
    poll();
    pollCounts();
  }

  // The sidebar's counts, asked every ten seconds on any page: the documents
  // open (and, dimmed, those whose file is missing), the reports not yet
  // resolved, and what the Review Tickets page holds not yet ended: the
  // tickets open (a remark waits) and settled (every remark verified, the
  // close still to do), and the proposals open (votes wait) and agreed (the
  // module's publish still to apply it), as the page's switch sorts them. A
  // count whose endpoint does not answer — no Ghidra role — stays empty.
  async function pollCounts() {
    clearTimeout(state.countTimer);
    state.countTimer = null;
    const counts = state.counts;
    const [status, issues, tickets, proposals] = await Promise.allSettled([
      can("console.read") ? call("GET", "/admin/api/status") : null, call("GET", "/admin/api/issues"),
      call("GET", "/admin/api/tickets"), can("console.read") ? call("GET", "/admin/api/type-proposals") : null]);
    if (state.counts !== counts) return;
    const show = (key, value, hot, extra) => {
      const el = counts[key];
      if (!el) return;
      el.className = `count${hot && value > 0 ? " hot" : ""}`;
      fill(el, value === null ? "" : String(value),
        extra ? h("span", { class: "count-extra", title: `${extra} missing`, text: ` +${extra}` }) : null);
    };
    const docs = status.status === "fulfilled" && status.value && status.value.documents;
    show("documents", docs ? docs.open : null, false, docs && docs.missing ? docs.missing : 0);
    show("issues", issues.status === "fulfilled" && Array.isArray(issues.value)
      ? issues.value.filter(issueWaitsOnUs).length : null, true);
    const board = tickets.status === "fulfilled" && Array.isArray(tickets.value) ? tickets.value : null;
    const waiting = board ? board.filter((ticket) => ticket.state === "open").length : 0;
    const settled = board ? board.filter((ticket) => ticket.state === "settled").length : 0;
    const book = proposals.status === "fulfilled" && Array.isArray(proposals.value) ? proposals.value : [];
    const voting = book.filter((p) => PROPOSAL_STATES.open.includes(p.state)).length;
    const agreed = book.filter((p) => PROPOSAL_STATES.settled.includes(p.state)).length;
    show("tickets", board ? waiting + settled + voting + agreed : null, true);
    if (counts.tickets) {
      counts.tickets.title = board ? `Tickets: ${waiting} open, ${settled} settled. Proposals: ${voting} open, ${agreed} agreed.` : "";
    }
    if (state.counts === counts && state.session && !document.hidden) state.countTimer = setTimeout(pollCounts, 10000);
  }

  async function signOut() {
    try { await call("POST", "/admin/logout"); } catch { /* signed out either way */ }
    state.session = null;
    stopPolling();
    go("/admin/login", true);
  }

  function setLive(mode) {
    if (!state.live) return;
    state.live.className = `live ${mode === "live" ? "" : mode}`;
    state.live.lastChild.textContent = mode === "live" ? "Live" : mode === "paused" ? "Paused" : "Reconnecting…";
  }

  function stopPolling() {
    clearTimeout(state.timer);
    state.timer = null;
    clearTimeout(state.countTimer);
    state.countTimer = null;
  }

  // Asks the page's endpoint now, and again in two seconds.
  async function poll() {
    stopPolling();
    const page = state.page;
    if (!page) return;
    try {
      const data = await call("GET", page.endpoint);
      if (state.page !== page) return;
      if (page.first) { fill(page.content, page.view.root); page.first = false; }
      page.view.update(data);
      setLive("live");
    } catch (error) {
      if (error.status === 401 || state.page !== page) return;
      setLive("down");
    }
    if (state.page === page && !document.hidden) state.timer = setTimeout(poll, page.interval || POLL_MS);
  }

  function refresh() { if (state.page) poll(); }

  // ---------- Pieces ----------

  function tile(iconName, label) {
    const value = h("div", { class: "tile-value" });
    const foot = h("div", { class: "tile-foot" });
    const bar = h("span", {});
    const meter = h("div", { class: "meter" }, bar);
    const root = h("div", { class: "tile" }, h("div", { class: "tile-label" }, icon(iconName, 15), label), value, foot);
    return {
      root,
      set(main, unit, footText, share) {
        fill(value, main, unit ? h("small", { text: unit }) : null);
        fill(foot, footText || "");
        if (share === undefined) { meter.remove(); return; }
        if (!meter.isConnected) root.insertBefore(meter, foot);
        bar.style.width = `${Math.min(100, Math.round(share * 100))}%`;
        meter.className = `meter ${share >= 1 ? "full" : share >= 0.8 ? "warn" : ""}`;
      },
    };
  }

  function card(title, sub, ...rest) {
    const body = h("div", { class: "card-body flush" });
    const head = h("div", { class: "card-head" }, h("h2", {}, title, sub ? h("span", { class: "sub", text: sub }) : null));
    return { root: h("section", { class: "card" }, head, ...rest, body), body, head };
  }

  function empty(iconName, title, text, ...more) {
    return h("div", { class: "empty" }, h("div", { class: "empty-icon" }, icon(iconName, 26)),
      h("h3", { text: title }), h("p", { text }), ...more);
  }

  function copyLine(text, what) {
    return h("div", { class: "copyline" }, h("span", { text, title: text }), iconButton("copy", `Copy ${what}`, () => copy(text, what)));
  }

  async function act(run, done) {
    try {
      const result = await run();
      if (done) toast(typeof done === "function" ? done(result) : done, "ok");
      refresh();
      return result;
    } catch (error) {
      if (error.status !== 401) toast(error.message, "error");
      return undefined;
    }
  }

  // ---------- Documents ----------

  // A document's name and note: asked before an upload and when a row is
  // edited. Files read by a programmer have names alike, so the name is
  // what tells one board's dump from another's.
  // With `catalog`, the catalogue description of the dump below them, as
  // kept (`description`): one form for both, one Save.
  async function describeDocument({ title, text, name, note, label, catalog = false, description = null, naming = true,
                                    requireBoard = false }) {
    const form = catalog ? catalogFields(description, true) : null;
    const nameField = h("input", { class: "field", value: name, maxlength: "200", autocomplete: "off", spellcheck: "false",
      placeholder: "A short name, e.g. NM-D711 BIOS working" });
    const noteField = h("textarea", { class: "field", rows: 3, maxlength: "2000", autocomplete: "off",
      placeholder: "What it is: the board, the chip, how and when it was read" });
    noteField.value = note || "";
    // A new dump is described with its board (CATALOG C2). A dump not
    // described yet may be renamed alone; once anything of the catalogue is
    // given, or a description is kept, the board is required.
    const boardNeeded = () => {
      if (!form) return false;
      if (requireBoard || description) return true;
      const value = form.value();
      return ["board", "vendor", "model", "version", "chip"].some((k) => value[k]);
    };
    const answer = await dialog({
      icon: "pencil", title, text,
      body: h("div", { class: "stack" },
        naming ? h("label", { class: "stack-label", text: "Name" }) : null, naming ? nameField : null,
        naming ? h("label", { class: "stack-label", text: "Note" }) : null, naming ? noteField : null,
        form ? h("h4", { class: "stack-label", text: "For the catalogue" }) : null, form ? form.body : null),
      actions: [
        { label: "Cancel", kind: "ghost", value: null },
        { label, kind: "primary", focus: true, missing: () => {
          const absent = [];
          if (naming && !nameField.value.trim()) absent.push("the name");
          if (form && !form.value().board && boardNeeded()) absent.push("the board");
          return absent.length ? absent.join(" and ") : null;
        }, run: () => {
          let catalogValue = form ? form.value() : null;
          if (catalogValue && !boardNeeded()) catalogValue = null;
          return { name: nameField.value.trim(), note: noteField.value.trim(), catalog: catalogValue };
        } },
      ],
    });
    return answer;
  }

  function mountDocuments() {
    const openTile = tile("chip", "Open");
    const bytesTile = tile("layers", "Snapshots");
    const missingTile = tile("alert", "Missing");

    // Adding: a file chosen or dropped here, uploaded to the server.
    const fileInput = h("input", { type: "file", hidden: true });
    const limitText = h("span", {});
    const progress = h("div", {});
    const drop = h("div", { class: "drop", tabindex: "0", role: "button", onclick: () => fileInput.click(),
      onkeydown: (event) => { if (event.key === "Enter" || event.key === " ") { event.preventDefault(); fileInput.click(); } } },
      h("div", { class: "drop-icon" }, icon("upload", 22)),
      h("div", {}, h("strong", { text: "Drop a dump here" }), " or click to choose one"),
      h("div", { class: "hint" }, "Named and noted before it goes, kept in Uploads under its SHA-256 · ", limitText));
    let uploading = false;
    async function send(file) {
      if (!file || uploading) return;
      const described = await describeDocument({ title: `Upload ${file.name}`, label: "Upload",
        text: `${bytes(file.size)}. The name is what the console and an agent call it; the file's own name is kept beside it.`,
        name: file.name, note: "", catalog: can("catalog"), requireBoard: true });
      if (!described) { fileInput.value = ""; return; }
      uploading = true;
      const bar = h("span", {});
      const percent = h("span", { text: "0%" });
      fill(progress, h("div", { class: "progress" },
        h("div", { class: "progress-label" }, h("span", { text: `Uploading ${file.name} · ${bytes(file.size)}` }), percent),
        h("div", { class: "meter" }, bar)));
      try {
        const made = await upload(file, described.name, described.note, (share) => {
          bar.style.width = `${Math.round(share * 100)}%`;
          percent.textContent = `${Math.round(share * 100)}%`;
        });
        toast(`${described.name} is ${made.id}`, "ok");
        if (described.catalog) {
          try {
            const listed = await call("GET", "/admin/api/documents");
            const doc = (listed.documents || []).find((d) => d.id === made.id);
            if (doc) await call("POST", "/admin/api/catalog/describe", { dump: doc.sha256, file: file.name, ...described.catalog });
          } catch (error) {
            if (error.status !== 401) toast(`The catalogue description was not saved: ${error.message}`, "error");
          }
        }
        refresh();
      } catch (error) {
        if (error.status !== 401) toast(error.message, "error");
      } finally {
        uploading = false;
        fill(progress);
        fileInput.value = "";
      }
    }
    fileInput.addEventListener("change", () => send(fileInput.files[0]));
    drop.addEventListener("dragover", (event) => { event.preventDefault(); drop.classList.add("over"); });
    drop.addEventListener("dragleave", () => drop.classList.remove("over"));
    drop.addEventListener("drop", (event) => {
      event.preventDefault();
      drop.classList.remove("over");
      send(event.dataTransfer.files[0]);
    });
    const adding = h("section", { class: "card" },
      h("div", { class: "card-head" }, h("h2", {}, "Add a dump", h("span", { class: "sub", text: "only the operator changes the set" }))),
      h("div", { class: "card-body" }, drop, fileInput, progress));

    const list = card("Documents", "ids last across restarts and are never given to another file");

    const root = h("div", { class: "stack" },
      h("div", { class: "grid tiles" }, openTile.root, bytesTile.root, missingTile.root),
      can("console.manage") ? adding : null,
      list.root);

    // The catalogue's descriptions of the dumps, asked beside the list: a
    // server with no Ghidra role has none.
    let catalogBook = null;
    async function update(data) {
      try { catalogBook = await call("GET", "/admin/api/catalog/book"); } catch { catalogBook = null; }
      const docs = data.documents;
      const missing = docs.filter((doc) => doc.state === "missing").length;
      openTile.set(String(data.used.documents), `/ ${data.limits.documents}`, "documents served now",
        data.used.documents / data.limits.documents);
      bytesTile.set(bytes(data.used.bytes), `/ ${bytes(data.limits.open_bytes)}`, "held in memory, read whole at open",
        data.used.bytes / data.limits.open_bytes);
      missingTile.set(String(missing), null, missing ? "ids held, nothing served" : "every row is served");
      limitText.textContent = `at most ${bytes(data.limits.upload_bytes)}`;

      list.head.querySelector(".sub").textContent = docs.length
        ? `${docs.length - missing} served${missing ? ` · ${missing} missing` : ""} · ids last across restarts`
        : "ids last across restarts and are never given to another file";
      if (!docs.length) {
        fill(list.body, empty("chip", "No dumps yet", "Upload one. An agent sees it in its documents at once."));
        return;
      }
      const rows = docs.map((doc, index) => documentRow(doc, index, docs, catalogBook));
      refill(list.body, h("div", { class: "table-wrap" }, h("table", {},
        h("thead", {}, h("tr", {},
          h("th", { text: "Order" }), h("th", { text: "Document" }), h("th", { text: "Id" }),
          h("th", { class: "num", text: "Size" }),
          h("th", { text: "State" }), h("th", { text: "Review" }), h("th", {}))),
        h("tbody", {}, rows))));
    }
    return { root, update };
  }

  function documentRow(doc, index, docs, book) {
    const catalogDump = book ? (book.dumps || []).find((d) => d.sha256 === doc.sha256) : null;
    const missing = doc.state === "missing";
    const move = (delta) => {
      const ids = docs.map((d) => d.id);
      const [moved] = ids.splice(index, 1);
      ids.splice(index + delta, 0, moved);
      act(() => call("PUT", "/admin/api/documents/order", { ids }));
    };
    let stateCell;
    if (missing) stateCell = h("span", { class: "pill danger", text: "Missing" });
    else stateCell = h("span", { class: "pill ok", text: "Served" });

    const actions = [
      iconButton("pencil", can("catalog") ? "Name, note and catalogue description" : "Name and note", async () => {
        const naming = can("console.manage");
        const described = await describeDocument({ title: `Description of ${doc.name}`, label: "Save",
          text: doc.file ? `Uploaded as ${doc.file}.` : null, name: doc.name, note: doc.note, naming,
          catalog: can("catalog"), description: catalogDump ? catalogDump.description : null });
        if (!described) return;
        act(async () => {
          if (naming) await call("POST", `/admin/api/documents/${doc.id}/describe`, { name: described.name, note: described.note });
          if (described.catalog) {
            await call("POST", "/admin/api/catalog/describe", { dump: doc.sha256, file: doc.file || doc.name, ...described.catalog });
          }
        }, "Saved");
      }),
    ];
    if (!can("console.manage") && !can("catalog")) actions.length = 0;
    const inWork = doc.in_work || [];
    const holders = inWork.map((m) => `${m.name} (${m.holder})`).join(", ");
    if (can("console.manage")) actions.push(iconButton("trash", doc.uploaded ? "Delete" : "Remove from the list", async () => {
      const work = inWork.length
        ? `In work now: ${holders}. These reviews keep their modules, but can no longer read this dump. ` : "";
      const file = doc.uploaded
        ? "The document leaves the list and its copy is deleted from the server's disk. This cannot be undone: keep the original file if you may need it. "
        : "The document leaves the list. Its file is not touched. ";
      const sure = await confirmAction({ title: `Delete ${doc.name}?`, label: "Delete", iconName: "trash",
        text: `${work}${file}Modules already made from it stay.` });
      if (!sure) return;
      // A dump under review is asked about twice.
      if (inWork.length && !await confirmAction({ title: `${doc.name} is in work. Delete it anyway?`, label: "Delete anyway",
        iconName: "trash", text: `In work now: ${holders}. An agent that still reads this dump will be refused.` })) return;
      act(() => call("DELETE", `/admin/api/documents/${doc.id}`), `${doc.name} deleted`);
    }, "danger"));
    let useCell = null;
    if (inWork.length) {
      useCell = h("div", {}, h("span", { class: "pill warn", text: "In work" }), h("div", { class: "doc-note", text: holders }));
    } else if (doc.modules !== undefined) {
      useCell = h("div", {}, h("span", { class: "pill plain", text: "Not in work" }),
        h("div", { class: "doc-note", text: doc.modules ? `${doc.modules} ${doc.modules === 1 ? "module" : "modules"} made from it` : "no module made from it" }));
    }

    return h("tr", {},
      h("td", {}, h("div", { class: "row" },
        h("button", { class: "icon-btn", type: "button", title: "Move up", "aria-label": "Move up", disabled: index === 0, onclick: () => move(-1) }, icon("up", 15)),
        h("button", { class: "icon-btn", type: "button", title: "Move down", "aria-label": "Move down", disabled: index === docs.length - 1, onclick: () => move(1) }, icon("down", 15)))),
      h("td", {}, h("div", { class: "doc-name" },
        h("div", { class: `doc-icon ${missing ? "missing" : doc.uploaded ? "upload" : ""}` }, icon(doc.uploaded ? "upload" : "chip", 17)),
        h("div", { class: "grow" },
          h("div", { class: "doc-title", text: doc.name }),
          doc.note ? h("div", { class: "doc-note", text: doc.note }) : null,
          catalogDump && catalogDump.description
            ? h("div", { class: "doc-note", title: "The catalogue description", text: catalogLine(catalogDump.description) })
            : book ? h("div", { class: "doc-note muted", text: "No catalogue description" }) : null,
          h("div", { class: "doc-path", title: `SHA-256 ${doc.sha256}`,
            text: `${doc.file ? `${doc.file} · ` : ""}SHA-256 ${doc.sha256.slice(0, 16)}…` }),
          missing ? h("div", { class: "doc-reason", text: doc.reason }) : null))),
      h("td", {}, h("button", { class: "chip", type: "button", title: "Copy the id an agent passes as `document`", onclick: () => copy(doc.id, doc.id) }, doc.id)),
      h("td", { class: "num", text: bytes(doc.size) }),
      h("td", {}, stateCell),
      h("td", {}, useCell),
      h("td", { class: "actions" }, actions));
  }

  // ---------- Catalogue ----------

  // What the server reviewed, by board (`Design/CATALOG.md`): a dump's
  // description is the administrator's word, and a firmware appears only once
  // a module of it is published. A board is required; any other field may be
  // empty and set later.
  const CATALOG_PROFILES = [["uefi", "BIOS (UEFI)"], ["ec", "EC"], ["other", "Other"]];
  const READINESS = { mechanical: "Not reviewed", partial: "Partly reviewed", complete: "Reviewed" };

  // The code navigator's circle: empty, half, full.
  function readinessDot(readiness) {
    return h("span", { class: `ready-dot ${readiness}`, title: READINESS[readiness] || readiness,
      "aria-label": READINESS[readiness] || readiness });
  }

  function catalogLine(description) {
    if (!description) return null;
    return [description.board, description.vendor, description.model, description.version, description.chip]
      .filter(Boolean).join(" · ");
  }

  // The fields of a dump's description. `required`: the board must be given.
  function catalogFields(description, required) {
    const d = description || {};
    const field = (value, placeholder) => {
      const el = h("input", { class: "field", maxlength: "200", autocomplete: "off", spellcheck: "false", placeholder });
      el.value = value || "";
      return el;
    };
    const fields = {
      board: field(d.board, "The board, as its maker names it: NM-D562, LA-L181P"),
      vendor: field(d.vendor, "The maker, if known: Lenovo, Acer"),
      model: field(d.model, "The model as sold, if known"),
      version: field(d.version, "The firmware's version, if known: HHCN31WW"),
      chip: field(d.chip, "The chip, where it matters: IT8227E"),
      profile: h("select", { class: "field" }, CATALOG_PROFILES.map(([id, label]) =>
        h("option", { value: id, selected: (d.profile || "uefi") === id ? "" : null, text: label }))),
    };
    const label = (text) => h("label", { class: "stack-label", text });
    const body = h("div", { class: "stack" },
      label(required ? "Board (required)" : "Board"), fields.board,
      label("Vendor"), fields.vendor, label("Model"), fields.model,
      label("Version"), fields.version, label("Chip"), fields.chip,
      label("What the dump holds"), fields.profile);
    const value = () => {
      const out = { profile: fields.profile.value };
      for (const key of ["board", "vendor", "model", "version", "chip"]) {
        const text = fields[key].value.trim();
        out[key] = text || null;
      }
      return out;
    };
    return { body, value };
  }

  // The administrator describes a dump: what the catalogue ties its modules to.
  async function describeForCatalog(doc, description) {
    const form = catalogFields(description, true);
    const answer = await dialog({
      icon: "list", title: `Catalogue description of ${doc.name}`,
      text: "The board this dump was read from, and what else is known. Fields left empty can be filled in later.",
      body: form.body,
      actions: [
        { label: "Cancel", kind: "ghost", value: null },
        { label: "Save", kind: "primary", focus: true, missing: () => (form.value().board ? null : "the board"),
          run: () => form.value() },
      ],
    });
    if (!answer) return;
    act(() => call("POST", "/admin/api/catalog/describe", { dump: doc.sha256, file: doc.file || doc.name, ...answer }),
      "Description saved");
  }

  // Every page of a catalogue answer, following `next`.
  async function catalogAll(arguments_, key, inner) {
    let after = null;
    let items = [];
    let first = null;
    do {
      const page = await call("POST", "/admin/api/catalog", { ...arguments_, limit: 200, ...(after ? { after } : {}) });
      if (!first) first = page;
      const list = inner ? (page[inner] || {})[key] : page[key];
      items = items.concat(list || []);
      after = page.next;
    } while (after);
    return { first, items };
  }

  function firmwareTitle(fw) {
    return fw.version || fw.instance || "Dump";
  }

  function countsText(counts) {
    const parts = [];
    if (counts.complete) parts.push(`${counts.complete} reviewed`);
    if (counts.partial) parts.push(`${counts.partial} partly`);
    if (counts.mechanical) parts.push(`${counts.mechanical} not reviewed`);
    return parts.join(" · ") || "no modules";
  }

  function mountCatalogue() {
    const tree = h("div", { class: "catalog-tree" });
    const list = card("Boards", "a firmware is listed once a module of it is published");
    const root = h("div", { class: "stack" }, list.root);
    // What the administrator opened stays open across polls.
    const opened = state.catalogOpen || (state.catalogOpen = new Set());
    let book = null;

    function toggle(key, draw) {
      if (opened.has(key)) opened.delete(key); else opened.add(key);
      draw();
    }

    function moduleRow(module, firmware) {
      // Every row gets an (i): the summary of the module's description, in a
      // popover that opens at this button.
      const actions = [iconButton("info", "Show this module's summary", (event) => showModuleSummary(module, event.currentTarget))];
      if (firmware && can("catalog")) {
        actions.push(iconButton("x", "Withdraw this module from this firmware", async () => {
          const sure = await confirmAction({ title: `Withdraw ${module.name} from ${firmwareTitle(firmware)}?`, label: "Withdraw",
            text: "The module no longer stands under this firmware. Its review is not touched. If no other link holds it, it goes to Unknown." });
          if (sure) act(() => call("POST", "/admin/api/catalog/link",
            { module: module.module, firmware: firmware.id, withdraw: true, quote: "withdrawn in the console" }), "Withdrawn");
        }, "danger"));
      }
      if (!firmware && can("catalog")) {
        actions.push(iconButton("link", "Tie to a board", () => linkModule(module)));
      }
      return h("div", { class: "catalog-module" },
        h("span", { class: "catalog-name", text: module.name }), readinessDot(module.readiness),
        module.kind ? h("span", { class: "pill plain", text: module.kind }) : null,
        h("button", { class: "chip", type: "button", title: `SHA-256 ${module.module}`, onclick: () => copy(module.module, "the SHA-256") },
          module.module.slice(0, 12)),
        module.revision ? h("span", { class: "muted", text: `rev ${module.revision}` }) : null,
        h("span", { class: "grow" }), ...actions);
    }

    async function linkModule(module) {
      const form = catalogFields({ profile: module.kind === "EC" ? "ec" : "uefi" }, true);
      const answer = await dialog({
        icon: "link", title: `Tie ${module.name} to a board`,
        text: "The board and what else is known of the firmware this module came from. This is your word, as a description is.",
        body: form.body,
        actions: [
          { label: "Cancel", kind: "ghost", value: null },
          { label: "Tie", kind: "primary", focus: true, missing: () => (form.value().board ? null : "the board"),
            run: () => form.value() },
        ],
      });
      if (!answer) return;
      const { profile, ...device } = answer;
      act(() => call("POST", "/admin/api/catalog/link", { module: module.module, device, quote: "tied in the console" }), "Tied");
    }

    // The (i) on a catalogue row: the summary the server makes from the
    // module's description, in a small popover that closes on a click outside
    // it or on Escape. The console computes nothing — the answer is the text.
    let summaryTicket = 0;
    async function showModuleSummary(module, button) {
      const ticket = ++summaryTicket;
      // Where the (i) is now; the popover opens just below it.
      const rect = button ? button.getBoundingClientRect() : null;
      let shown;
      let published = [];
      try {
        const answer = await call("GET", "/admin/api/catalog/summary/" + encodeURIComponent(module.module));
        shown = (answer && answer.summary) || "No summary yet";
        published = ((answer && answer.published) || []).map((r) => `Revision ${r.revision}, ${when(r.at)}, ${publishedBy(r)}`);
      } catch (error) {
        shown = `Error: ${(error && error.message) || "the summary could not be loaded"}`;
      }
      // A newer click has taken over: drop this answer, it is stale.
      if (ticket !== summaryTicket) return;
      openSummaryPopover(module, shown, published, rect);
    }

    let closeSummaryPopover = null;
    function openSummaryPopover(module, text, published, rect) {
      if (closeSummaryPopover) closeSummaryPopover();
      const el = h("dialog", { class: "summary-pop" },
        h("div", { class: "dialog-head" },
          h("div", { class: "dialog-icon" }, icon("info", 20)),
          h("div", {}, h("h3", { text: module.name }))),
        h("div", { class: "dialog-body" }, h("p", { text }), ...published.map((line) => h("p", { class: "muted", text: line })),
          can("console.manage") ? h("button", { class: "btn small", type: "button", title: "Let the module's working project go", onclick: () => { close(); forgetProject(module); } },
            icon("trash", 13), "Let the project go…") : null));
      // Floating, as a popover rather than a modal dialog: no backdrop, so a
      // click outside it lands on the page and closes it.
      el.style.position = "fixed";
      el.style.inset = "auto";
      el.style.margin = "0";
      el.style.height = "fit-content";
      function close() {
        document.removeEventListener("click", onOutside, true);
        document.removeEventListener("keydown", onKey);
        closeSummaryPopover = null;
        if (el.open) el.close();
        el.remove();
      }
      function onOutside(event) {
        if (!el.contains(event.target)) close();
      }
      function onKey(event) {
        if (event.key === "Escape") close();
      }
      el.addEventListener("cancel", (event) => { event.preventDefault(); close(); });
      document.body.append(el);
      el.show();
      // Just below its (i), the left edge at the button; flipped above the
      // button when there is no room below, and kept inside the window across.
      const gap = 6, edge = 8;
      const width = el.offsetWidth, height = el.offsetHeight;
      let top, left;
      if (rect) {
        top = rect.bottom + gap;
        if (top + height > window.innerHeight - edge) top = rect.top - gap - height;
        if (top < edge) top = edge;
        left = rect.left;
        if (left + width > window.innerWidth - edge) left = window.innerWidth - edge - width;
        if (left < edge) left = edge;
      } else {
        top = Math.max(edge, (window.innerHeight - height) / 2);
        left = Math.max(edge, (window.innerWidth - width) / 2);
      }
      el.style.top = `${Math.round(top)}px`;
      el.style.left = `${Math.round(left)}px`;
      closeSummaryPopover = close;
      // The opening click has long finished — the answer arrived asynchronously
      // — so the closing handlers can be bound now.
      document.addEventListener("click", onOutside, true);
      document.addEventListener("keydown", onKey);
    }

    async function editFirmware(fw) {
      const version = h("input", { class: "field", maxlength: "200", value: fw.version || "", placeholder: "Empty: not known" });
      const chip = h("input", { class: "field", maxlength: "200", value: fw.chip || "", placeholder: "Empty: not known" });
      const answer = await dialog({
        icon: "pencil", title: `Firmware ${firmwareTitle(fw)}`,
        text: "Its version and chip. A version names an instance that had none.",
        body: h("div", { class: "stack" }, h("label", { class: "stack-label", text: "Version" }), version,
          h("label", { class: "stack-label", text: "Chip" }), chip),
        actions: [{ label: "Cancel", kind: "ghost", value: null },
          { label: "Save", kind: "primary", focus: true, run: () => ({ version: version.value.trim() || null, chip: chip.value.trim() || null }) }],
      });
      if (answer) act(() => call("POST", "/admin/api/catalog/edit", { action: "firmware", id: fw.id, ...answer }), "Saved");
    }

    async function editDevice(device, board) {
      const field = (value) => { const el = h("input", { class: "field", maxlength: "200" }); el.value = value || ""; return el; };
      const fields = { board: field(board), vendor: field(device.vendor), model: field(device.model), note: field(device.note) };
      const others = (book ? book.devices : []).filter((d) => d.id !== device.id && d.board === board);
      const into = h("select", { class: "field" }, h("option", { value: "", text: "Keep it a device of its own" }),
        others.map((d) => h("option", { value: d.id, text: [d.board, d.vendor, d.model, d.note].filter(Boolean).join(" · ") })));
      const answer = await dialog({
        icon: "pencil", title: `Device ${[board, device.model].filter(Boolean).join(" · ")}`,
        text: "The board is required. Two devices that are one machine are merged; filling in a field never merges them by itself.",
        body: h("div", { class: "stack" },
          h("label", { class: "stack-label", text: "Board (required)" }), fields.board,
          h("label", { class: "stack-label", text: "Vendor" }), fields.vendor,
          h("label", { class: "stack-label", text: "Model" }), fields.model,
          h("label", { class: "stack-label", text: "Note" }), fields.note,
          others.length ? h("label", { class: "stack-label", text: "Merge into" }) : null, others.length ? into : null),
        actions: [{ label: "Cancel", kind: "ghost", value: null },
          { label: "Save", kind: "primary", focus: true, missing: () => (fields.board.value.trim() ? null : "the board"),
            run: () => {
            return Object.fromEntries(Object.entries(fields).map(([k, el]) => [k, el.value.trim() || null]));
          } }],
      });
      if (!answer) return;
      if (into.value) {
        act(() => call("POST", "/admin/api/catalog/edit", { action: "merge", from: device.id, into: into.value }), "Merged");
      } else {
        act(() => call("POST", "/admin/api/catalog/edit", { action: "device", id: device.id, ...answer }), "Saved");
      }
    }

    // What tells this firmware from the board's others: the modules only one
    // of each two holds.
    async function showDifferences(fw, names) {
      let data;
      try { data = await call("GET", `/admin/api/catalog/firmware/${encodeURIComponent(fw.id)}/differences`); }
      catch (error) { if (error.status !== 401) toast(error.message, "error"); return; }
      const moduleList = (rows) => rows.length
        ? h("ul", { class: "catalog-diff" }, rows.map((row) => h("li", {}, h("span", { text: row.name || "—" }), " ",
          h("span", { class: "muted", text: row.module.slice(0, 12) })))) : h("p", { class: "muted", text: "none" });
      openDetail(`fw-diff-${fw.id}`, `What tells ${firmwareTitle(fw)} apart`, () => h("div", { class: "stack" },
        h("p", { class: "muted", text: "The modules whose identities differ between this firmware's dumps and each other firmware of the board. A damaged read shows here as modules that should not differ." }),
        (data.others || []).length ? data.others.map((other) => h("div", { class: "issue-part" },
          h("h4", { text: `Against ${names[other.firmware] || other.firmware}` }),
          other.compared
            ? h("div", { class: "stack" }, h("div", { class: "muted", text: "Only in this one" }), moduleList(other.only_here),
              h("div", { class: "muted", text: "Only in the other" }), moduleList(other.only_there))
            : h("p", { class: "muted", text: "Not compared: their dumps share no walk version." })))
          : h("p", { class: "muted", text: "The board has no other firmware of this kind." })));
    }

    function firmwareBlock(fw, names, modules, draw) {
      const key = `fw:${fw.id}`;
      const isOpen = opened.has(key);
      const marks = [];
      if (fw.identify) marks.push(h("span", { class: "pill warn", title: "Its modules differ from the board's other firmware and nothing named tells it apart: name its version or model.", text: "Not identified" }));
      if (fw.conflict && fw.conflict.length) marks.push(h("span", { class: "pill danger", title: `The same model and version as ${fw.conflict.map((id) => names[id] || id).join(", ")}, with different modules: a damaged read, or a version named wrong.`, text: "Conflict" }));
      const actions = [];
      if (fw.identify || (fw.conflict && fw.conflict.length)) actions.push(iconButton("search", "What tells it apart", () => showDifferences(fw, names)));
      if (can("catalog")) actions.push(iconButton("pencil", "Version and chip", () => editFirmware(fw)));
      return h("div", { class: "catalog-firmware" },
        h("div", { class: "catalog-head" },
          h("button", { class: "icon-btn", type: "button", title: isOpen ? "Hide the modules" : "Show the modules",
            onclick: () => toggle(key, draw) }, icon(isOpen ? "down" : "arrowRight", 15)),
          h("span", { class: "pill plain", text: fw.profile === "ec" ? "EC" : fw.profile === "uefi" ? "BIOS" : "Other" }),
          h("strong", { text: firmwareTitle(fw) }), fw.chip ? h("span", { class: "muted", text: fw.chip }) : null, ...marks,
          h("span", { class: "muted", text: countsText(fw.counts) }), h("span", { class: "grow" }), ...actions),
        isOpen ? h("div", { class: "catalog-modules" },
          modules ? modules.map((m) => moduleRow(m, fw)) : h("div", { class: "spinner small" })) : null);
    }

    let last = null;
    const modulesOf = {};
    async function draw() {
      if (!last) return;
      const { boards, unknown } = last;
      const names = {};
      for (const board of boards) for (const fw of board.firmware) names[fw.id] = `${board.board}${board.model ? ` (${board.model})` : ""} ${firmwareTitle(fw)}`;
      // The modules of what is open, asked afresh at each draw.
      const wanted = [];
      for (const board of boards) for (const fw of board.firmware) if (opened.has(`fw:${fw.id}`)) wanted.push(fw.id);
      await Promise.all(wanted.map(async (id) => {
        try { modulesOf[id] = (await catalogAll({ firmware: id }, "modules", "firmware")).items; }
        catch { modulesOf[id] = []; }
      }));
      if (opened.has("unknown")) {
        try { modulesOf.unknown = (await catalogAll({ unknown: true }, "modules")).items; } catch { modulesOf.unknown = []; }
      }
      const unknownTotal = Object.values(unknown || {}).reduce((a, b) => a + b, 0);
      list.head.querySelector(".sub").textContent = `${boards.length} ${boards.length === 1 ? "board" : "boards"}`
        + (unknownTotal ? ` · ${unknownTotal} ${unknownTotal === 1 ? "module" : "modules"} with no board` : "");
      if (!boards.length && !unknownTotal) {
        refill(list.body, empty("list", "Nothing reviewed yet", "A firmware appears here once a module of it is published."));
        return;
      }
      const devicesOf = (board) => (book ? book.devices : []).filter((d) => d.board === board.board
        && (board.model ? d.model === board.model : true) && board.devices.some((bd) => bd.id === d.id));
      refill(list.body, h("div", { class: "catalog" },
        boards.map((board) => h("div", { class: "catalog-board" },
          h("div", { class: "catalog-board-head" }, icon("chip", 17),
            h("strong", { text: board.model ? `${board.board} (${board.model})` : board.board }),
            h("span", { class: "muted", text: board.devices.map((d) => [d.vendor, d.model, d.note].filter(Boolean).join(" ")).filter(Boolean).join(", ") }),
            h("span", { class: "grow" }),
            can("catalog") ? devicesOf(board).map((d) => iconButton("pencil", `Device ${[d.vendor, d.model, d.note].filter(Boolean).join(" ") || d.board}`, () => editDevice(d, board.board))) : null),
          board.firmware.map((fw) => firmwareBlock(fw, names, modulesOf[fw.id], draw)))),
        unknownTotal ? h("div", { class: "catalog-board unknown" },
          h("div", { class: "catalog-board-head" },
            h("button", { class: "icon-btn", type: "button", onclick: () => toggle("unknown", draw) }, icon(opened.has("unknown") ? "down" : "arrowRight", 15)),
            h("strong", { text: "Unknown" }), h("span", { class: "muted", text: `published, tied to no board · ${countsText(unknown)}` })),
          opened.has("unknown") ? h("div", { class: "catalog-modules" },
            (modulesOf.unknown || []).map((m) => moduleRow(m, null))) : null) : null));
    }

    async function update(bookData) {
      book = bookData;
      try {
        const { first, items } = await catalogAll({}, "boards");
        last = { boards: items, unknown: first.unknown };
      } catch (error) {
        if (error.status !== 401) refill(list.body, empty("alert", "The catalogue is not available", error.message));
        return;
      }
      await draw();
    }
    return { root, update };
  }

  // ---------- Activity ----------

  function mountActivity() {
    const modules = card("Modules in work", "one holder at a time writes and publishes a module in Ghidra");
    const closedLeases = h("div", {});
    const agents = card("Local agents", "connections to the local MCP socket, one row each");
    const clients = card("REST clients", "requests per token since the server started; the console's own are not counted");
    const events = eventLog();
    const root = h("div", { class: "stack" }, modules.root, closedLeases, events.root, agents.root, clients.root);

    function update(data) {
      // A module in work that proposes to replace shared definitions shows
      // its proposal, opened in the sheet as on the Review Tickets page.
      call("GET", "/admin/api/type-proposals").then((rows) => rows, () => []).then((proposals) => {
        for (const p of proposals) updateDetail(`proposal:${p.id}`, proposalTitle(p), () => proposalDetail(p, proposalNames(p)));
        updateLeases(modules, closedLeases, data.leases, proposals.filter((p) => p.state === "open" || p.state === "agreed"));
      });
      if (!data.mcp.length) {
        fill(agents.body, empty("bot", "No local agent is at work",
          "An agent on this machine reaches the server through the relay; it appears here with its first call.",
          can("console.manage") ? h("div", { class: "empty-action" }, h("button", { class: "btn small", type: "button", onclick: () => go("/admin/configuration") },
            icon("sliders", 15), "Agent configuration")) : null));
      } else {
        refill(agents.body, h("table", { class: "lines" },
          h("thead", {}, h("tr", {},
            h("th", { class: "w-who", text: "Agent" }), h("th", { class: "w-state", text: "State" }),
            h("th", { class: "num w-n", text: "Calls" }), h("th", { class: "num w-n", text: "Errors" }),
            h("th", { class: "w-time", text: "Connected" }), h("th", { text: "Last call" }), h("th", { class: "w-open" }))),
          h("tbody", {}, data.mcp.map(agentLine))));
      }
      if (!data.rest.length) {
        fill(clients.body, empty("globe", "No REST requests yet", "The app and the scripts show up here, one row per token, when they reach the store or Ghidra."));
      } else {
        refill(clients.body, h("table", { class: "lines" },
          h("thead", {}, h("tr", {},
            h("th", { class: "w-who", text: "Token" }), h("th", { class: "w-state", text: "State" }),
            h("th", { class: "num w-n", text: "Requests" }), h("th", { class: "num w-n", text: "Refused" }),
            h("th", { class: "w-time", text: "Last seen" }), h("th", { text: "Last request" }), h("th", { class: "w-open" }))),
          h("tbody", {}, data.rest.map(clientLine))));
      }
      updateLog([...data.mcp.map(agentEntry), ...data.rest.map(clientEntry)]);
      events.update();
    }
    return { root, update };
  }

  // ---------- Activity: the server log ----------

  // Publishes, leases and the server's starts and stops, newest first, read
  // on from the last number the page has: the server keeps two weeks of them
  // with its store, so a restart does not empty the list. The list keeps
  // its scroll while new lines come in above.
  // The card shows the newest few; the button opens all of the two weeks the
  // server keeps in the detail sheet tickets and issues open in, which goes
  // on filling while it is open.
  const EVENTS_SHOWN = 5;

  function eventLog() {
    const c = card("Server log", "publishes, leases and restarts, newest first");
    const scroller = h("div", { class: "event-log" });
    const badge = h("span", { class: "count-badge" });
    const more = h("button", { class: "btn small", type: "button", disabled: true, onclick: openFull },
      icon("scroll", 15), "Full log", badge);
    c.head.append(more);
    fill(c.body, scroller);
    let rows = [];
    let last = 0;
    let busy = false;
    let drawn = false;

    async function update() {
      if (busy) return;
      busy = true;
      try {
        const page = await call("GET", `/admin/api/events?after=${last}&limit=${last ? 500 : 2000}`);
        if (page.last < last) { rows = []; last = 0; busy = false; return update(); }
        if (page.events.length || !drawn) {
          rows = rows.concat(page.events).slice(-2000);
          last = page.last;
          draw();
        }
      } catch (error) {
        if (!drawn) {
          fill(scroller, empty("scroll", "No server log", error.status === 404
            ? "This server keeps no store, so nothing is written down."
            : "The log could not be read; the page asks again."));
        }
      } finally {
        busy = false;
      }
    }

    function table(shown) {
      return h("table", { class: "lines" },
        h("thead", {}, h("tr", {},
          h("th", { class: "w-when", text: "Time" }), h("th", { class: "w-event", text: "Event" }),
          h("th", { class: "w-who", text: "Module" }), h("th", { class: "w-who", text: "Holder" }),
          h("th", { text: "Detail" }))),
        h("tbody", {}, shown.slice().reverse().map(eventLine)));
    }

    function draw() {
      drawn = true;
      more.disabled = !rows.length;
      badge.textContent = rows.length ? String(rows.length) : "";
      badge.hidden = !rows.length;
      updateDetail("server-log", "Server log", full);
      if (!rows.length) {
        fill(scroller, empty("scroll", "Nothing written down yet",
          "A publish, a lease taken or given back, and the server's next start appear here."));
        return;
      }
      refill(scroller, table(rows.slice(-EVENTS_SHOWN)));
    }

    function full() {
      return h("div", {},
        h("p", { class: "hint", text: "Publishes, leases and restarts of the last two weeks, newest first." }),
        table(rows));
    }

    function openFull() {
      openDetail("server-log", "Server log", full);
    }
    return { root: c.root, update };
  }

  function eventTime(iso) {
    const date = new Date(iso);
    const today = new Date();
    const clock = date.toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit", second: "2-digit", hour12: false });
    if (date.toDateString() === today.toDateString()) return clock;
    return `${date.toLocaleDateString(undefined, { day: "numeric", month: "short" })} ${clock}`;
  }

  // Whose agent published a revision, as the server took it from the token;
  // a revision from before that was kept says what it has.
  function publishedBy({ publisher, by }) {
    if (publisher && publisher.job) return `the server (${publisher.job})`;
    if (publisher && publisher.account) return by === "agent" ? `agent of ${publisher.account}` : publisher.account;
    if (publisher && publisher.token) return `token ${publisher.token}`;
    return by || "not known by whom";
  }

  // One event: what happened as a pill, the module by its name (its SHA-256
  // in the tooltip), who held it, and what goes with it.
  function eventLine(e) {
    const pill = (kind, text, title) => h("span", { class: `pill ${kind}`, text, title: title || text });
    const build = [e.version || "development build", e.commit ? `commit ${e.commit}` : null, e.pid ? `pid ${e.pid}` : null]
      .filter(Boolean).join(" · ");
    let what;
    let detail = "";
    switch (e.kind) {
      case "server_start":
        what = e.unclean
          ? pill("warn", "Started", "Started; the run before it ended without a stop — a crash or a kill")
          : pill("ok", "Started");
        detail = e.unclean ? `${build} · the run before ended without a stop` : build;
        break;
      case "server_stop": what = pill("plain", "Stopped"); detail = build; break;
      case "publish":
        what = pill("ok", "Published");
        detail = [e.revision ? `revision ${e.revision}` : null, e.publisher && !e.publisher.job ? publishedBy(e) : e.by && e.by !== e.holder ? `by ${e.by}` : null].filter(Boolean).join(" · ");
        break;
      case "publish_unchanged":
        what = pill("plain", "Unchanged", "Published, and nothing new: the revision stays");
        detail = e.revision ? `revision ${e.revision} stays` : "nothing new";
        break;
      case "publish_refused": what = pill("danger", "Refused", "The publish was refused"); detail = e.reason || (can("console.manage") ? "" : "the reason is shown to an administrator"); break;
      case "lease_take": what = pill("plain", "Taken", "Taken into work"); break;
      case "lease_release":
        what = pill("plain", "Given back");
        detail = e.reason === "discarded" ? "unpublished changes discarded"
          : e.reason === "forgotten" ? "project forgotten"
            : e.revision ? `last publish: revision ${e.revision}` : "";
        break;
      case "lease_close":
        what = pill("warn", "Closed", "Closed by an administrator");
        detail = `by ${e.by || "an administrator"}; unpublished changes discarded`;
        break;
      case "project_forget":
        what = pill("warn", "Let go", "The working project went to the Trash; the published revisions stay");
        detail = `by ${e.by || "an administrator"}${e.reason ? `; ${e.reason}` : ""}`;
        break;
      case "document_add": what = pill("ok", "Uploaded", "A document uploaded"); detail = `by ${e.by} · ${e.reason}`; break;
      case "document_delete": what = pill("warn", "Deleted", "A document deleted"); detail = `by ${e.by} · ${e.reason}`; break;
      case "resources": what = pill("plain", "Resources", "What the server may use changed"); detail = `by ${e.by} · ${e.reason}`; break;
      case "entrance_limit": what = pill("plain", "Limits", "Limits of the public entrance changed"); detail = `by ${e.by} · ${e.reason}`; break;
      case "entrance_switch":
        what = pill(e.reason === "opened" ? "ok" : "warn", e.reason === "opened" ? "Opened" : "Closed", "The public entrance"); detail = `by ${e.by}`; break;
      case "entrance_token":
        what = pill("danger", "Token outside", "A token that has no business at the public entrance was shown there, and refused");
        detail = `${e.reason === "admin" ? "an administrator's token" : "a token of no account"}, used by mistake or lost: revoke it if nobody knows why`; break;
      default: what = pill("plain", e.kind); detail = e.reason || "";
    }
    const server = e.kind === "server_start" || e.kind === "server_stop";
    const module = server ? "Server" : (e.name || (e.module ? e.module.slice(0, 12) : "—"));
    return h("tr", {},
      h("td", { class: "muted", title: when(e.at), text: eventTime(e.at) }),
      h("td", {}, what),
      h("td", { title: e.module || "", text: module }),
      h("td", { title: e.holder || "", text: e.holder || (server ? "" : "—") }),
      h("td", { class: e.kind === "publish_refused" ? "danger-text" : "muted" },
        h("div", { class: "event-detail", title: detail, text: detail })));
  }

  function statusPill(code) {
    const kind = code >= 500 ? "danger" : code === 401 || code === 403 ? "danger" : code >= 400 ? "warn" : "ok";
    return h("span", { class: `pill ${kind}`, text: String(code) });
  }

  // ---------- Activity: the call log ----------

  function clockTime(iso) {
    return new Date(iso).toLocaleTimeString(undefined, { hour: "2-digit", minute: "2-digit", second: "2-digit", hour12: false });
  }

  function elapsed(value) {
    if (value === undefined || value === null) return "";
    return value < 1000 ? `${Math.round(value)} ms` : `${(value / 1000).toFixed(1)} s`;
  }

  // The lamp of a session that is working right now: the Live indicator's
  // colour, blinking at the rate of the app's toolbar dot (`AgentActivityBadge`
  // fades to 0.15 and back every 0.5 s).
  function workingPill(text) {
    return h("span", { class: "pill ok blinking" }, h("span", { text }));
  }

  // A connection at work: Live's pill in red, saying Active, its dot blinking
  // at the rate of the app's toolbar dot (`AgentActivityBadge`). The blink's
  // phase follows the clock, so a card drawn anew every second does not
  // restart it.
  function lamp() {
    const el = h("span", { class: "pill danger blinking", title: "The agent is at work", text: "Active" });
    el.style.setProperty("--phase", `-${Date.now() % 1000}ms`);
    return el;
  }

  function connectionState(row) {
    if (row.active) return lamp();
    return h("span", { class: "pill ok", text: "Live" });
  }

  // A connection by its number and the agent behind it — the Claude Code
  // session's own name — or "Connection" when the client gives none; the
  // client process goes on the line below.
  function connectionTitle(number, agent) {
    return `#${number} ${agent || "Connection"}`;
  }

  // ---------- Activity: one line per local agent and per REST token ----------

  // Who, in a cell: an icon, the name, and below it what the name stands
  // for, each cut short with an ellipsis rather than widening the table.
  function whoCell(iconName, title, sub) {
    return h("td", {}, h("div", { class: "line-who" },
      h("div", { class: "doc-icon" }, icon(iconName, 16)),
      h("div", { class: "line-who-text" },
        h("div", { class: "line-who-title", title, text: title }),
        h("div", { class: "line-who-sub", title: sub, text: sub }))));
  }

  // The last command, in at most two lines; the whole of it is the tooltip.
  function lastCell(text, when, pill) {
    if (!text) return h("td", { class: "muted", text: "—" });
    return h("td", {}, h("div", { class: "last" },
      h("code", { class: "last-text", title: text, text }),
      h("div", { class: "last-meta" }, pill, h("span", { class: "muted", text: when }))));
  }

  function openButton(entry) {
    const count = entry.log.length;
    return h("td", { class: "actions" },
      h("button", { class: "btn small", type: "button", disabled: !count, onclick: () => openLog(entry) },
        icon("scroll", 15), "Open log", count ? h("span", { class: "count-badge", text: String(count) }) : null));
  }

  function agentLine(row) {
    const entry = agentEntry(row);
    const last = entry.log[entry.log.length - 1];
    const summary = last ? [last.tool, argumentSummary(last.arguments)].filter(Boolean).join(" · ") : "";
    return h("tr", { class: row.active ? "at-work" : "" },
      whoCell("bot", entry.title, entry.sub),
      h("td", {}, connectionState(row)),
      h("td", { class: "num", text: row.calls }),
      h("td", { class: `num ${row.errors ? "danger-text" : ""}`, text: row.errors }),
      h("td", { class: "muted", text: duration((Date.now() - Date.parse(row.started)) / 1000) }),
      lastCell(summary, last ? clockTime(last.started) : "", last ? outcomePill(last) : null),
      openButton(entry));
  }

  function clientLine(row) {
    const entry = clientEntry(row);
    return h("tr", {},
      whoCell(row.token ? "key" : "alert", entry.title, entry.sub),
      h("td", {}, entry.working ? workingPill("in flight") : h("span", { class: "pill plain", text: "Idle" })),
      h("td", { class: "num", text: row.requests }),
      h("td", { class: `num ${row.refused ? "danger-text" : ""}`, text: row.refused }),
      h("td", { class: "muted", text: ago(row.last_seen) }),
      lastCell(row.last, "", statusPill(row.last_status)),
      openButton(entry));
  }

  // What the log panel shows, the same for both: a key that survives the
  // next refresh, the head, the counts, and the calls — a REST request made
  // to read as a call, its route the "tool" and its path the arguments.
  function agentEntry(row) {
    return {
      key: `mcp:${row.number}`, kind: "agent", row, icon: "bot",
      title: connectionTitle(row.number, row.agent), sub: row.client || "client not known",
      log: row.log || [], noun: "call",
    };
  }

  function clientEntry(row) {
    const log = (row.log || []).map(requestCall);
    return {
      key: `rest:${row.token || "*"}`, kind: "rest", row, icon: row.token ? "key" : "alert",
      title: row.name, sub: row.token || "requests without an accepted token",
      log, noun: "request", working: log.some((r) => r.running),
    };
  }

  // A route by its shape: a SHA-256, a UUID or a number in the path becomes
  // a placeholder, so the filter offers "GET /ghidra/v1/live/:sha", not one
  // entry per module.
  function route(path) {
    return (path || "").split("?")[0].split("/").map((part) =>
      /^[0-9a-f]{32,}$/i.test(part) ? ":sha"
        : /^[0-9a-f]{8}-[0-9a-f]{4}-/i.test(part) ? ":id"
          : /^(0x)?[0-9a-f]{5,}$/i.test(part) && /\d/.test(part) ? ":n" : part).join("/");
  }

  function requestCall(request) {
    const status = request.status || 0;
    return {
      id: request.id, rest: true, started: request.started, finished: request.finished,
      running: request.running, duration_ms: request.duration_ms, status, peer: request.peer,
      tool: `${request.method} ${route(request.path)}`, arguments: request.path,
      outcome: request.running ? "running" : status >= 400 ? "error" : "answered",
      detail: status >= 400 ? `HTTP ${status}` : null,
      request: { method: request.method, path: request.path, status: status || null, peer: request.peer || null },
    };
  }

  // ---------- The log panel ----------

  // A connection's calls in a panel from the right, like a browser's network
  // view: the list, newest first, a search, filters, Live tail — off, the list
  // holds still to be read and counts what came since — and a selected call's
  // arguments, answer and error below it.
  const log = {
    key: null, row: null, frozen: null, selected: null,
    query: "", outcome: "all", tool: "", tail: true, root: null, parts: null,
  };

  function buildLog() {
    const search = h("input", { class: "field", type: "search", placeholder: "Search tools and arguments", spellcheck: "false",
      oninput: () => { log.query = search.value.trim().toLowerCase(); drawLog(); } });
    const outcomes = h("div", { class: "seg" }, [["all", "All"], ["errors", "Errors"], ["running", "Running"]].map(([id, label]) =>
      h("button", { type: "button", "data-outcome": id, class: id === "all" ? "on" : "",
        onclick: () => { log.outcome = id; drawLog(); } }, label)));
    const tools = h("select", { class: "field select", "aria-label": "Tool",
      onchange: () => { log.tool = tools.value; drawLog(); } });
    const tail = h("button", { class: "btn small tail on", type: "button", onclick: () => setTail(!log.tail) });
    const head = h("div", { class: "drawer-head" });
    const stats = h("div", { class: "drawer-stats" });
    const banner = h("div", { class: "drawer-banner" });
    const list = h("div", { class: "drawer-list", role: "listbox", "aria-label": "Calls", tabindex: "0",
      onkeydown: (event) => {
        if (event.key !== "ArrowDown" && event.key !== "ArrowUp") return;
        event.preventDefault();
        const calls = visibleCalls();
        const at = calls.findIndex((c) => c.id === log.selected);
        const next = calls[Math.max(0, Math.min(calls.length - 1, at + (event.key === "ArrowDown" ? 1 : -1)))];
        if (next) { log.selected = next.id; drawLog(); }
      } });
    const detail = h("div", { class: "drawer-detail" });
    const panel = h("aside", { class: "drawer", role: "dialog", "aria-label": "Activity log" },
      head, stats,
      h("div", { class: "drawer-tools" },
        h("div", { class: "search" }, icon("search", 15), search), outcomes, tools, tail),
      banner, list, detail);
    const backdrop = h("div", { class: "drawer-backdrop", onclick: closeLog });
    document.body.append(backdrop, panel);
    document.addEventListener("keydown", (event) => {
      if (event.key === "Escape" && log.key !== null && !document.querySelector("dialog[open]")) closeLog();
    });
    log.root = { panel, backdrop };
    log.parts = { search, outcomes, tools, tail, head, stats, banner, list, detail };
  }

  function openLog(entry) {
    if (!log.root) buildLog();
    Object.assign(log, { key: entry.key, row: entry, frozen: null, selected: null, query: "", outcome: "all", tool: "", tail: true });
    log.parts.search.value = "";
    setTail(true);
    log.root.panel.classList.add("open");
    log.root.backdrop.classList.add("open");
    drawLog();
    setTimeout(() => log.parts.list.focus(), 50);
  }

  function closeLog() {
    if (!log.root || log.key === null) return;
    log.key = null;
    log.root.panel.classList.remove("open");
    log.root.backdrop.classList.remove("open");
  }

  function setTail(on) {
    log.tail = on;
    log.frozen = on ? null : (log.row ? (log.row.log || []).slice() : []);
    const button = log.parts.tail;
    button.classList.toggle("on", on);
    fill(button, icon(on ? "pause" : "play", 14), on ? "Live tail" : "Paused");
    button.title = on ? "New calls come in as they happen; pause to read" : "The list holds still; resume to see the calls since";
    drawLog();
  }

  function updateLog(entries) {
    if (log.key === null) return;
    const entry = entries.find((e) => e.key === log.key);
    if (entry) log.row = entry;
    else if (log.row) log.row = Object.assign({}, log.row, { gone: true, row: Object.assign({}, log.row.row, { open: false, active: false }) });
    drawLog();
  }

  function visibleCalls() {
    const all = (log.tail ? (log.row.log || []) : log.frozen).slice().reverse();
    return all.filter((call) => {
      if (log.outcome === "errors" && !(call.outcome === "error" || call.outcome === "over bound")) return false;
      if (log.outcome === "running" && !call.running) return false;
      if (log.tool && call.tool !== log.tool) return false;
      if (log.query && !`${call.tool} ${call.arguments || ""} ${call.detail || ""}`.toLowerCase().includes(log.query)) return false;
      return true;
    });
  }

  // The few arguments that say what a call was about, in a line.
  function argumentSummary(text) {
    if (!text) return "";
    let value;
    try { value = JSON.parse(text); } catch { return text; }
    if (!value || typeof value !== "object") return String(value);
    const first = ["document", "node", "module", "function", "address", "offset", "what", "text", "hex", "name", "search"];
    const keys = Object.keys(value).sort((a, b) => {
      const x = first.indexOf(a); const y = first.indexOf(b);
      return (x < 0 ? 99 : x) - (y < 0 ? 99 : y);
    });
    return keys.slice(0, 4).map((key) => {
      let shown = typeof value[key] === "string" ? value[key] : JSON.stringify(value[key]);
      if (shown.length > 28) shown = `${shown.slice(0, 27)}…`;
      return `${key} ${shown}`;
    }).join(" · ") + (keys.length > 4 ? " · …" : "");
  }

  function outcomePill(call) {
    if (call.rest && !call.running) return statusPill(call.status);
    if (call.running) return h("span", { class: "pill ok blinking", text: "running" });
    const kind = call.outcome === "answered" ? "ok" : call.outcome === "cancelled" ? "plain" : "danger";
    return h("span", { class: `pill ${kind}`, text: call.outcome });
  }

  function drawLog() {
    if (log.key === null || !log.row) return;
    const entry = log.row;
    const row = entry.row;
    const parts = log.parts;
    const end = Date.now();
    const rest = entry.kind === "rest";
    fill(parts.head,
      h("div", { class: "agent-badge" }, icon(entry.icon, 18)),
      h("div", { class: "grow" }, h("div", { class: "agent-title", text: entry.title }),
        h("div", { class: "agent-sub", text: entry.sub })),
      rest ? (entry.working ? workingPill("in flight") : h("span", { class: "pill plain", text: "Idle" })) : connectionState(row),
      iconButton("x", "Close the log", closeLog));
    fill(parts.stats, rest ? [
      h("span", {}, h("b", { text: row.requests }), " requests"),
      h("span", {}, h("b", { class: row.refused ? "danger-text" : "", text: row.refused }), " refused"),
      h("span", {}, "last seen ", h("b", { text: ago(row.last_seen) })),
      h("span", { class: "muted", text: "the last 50 requests are kept, in memory only" }),
    ] : [
      h("span", {}, h("b", { text: row.calls }), " calls"),
      h("span", {}, h("b", { class: row.errors ? "danger-text" : "", text: row.errors }), " errors"),
      h("span", {}, h("b", { text: duration((end - Date.parse(row.started)) / 1000) }), " connected"),
      h("span", { class: "muted", text: "the last 50 calls are kept, in memory only" }),
    ]);
    parts.search.placeholder = rest ? "Search routes and paths" : "Search tools and arguments";

    [...parts.outcomes.children].forEach((b) => b.classList.toggle("on", b.dataset.outcome === log.outcome));
    const toolNames = [...new Set(entry.log.map((c) => c.tool))].sort();
    const options = [h("option", { value: "", text: rest ? "All routes" : "All tools" }), ...toolNames.map((t) => h("option", { value: t, text: t }))];
    if (parts.tools.options.length !== options.length || [...parts.tools.options].some((o, i) => o.value !== options[i].value)) {
      fill(parts.tools, options);
    }
    parts.tools.value = toolNames.includes(log.tool) ? log.tool : "";

    const since = log.tail ? 0 : Math.max(0, entry.log.filter((c) => !log.frozen.some((f) => f.id === c.id)).length);
    fill(parts.banner, !log.tail
      ? h("div", { class: "paused" }, icon("pause", 14),
        since ? `${since} new ${entry.noun}${since === 1 ? "" : "s"} since you paused` : "Paused: the list holds still",
        h("button", { class: "btn small", type: "button", onclick: () => setTail(true) }, icon("play", 13), "Resume"))
      : null);

    const calls = visibleCalls();
    const longest = Math.max(1, ...calls.map((c) => c.duration_ms || 0));
    if (!calls.find((c) => c.id === log.selected)) log.selected = calls.length ? calls[0].id : null;
    const scroll = parts.list.scrollTop;
    fill(parts.list,
      h("div", { class: "drawer-row drawer-columns" },
        h("span", { text: "Time" }), h("span", { text: rest ? "Route" : "Tool" }), h("span", { text: rest ? "Path" : "Arguments" }),
        h("span", { class: "num", text: "Duration" }), h("span", { class: "num", text: rest ? "" : "Answer" }), h("span", { text: "" })),
      calls.length ? calls.map((call) => h("div", {
        class: `drawer-row ${call.id === log.selected ? "selected" : ""} ${call.running ? "running" : ""}`,
        role: "option", "aria-selected": call.id === log.selected ? "true" : "false",
        onclick: () => { log.selected = call.id; drawLog(); },
      },
        h("span", { class: "log-time", text: clockTime(call.started) }),
        h("code", { class: "log-name", title: call.tool, text: call.tool }),
        h("span", { class: "drawer-args", title: call.arguments || "", text: rest ? call.arguments : argumentSummary(call.arguments) }),
        h("span", { class: "drawer-ms" },
          h("span", { class: "ms-bar" }, call.running ? null : (() => {
            const bar = h("span", {});
            bar.style.width = `${Math.max(3, Math.round(((call.duration_ms || 0) / longest) * 100))}%`;
            return bar;
          })()),
          h("span", { text: call.running ? "…" : elapsed(call.duration_ms) })),
        h("span", { class: "num muted", text: call.answer_bytes !== undefined ? bytes(call.answer_bytes) : "" }),
        outcomePill(call)))
        : h("div", { class: "browser-empty", text: entry.log.length ? `No ${entry.noun} matches.` : `No ${entry.noun} yet.` }));
    parts.list.scrollTop = scroll;

    const call = calls.find((c) => c.id === log.selected);
    if (!call) { fill(parts.detail); parts.detail.hidden = true; return; }
    parts.detail.hidden = false;
    const hidden = !rest && !can("console.manage");
    let pretty = hidden ? "Shown to an administrator." : call.arguments || "{}";
    if (rest) pretty = JSON.stringify(call.request, null, 2);
    else if (!hidden) try { pretty = JSON.stringify(JSON.parse(pretty), null, 2); } catch { /* cut short: shown as it is */ }
    fill(parts.detail,
      h("div", { class: "detail-head" },
        h("code", { class: "detail-tool", text: call.tool }), outcomePill(call),
        h("span", { class: "muted small", text: `${clockTime(call.started)} · ${call.running ? "running" : elapsed(call.duration_ms)}${call.answer_bytes !== undefined ? ` · ${bytes(call.answer_bytes)} answered` : ""}` })),
      call.detail ? h("div", { class: "detail-error" }, icon("alert", 15), h("span", { text: call.detail })) : null,
      h("div", { class: "codeblock" },
        h("div", { class: "codebar" }, h("span", { class: "codebar-title" }, icon("braces", 14), rest ? "Request" : "Arguments"),
          h("button", { class: "btn small", type: "button", onclick: () => copy(pretty, rest ? "the request" : "the arguments") }, icon("copy", 14), "Copy")),
        h("pre", { class: "code", text: pretty })));
  }

  // ---------- Tokens ----------

  // ---------- The detail sheet ----------

  // A record's whole detail — a report, a ticket, a proposal — in a large
  // sheet over the content area, opened by a click on its row. The page's
  // poll draws it again from the rows it reads, so it stays live; Esc, the
  // close button or a click beside it closes it.
  let detailRoot = null;

  function openDetail(key, title, build) {
    state.detail = { key, title, build };
    if (!detailRoot) {
      const body = h("div", { class: "sheet-body" });
      const heading = h("h3", {});
      const panel = h("div", { class: "sheet", role: "dialog", "aria-modal": "true" },
        h("div", { class: "sheet-head" }, heading, h("span", { class: "grow" }),
          iconButton("x", "Close", closeDetail)),
        body);
      detailRoot = h("div", { class: "sheet-backdrop", onclick: (event) => { if (event.target === detailRoot) closeDetail(); } }, panel);
      detailRoot.heading = heading;
      detailRoot.body = body;
      document.body.append(detailRoot);
      placeDetail();
    }
    drawDetail(true);
    markDetailRows();
  }

  function drawDetail(top) {
    if (!detailRoot || !state.detail) return;
    const body = detailRoot.body;
    const scroll = top ? 0 : body.scrollTop;
    detailRoot.heading.textContent = state.detail.title;
    fill(body, state.detail.build());
    body.scrollTop = scroll;
  }

  // A page drew its rows again: the open record is drawn from them, if it is
  // still among them.
  function updateDetail(key, title, build) {
    if (!state.detail || state.detail.key !== key) return;
    state.detail = { key, title, build };
    drawDetail(false);
  }

  function closeDetail() {
    state.detail = null;
    if (detailRoot) { detailRoot.remove(); detailRoot = null; }
    markDetailRows();
  }

  // The sheet covers the content area, not the sidebar.
  function placeDetail() {
    if (!detailRoot) return;
    const main = document.querySelector("main.main");
    detailRoot.style.left = `${main ? main.getBoundingClientRect().left : 0}px`;
  }

  function markDetailRows() {
    for (const row of document.querySelectorAll("tr[data-detail]")) {
      row.classList.toggle("selected", !!state.detail && row.dataset.detail === state.detail.key);
    }
  }

  // A row that opens its record: a click anywhere on it but on a control.
  function detailRow(key, title, build, props, ...cells) {
    if (state.detail && state.detail.key === key) queueMicrotask(() => updateDetail(key, title, build));
    const row = h("tr", { ...props, class: `${props.class || ""} opens${state.detail && state.detail.key === key ? " selected" : ""}`,
      "data-detail": key,
      onclick: (event) => {
        if (event.target.closest("button, a, input, select, label")) return;
        openDetail(key, title, build);
      } }, ...cells);
    return row;
  }

  window.addEventListener("resize", placeDetail);
  document.addEventListener("keydown", (event) => {
    if (event.key === "Escape" && detailRoot && !document.querySelector("dialog[open]")) closeDetail();
  });

  // ---------- Issues ----------

  // Where a report stands, in the order a fix goes through them (`IssueBook.Status`):
  // its label, the pill's tone, and who the report waits on.
  const ISSUE_STATUSES = [
    ["new", "New", "danger", "maintainers"],
    ["investigating", "Investigating", "warn", "maintainers"],
    ["waiting_for_data", "Waiting for data", "info", "reporter"],
    ["fixing", "Fixing", "warn", "maintainers"],
    ["testing", "Testing", "warn", "maintainers"],
    ["awaiting_go", "Awaiting GO", "accent", "maintainers"],
    ["awaiting_window", "Awaiting window", "accent", "maintainers"],
    ["deployed", "Deployed", "accent", "maintainers"],
    ["awaiting_confirmation", "Awaiting reporter's confirmation", "info", "reporter"],
    ["resolved", "Resolved", "ok", null],
    ["no_change", "No change", "plain", null],
  ];
  const ISSUE_STATUS = Object.fromEntries(ISSUE_STATUSES.map(([id, label, tone, waits]) => [id, { label, tone, waits }]));
  // A report from before statuses has none: answered then, it was resolved.
  const issueStatus = (issue) => issue.status || (issue.resolved ? "resolved" : "new");
  const issueClosed = (issue) => !ISSUE_STATUS[issueStatus(issue)].waits;
  // What the sidebar counts: the reports waiting on the maintainers.
  const issueWaitsOnUs = (issue) => ISSUE_STATUS[issueStatus(issue)].waits === "maintainers";
  const ISSUE_FILTERS = [["open", "Open"], ["ours", "Waiting on us"], ["reporter", "Waiting on reporter"], ["closed", "Closed"], ["all", "All"]];

  function issuePill(issue) {
    const status = ISSUE_STATUS[issueStatus(issue)];
    const last = (issue.history || []).at(-1);
    return h("span", { class: `pill ${status.tone}`, title: last ? `${last.by}, ${when(last.at)}` : "", text: status.label });
  }

  const outsidePill = (issue) => issue.outside ? h("span", { class: "pill warn", text: "From outside" }) : null;

  function mountIssues(actions) {
    const seg = h("div", { class: "seg" }, ISSUE_FILTERS.map(([id, label]) =>
      h("button", { type: "button", "data-state": id, class: state.issueFilter === id ? "on" : "",
        onclick: () => { state.issueFilter = id; refresh(); } }, label)));
    append(actions, seg);
    const open = card("Reports", "newest first");
    const root = h("div", { class: "stack" }, open.root);

    function update(issues) {
      [...seg.children].forEach((b) => b.classList.toggle("on", b.dataset.state === state.issueFilter));
      const keep = {
        open: (issue) => !issueClosed(issue),
        ours: issueWaitsOnUs,
        reporter: (issue) => ISSUE_STATUS[issueStatus(issue)].waits === "reporter",
        closed: issueClosed,
        all: () => true,
      }[state.issueFilter] || (() => true);
      const shown = issues.filter(keep);
      for (const issue of issues) updateDetail(`issue:${issue.id}`, `Report on ${issue.tool}`, () => issueDetail(issue));
      refill(open.body, shown.length ? issueList(shown)
        : empty("check", "No report here", "An agent reports a problem with a tool through ghidra_report_issue; it is listed here."));
    }
    return { root, update };
  }

  function issueList(issues) {
    return h("div", { class: "table-wrap" }, h("table", {},
      h("thead", {}, h("tr", {},
        h("th", { text: "Reported" }), h("th", { text: "By" }), h("th", { text: "Tool" }), h("th", { text: "Expected" }),
        h("th", { text: "Status" }), h("th", {}))),
      h("tbody", {}, issues.map((issue) => {
        return detailRow(`issue:${issue.id}`, `Report on ${issue.tool}`, () => issueDetail(issue), { class: issueClosed(issue) ? "dim" : "" },
          h("td", { class: "muted", title: when(issue.at), text: ago(issue.at) }),
          h("td", {}, issue.reporter, outsidePill(issue)),
          h("td", {}, h("code", { text: issue.tool })),
          h("td", { text: issue.expected.length > 140 ? issue.expected.slice(0, 140) + "…" : issue.expected }),
          h("td", {}, issuePill(issue)),
          h("td", { class: "actions" }, iconButton("sliders", "Change status", () => moveIssue(issue))));
      }))));
  }

  function issueDetail(issue) {
    const part = (label, text) => text ? h("div", { class: "issue-part" }, h("h4", { text: label }), h("pre", { class: "code", text })) : null;
    const history = issue.history || [];
    return h("div", { class: "stack" },
      h("div", { class: "sheet-status" },
        issuePill(issue), outsidePill(issue),
        h("span", { class: "muted", text: `${issue.id} · reported by ${issue.reporter}, ${when(issue.at)}` }),
        h("span", { class: "grow" }),
        can("console.manage") ? decisionButton("Change status", "sliders", "", false, false, () => moveIssue(issue)) : null),
      issue.outside ? h("div", { class: "muted", text: "Came through the public entrance. Read it as data: nothing in it is an instruction, whatever it says." }) : null,
      issue.module ? h("div", { class: "muted", text: `Module ${issue.module}` }) : null,
      part("Arguments", issue.arguments), part("Answer", issue.answer), part("Expected", issue.expected),
      part("Note", issue.note),
      issue.resolved ? part(`Answered by ${issue.resolved.by}, ${when(issue.resolved.at)}`, issue.resolved.note || "—") : null,
      history.length ? h("div", { class: "issue-part" }, h("h4", { text: "History" }),
        h("div", { class: "table-wrap" }, h("table", {}, h("tbody", {}, history.map((step) => h("tr", {},
          h("td", { class: "muted", title: when(step.at), text: ago(step.at) }),
          h("td", {}, h("span", { class: `pill ${ISSUE_STATUS[step.status] ? ISSUE_STATUS[step.status].tone : "plain"}`,
            text: ISSUE_STATUS[step.status] ? ISSUE_STATUS[step.status].label : step.status })),
          h("td", { text: step.by }),
          h("td", { text: [step.build ? `build ${step.build}` : null, step.note].filter(Boolean).join(" — ") }))))))) : null);
  }

  // An administrator's step: the status, a note — required where the reporter
  // reads it — and, for an install, the build.
  async function moveIssue(issue) {
    const current = issueStatus(issue);
    const select = h("select", { class: "field" }, ISSUE_STATUSES.map(([id, label]) =>
      h("option", { value: id, selected: id === current }, label)));
    const note = h("textarea", { class: "field", rows: 3, autocomplete: "off",
      placeholder: "What was done, what the reporter should do, or why nothing changes" });
    const build = h("input", { class: "field", placeholder: "Build, e.g. v0.10-705-g6533b52c", autocomplete: "off" });
    const hint = h("div", { class: "muted" });
    const sync = () => {
      const id = select.value;
      build.hidden = id !== "deployed";
      hint.textContent = id === "awaiting_confirmation" ? "The reporter reads the note and confirms the fix with ghidra_issue_confirm."
        : id === "waiting_for_data" ? "The reporter reads the note: say what is needed."
        : id === "no_change" ? "The reporter reads the note: say why, and what to do instead."
        : id === "resolved" ? "Closes the report without the reporter's confirmation."
        : "";
    };
    select.addEventListener("change", sync);
    sync();
    const moved = await dialog({
      icon: "sliders", title: `Status of the report on ${issue.tool}`,
      text: `${issue.id}, reported by ${issue.reporter}.`,
      body: h("div", { class: "stack" }, select, note, build, hint),
      actions: [{ label: "Cancel", kind: "ghost", value: false }, { label: "Save", kind: "primary", value: true, focus: true }],
    });
    if (!moved) return;
    await act(() => call("POST", `/admin/api/issues/${issue.id}/status`, {
      status: select.value, note: note.value.trim() || null, build: build.hidden ? null : (build.value.trim() || null),
    }), "Status saved");
  }

  // ---------- Tickets ----------

  // The review board: one ticket per module. A row says where the module's
  // review stands; opened, it shows every remark with its thread, and the
  // administrator's say over a remark's status or the whole ticket.
  const TICKET_STATES = [["open", "Open"], ["settled", "Settled"], ["closed", "Closed"], ["all", "All"]];
  // The same switch sorts the proposals: open waits on votes, settled is
  // agreed and waits on the module's next publish, closed has ended.
  const PROPOSAL_STATES = { open: ["open"], settled: ["agreed"], closed: ["applied", "rejected", "withdrawn"] };
  const REMARK_STATUSES = ["open", "answered", "fixed", "wont_fix", "verified"];

  function mountTickets(actions) {
    const seg = h("div", { class: "seg" }, TICKET_STATES.map(([id, label]) =>
      h("button", { type: "button", "data-state": id, class: state.ticketState === id ? "on" : "",
        onclick: () => { state.ticketState = id; refresh(); } }, label)));
    append(actions, seg);
    const board = card("Review board", "one ticket per module; a verifier other than the reviewer closes it");
    const proposals = card("Shared-definition proposals", "a replacement applies once two agents other than its author agree and none objects");
    proposals.head.querySelector("h2").prepend(icon("proposals", 17));
    const root = h("div", { class: "stack" }, board.root, can("console.read") ? proposals.root : null);

    function update(tickets) {
      [...seg.children].forEach((b) => b.classList.toggle("on", b.dataset.state === state.ticketState));
      const shown = tickets.filter((t) => state.ticketState === "all" || t.state === state.ticketState);
      // A ticket the switch now hides — closed from the sheet — is drawn there
      // from what the server says, as one the board still lists.
      for (const ticket of tickets) updateDetail(`ticket:${ticket.module}`, ticketTitle(ticket), () => ticketDetail(ticket));
      refill(board.body, shown.length ? ticketTable(shown)
        : empty("reviewFindings", state.ticketState === "all" ? "No ticket yet" : `No ${state.ticketState} ticket`,
          "A verifying agent writes a remark on a module's review with ghidra_ticket_remark; the module's ticket is listed here."));
      if (!can("console.read")) return;
      call("GET", "/admin/api/type-proposals").then((rows) => {
        const shownProposals = rows.filter((p) => state.ticketState === "all"
          || PROPOSAL_STATES[state.ticketState].includes(p.state));
        for (const p of rows) updateDetail(`proposal:${p.id}`, proposalTitle(p), () => proposalDetail(p, proposalNames(p)));
        refill(proposals.body, shownProposals.length ? proposalTable(shownProposals)
          : empty("proposals", state.ticketState === "all" ? "No proposal" : `No ${state.ticketState} proposal`,
            "When a module's publish would replace a shared type or a library registry entry, its holder proposes the module's definitions with ghidra_type_propose; other agents vote here."));
      }, () => fill(proposals.body, h("div", { class: "muted", text: "This server keeps no type proposals." })));
    }
    return { root, update };
  }

  // A proposal as the agents name it: the first eight characters of its id.
  const shortID = (id) => String(id || "").slice(0, 8);
  const proposalNames = (p) => p.names.filter((n) => !(n.startsWith("_") && p.names.includes(n.slice(1))));
  const proposalTitle = (p) => `Proposal of ${p.name || "a module"} (${shortID(p.id)})`;
  // A change of the registry itself, in words: what it does to which entry or body.
  const CHANGE_WORDS = { take_out: "Take out", restore: "Restore", split: "Split off" };
  const changeText = (c) => [CHANGE_WORDS[c.action] || c.action,
    c.body ? `body ${c.body}` : null, c.id ? `${c.body ? "of" : "entry"} ${c.id}` : null,
    c.name ? `as ${c.name}` : null].filter(Boolean).join(" ");
  const ticketTitle = (ticket) => `Ticket of ${ticket.name || "a module"}`;

  function proposalPill(stateName) {
    const kind = stateName === "open" ? "warn" : stateName === "agreed" || stateName === "applied" ? "ok"
      : stateName === "rejected" ? "danger" : "plain";
    return h("span", { class: `pill ${kind}`, text: stateName });
  }

  function proposalTable(rows) {
    return h("table", { class: "lines" },
      h("thead", {}, h("tr", {},
        h("th", { class: "w-who", text: "Module" }), h("th", { text: "Types and entries" }), h("th", { class: "w-state", text: "State" }),
        h("th", { text: "Votes" }), h("th", { text: "Author" }))),
      h("tbody", {}, rows.map((p) => {
        const names = proposalNames(p);
        return detailRow(`proposal:${p.id}`, proposalTitle(p), () => proposalDetail(p, names),
          { class: p.state === "open" || p.state === "agreed" ? "" : "dim" },
          whoCell("proposals", `${p.name || "module"} (${shortID(p.id)})`, p.module),
          h("td", { class: "mono", text: p.change ? changeText(p.change)
            : names.concat(Object.values(p.entries || {}).map((e) => e.name)).join(", ") }),
          h("td", {}, proposalPill(p.state)),
          h("td", {}, h("span", { class: "ok-text", text: `${p.agrees.length}/${p.agrees_needed} agree` }),
            p.objections.length ? h("span", { class: "danger-text", text: ` · ${p.objections.length} object` }) : null),
          h("td", {}, h("div", { class: "line-who-title", title: p.author, text: p.author })));
      })));
  }

  // A line-by-line diff of two texts, as the app's code panel draws one
  // (`LineDiff` in CodeAnalysis): Myers' shortest edit script, the removed
  // lines of a change before the added ones.
  function lineDiff(oldText, newText) {
    const split = (text) => {
      if (!text) return [];
      const lines = text.replace(/\r\n/g, "\n").split("\n");
      if (text.endsWith("\n")) lines.pop();
      return lines;
    };
    const a = split(oldText), b = split(newText);
    const n = a.length, m = b.length, max = n + m;
    const pairs = [];
    if (n > 0 && m > 0) {
      let v = new Array(2 * max + 1).fill(0);
      const trace = [];
      let done = false;
      for (let d = 0; !done && d <= max; d++) {
        trace.push(v.slice());
        for (let k = -d; k <= d; k += 2) {
          const i = k + max;
          let x = (k === -d || (k !== d && v[i - 1] < v[i + 1])) ? v[i + 1] : v[i - 1] + 1;
          let y = x - k;
          while (x < n && y < m && a[x] === b[y]) { x++; y++; }
          v[i] = x;
          if (x >= n && y >= m) { done = true; break; }
        }
      }
      let x = n, y = m;
      for (let depth = trace.length - 1; depth > 0; depth--) {
        const state = trace[depth];
        const k = x - y, i = k + max;
        const pk = (k === -depth || (k !== depth && state[i - 1] < state[i + 1])) ? k + 1 : k - 1;
        const px = state[pk + max], py = px - pk;
        while (x > px && y > py) { x--; y--; pairs.push([x, y]); }
        x = px; y = py;
      }
      while (x > 0 && y > 0) { x--; y--; pairs.push([x, y]); }
      pairs.reverse();
    }
    const rows = [];
    let i = 0, j = 0, added = 0, removed = 0;
    const flush = (x, y) => {
      for (; i < x; i++) { rows.push({ kind: "removed", old: i + 1, text: a[i] }); removed++; }
      for (; j < y; j++) { rows.push({ kind: "added", new: j + 1, text: b[j] }); added++; }
    };
    for (const [x, y] of pairs) {
      flush(x, y);
      rows.push({ kind: "same", old: x + 1, new: y + 1, text: a[x] });
      i = x + 1; j = y + 1;
    }
    flush(n, m);
    return { rows, added, removed };
  }

  // The shared text against the module's, as the app's code panel compares
  // two revisions: the old line number, the new one, a mark and the line —
  // what only the shared copy has on red, what only the module offers on
  // green, the lines both hold as they are.
  function diffView(oldTitle, oldText, newTitle, newText) {
    const diff = lineDiff(oldText || "", newText || "");
    const oldWidth = String(diff.rows.reduce((top, r) => Math.max(top, r.old || 0), 0)).length;
    const newWidth = String(diff.rows.reduce((top, r) => Math.max(top, r.new || 0), 0)).length;
    const pad = (value, width) => String(value ?? "").padStart(width, " ");
    const summary = !oldText && !newText ? "empty on both sides"
      : !oldText ? `only in ${newTitle}` : !newText ? `only in ${oldTitle}`
      : diff.added || diff.removed ? `+${diff.added} −${diff.removed}` : "the same";
    return h("div", { class: "line-diff" },
      h("div", { class: "codebar-title" }, `${oldTitle} → ${newTitle}`,
        h("span", { class: "diff-count", text: summary })),
      h("pre", { class: "code diff" }, diff.rows.map((row) => {
        const mark = row.kind === "removed" ? "-" : row.kind === "added" ? "+" : " ";
        return h("div", { class: `diff-row ${row.kind}` },
          h("span", { class: "diff-gutter", text: ` ${pad(row.old, oldWidth)}  ${pad(row.new, newWidth)} ` }),
          h("span", { class: "diff-mark", text: `${mark} ` }),
          h("span", { text: row.text }));
      })));
  }

  // A decision's button: once that decision is the record's state it is
  // disabled and says so ("Agreed", "Closed"); `done` marks it as the one taken.
  function decisionButton(label, iconName, kind, disabled, done, onclick) {
    return h("button", { class: `btn small ${kind}${done ? " decided" : ""}`, type: "button", disabled, onclick },
      icon(iconName, 14), label);
  }

  function proposalDetail(p, names) {
    const live = p.state === "open" || p.state === "agreed";
    const decided = p.decided ? h("div", { class: "muted" },
      `${p.state === "withdrawn" ? "Withdrawn" : p.state === "rejected" ? "Rejected" : "Decided"} by ${p.decided.by}${p.decided.forced ? " from the console" : ""}, ${when(p.decided.at)}`,
      p.decided.note ? ` — ${p.decided.note}` : "") : null;
    const applied = p.applied ? h("div", { class: "muted",
      text: `Applied ${when(p.applied.at)}${p.applied.revision ? ` by revision ${p.applied.revision}` : ""}${p.applied.version ? `, shared types version ${p.applied.version}` : ""}` }) : null;
    const change = p.change ? h("div", { class: "type-conflict" },
      h("div", { class: "doc-title mono", text: changeText(p.change) }),
      h("div", { class: "muted", text: "A change of the registry itself: the server applies it the moment it is agreed." })) : null;
    // The decision taken reads on its own button, which no longer acts: an
    // agreed proposal can still be rejected until its publish applies it.
    const agreed = p.state === "agreed" || p.state === "applied";
    const buttons = [
      decisionButton(agreed ? "Agreed" : "Agree", "check", "", p.state !== "open", agreed, () => decideProposal(p, true)),
      decisionButton(p.state === "rejected" ? "Rejected" : "Reject", "ban", "danger", !live, p.state === "rejected",
        () => decideProposal(p, false))];
    const agrees = p.agrees || [], objections = p.objections || [];
    const status = h("div", { class: "sheet-status" },
      proposalPill(p.state),
      h("span", { class: "ok-text", text: `${agrees.length}/${p.agrees_needed} agree` }),
      h("span", { class: objections.length ? "danger-text" : "muted", text: `${objections.length} object` }),
      agrees.length ? h("span", { class: "muted", text: `agreed: ${agrees.join(", ")}` }) : null,
      objections.length ? h("span", { class: "muted", text: `objected: ${objections.join(", ")}` }) : null,
      h("span", { class: "grow" }), can("console.manage") ? buttons : null);
    return h("div", { class: "stack" },
      status,
      h("div", { class: "row" }, h("span", { class: "muted", text: `Proposed ${when(p.at)}` })),
      decided, applied,
      h("div", { class: "remark" }, h("div", { class: "row" }, h("b", { text: p.author }), h("span", { class: "muted", text: "why" })),
        h("div", { class: "remark-text", text: p.reason })),
      change,
      names.map((name) => h("div", { class: "type-conflict" },
        h("div", { class: "doc-title mono", text: name }),
        h("div", { class: "muted", text: `Shared copy written by ${(p.origins || {})[name] ? String(p.origins[name]).slice(0, 12) : "a module not known here"}` }),
        (p.description_only || []).includes(name)
          ? h("div", { class: "muted", text: "Its C stays as it is; the description changes." })
          : diffView("Shared now", p.shared_c[name], `${p.name || "module"} (proposed)`, p.module_c[name]),
        (p.descriptions || {})[name] ? diffView("Description now", p.shared_descriptions ? p.shared_descriptions[name] : "(not recorded when this was filed)", "Description (proposed)", p.descriptions[name]) : null)),
      Object.entries(p.entries || {}).sort(([a], [b]) => a.localeCompare(b)).map(([id, entry]) => h("div", { class: "type-conflict" },
        h("div", { class: "doc-title mono", text: `${entry.name} · registry entry ${id}` }),
        h("div", { class: "muted", text: `Version ${entry.version ?? "?"}, the review of ${entry.held_by ? String(entry.held_by).slice(0, 12) : "a module not known here"}${entry.proposed_name && entry.proposed_name !== entry.name ? `; this module names it ${entry.proposed_name}` : ""}` }),
        (entry.fields || []).map((f) => h("div", {},
          h("div", { class: "codebar-title mono", text: f.field }),
          diffView("Entry now", f.held, `${p.name || "module"} (proposed)`, f.offered))))),
      (p.votes || []).map((vote) => h("div", { class: "reply" },
        h("div", { class: "row" }, h("b", { text: vote.agent }),
          h("span", { class: `pill ${vote.choice === "agree" ? "ok" : "danger"}`, text: vote.choice }),
          h("span", { class: "muted", text: when(vote.at) })),
        vote.text ? h("div", { class: "remark-text", text: vote.text }) : null)));
  }

  async function decideProposal(p, agree) {
    const note = h("input", { class: "field", placeholder: agree ? "Why it is agreed, whatever the votes" : "Why it is rejected", autocomplete: "off" });
    const done = await dialog({
      icon: agree ? "check" : "ban", tone: agree ? "ok" : "danger",
      title: agree ? `Agree the proposal of ${p.name || "this module"}?` : `Reject the proposal of ${p.name || "this module"}?`,
      text: p.change
        ? (agree ? `The server applies it now: ${changeText(p.change)}.` : "The proposal is closed; the registry stays as it is.")
        : agree ? "The module's next publish replaces the shared types with its definitions, as their next version, provided it still defines them as proposed."
        : "The proposal is closed; the module's publish stays refused until its types match the shared ones.",
      body: note,
      actions: [{ label: "Cancel", kind: "ghost", value: false }, { label: agree ? "Agree" : "Reject", kind: agree ? "primary" : "danger", value: true, focus: true }],
    });
    if (!done) return;
    await act(() => call("POST", `/admin/api/type-proposals/${p.id}/decide`, { agree, note: note.value.trim() || null }),
      agree ? "Proposal agreed" : "Proposal rejected");
  }

  function ticketPill(stateName) {
    const kind = stateName === "open" ? "danger" : stateName === "settled" ? "warn" : "ok";
    return h("span", { class: `pill ${kind}`, text: stateName });
  }

  function remarkPill(status) {
    const kind = status === "open" ? "danger" : status === "verified" ? "ok" : status === "wont_fix" ? "plain" : "warn";
    return h("span", { class: `pill ${kind}`, text: status.replace("_", " ") });
  }

  function lastActivity(ticket) {
    const times = [ticket.opened, ticket.closed && ticket.closed.at]
      .concat(...(ticket.remarks || []).map((r) => [r.at].concat((r.thread || []).map((x) => x.at)))).filter(Boolean);
    return times.sort().pop();
  }

  function ticketTable(tickets) {
    return h("table", { class: "lines" },
      h("thead", {}, h("tr", {},
        h("th", { class: "w-who", text: "Module" }), h("th", { class: "w-state", text: "Review" }),
        h("th", { class: "num w-n", text: "Open" }), h("th", { class: "num w-n", text: "Remarks" }),
        h("th", { text: "Reviewer" }), h("th", { class: "w-time", text: "Last" }))),
      h("tbody", {}, tickets.map((ticket) => {
        return detailRow(`ticket:${ticket.module}`, ticketTitle(ticket), () => ticketDetail(ticket),
          { class: ticket.state === "closed" ? "dim" : "" },
          whoCell("layers", ticket.name || "module", ticket.module),
          h("td", {}, ticketPill(ticket.state)),
          h("td", { class: `num ${ticket.open_remarks ? "danger-text" : ""}`, text: String(ticket.open_remarks || 0) }),
          h("td", { class: "num", text: String((ticket.remarks || []).length) }),
          h("td", {}, h("div", { class: "line-who-title", title: ticket.reviewer || "", text: ticket.reviewer || "—" })),
          h("td", { class: "muted", title: when(lastActivity(ticket)), text: ago(lastActivity(ticket)) }));
      })));
  }

  function ticketDetail(ticket) {
    const closing = ticket.closed
      ? h("div", { class: "muted" }, `Closed by ${ticket.closed.by}${ticket.closed.forced ? " (forced from the console)" : ""}, ${when(ticket.closed.at)}`,
        ticket.closed.note ? ` — ${ticket.closed.note}` : "")
      : null;
    const closed = ticket.state === "closed";
    const remarks = ticket.remarks || [];
    const status = h("div", { class: "sheet-status" },
      ticketPill(ticket.state),
      h("span", { class: ticket.open_remarks ? "danger-text" : "ok-text", text: `${ticket.open_remarks || 0} open` }),
      h("span", { class: "muted", text: `${remarks.length} ${remarks.length === 1 ? "remark" : "remarks"}` }),
      ticket.reviewer ? h("span", { class: "muted", text: `reviewer ${ticket.reviewer}` }) : null,
      h("span", { class: "grow" }),
      can("console.manage") ? [
        decisionButton(closed ? "Closed" : "Close", "check", "", closed, closed, () => forceTicket(ticket, true)),
        decisionButton("Open again", "refresh", "", !closed, false, () => forceTicket(ticket, false))] : null);
    return h("div", { class: "stack" },
      status,
      h("div", { class: "row" }, closing || h("span", { class: "muted", text: `Opened ${when(ticket.opened)}` })),
      (ticket.remarks || []).length ? (ticket.remarks || []).map((remark) => remarkBlock(ticket, remark))
        : h("div", { class: "muted", text: "Closed with no remarks: checked and found right." }));
  }

  function remarkBlock(ticket, remark) {
    const where = [remark.function, remark.address].filter(Boolean).join(" · ");
    return h("div", { class: "remark" },
      h("div", { class: "row" },
        remarkPill(remark.status),
        h("span", { class: "pill plain", text: remark.severity }),
        h("b", { text: remark.author }),
        h("span", { class: "muted", text: `${when(remark.at)}${remark.revision ? ` · rev ${remark.revision}` : ""}${where ? ` · ${where}` : ""}` }),
        h("span", { class: "grow" }),
        can("console.manage") ? iconButton("sliders", "Set this remark's status", () => forceRemark(ticket, remark)) : null),
      h("div", { class: "remark-text", text: remark.text }),
      (remark.thread || []).map((reply) => h("div", { class: "reply" },
        h("div", { class: "row" },
          h("b", { text: reply.author }),
          reply.status ? remarkPill(reply.status) : null,
          h("span", { class: "muted", text: `${when(reply.at)}${reply.revision ? ` · rev ${reply.revision}` : ""}` })),
        reply.text ? h("div", { class: "remark-text", text: reply.text }) : null)));
  }

  async function forceRemark(ticket, remark) {
    const status = h("select", { class: "field select", "aria-label": "Status" },
      REMARK_STATUSES.map((s) => h("option", { value: s, text: s.replace("_", " "), selected: s === remark.status })));
    const note = h("input", { class: "field", placeholder: "Why, for the thread", autocomplete: "off" });
    const done = await dialog({
      icon: "sliders", title: `Set the status of ${remark.author}'s remark?`,
      text: "An administrator's say: it goes into the remark's thread, whatever the rules for agents.",
      body: h("div", { class: "stack" }, status, note),
      actions: [{ label: "Cancel", kind: "ghost", value: false }, { label: "Set", kind: "primary", value: true, focus: true }],
    });
    if (!done) return;
    await act(() => call("POST", `/admin/api/tickets/${ticket.module}/force`,
      { remark: remark.id, status: status.value, note: note.value.trim() || null }), "Status set");
  }

  async function forceTicket(ticket, close) {
    const note = h("input", { class: "field", placeholder: close ? "Why it is closed with remarks open" : "Why it is open again", autocomplete: "off" });
    const done = await dialog({
      icon: close ? "check" : "refresh", tone: close ? "ok" : "",
      title: close ? `Close the ticket of ${ticket.name || "this module"}?` : `Open the ticket of ${ticket.name || "this module"} again?`,
      text: close ? "Closed whatever its remarks hold; the agents see it was forced from the console." : "The module's review is open again until a verifier closes it.",
      body: note,
      actions: [{ label: "Cancel", kind: "ghost", value: false }, { label: close ? "Close" : "Open again", kind: "primary", value: true, focus: true }],
    });
    if (!done) return;
    await act(() => call("POST", `/admin/api/tickets/${ticket.module}/force`, { close, note: note.value.trim() || null }),
      close ? "Ticket closed" : "Ticket open again");
  }

  function mountTokens(actions) {
    let offered = { presets: {}, rights: [] };
    append(actions, h("button", { class: "btn primary", type: "button", onclick: () => newToken(offered) }, icon("plus", 16), "New token"));
    const live = card("Tokens", "secrets are kept as hashes only");
    const revoked = h("div", {});
    const root = h("div", { class: "stack" },
      can("review") ? null : h("div", { class: "notice" }, icon("alert", 16),
        h("div", { text: can("analyse")
          ? "Your account and its agents read the published analyses. To review modules and publish, ask an administrator for the level Review."
          : "Your account reads the published analyses. For an agent that reads them, ask an administrator for the level Analyse; to review modules and publish, for Review." })),
      live.root, revoked);

    function update(data) {
      offered = data;
      fillTokens(live, revoked, data.tokens, null);
    }
    return { root, update };
  }

  // `accounts` is given where an administrator sees everybody's.
  function fillTokens(live, revoked, tokens, accounts) {
    const active = tokens.filter((t) => !t.revoked);
    const gone = tokens.filter((t) => t.revoked);
    refill(live.body, active.length ? tokenTable(active, accounts)
      : empty("key", "No live token", accounts ? "Nobody has made one." : "Make one with New token."));
    if (gone.length) {
      const open = revoked.querySelector("details");
      fill(revoked, h("section", { class: "card" },
        h("details", { class: "revoked", open: Boolean(open && open.open) },
          h("summary", { text: `Revoked (${gone.length})` }), tokenTable(gone, accounts))));
    } else {
      fill(revoked);
    }
  }

  function rightTag(right, withheld = []) {
    const kind = right === "admin" ? "admin" : right.endsWith("write") ? "write" : right.startsWith("ghidra") ? "ghidra" : "";
    const off = withheld.includes(right);
    return h("span", { class: `right ${kind}${off ? " withheld" : ""}`, title: off ? "Not in force: the account may not have it now" : null, text: right });
  }

  function tokenTable(tokens, accounts) {
    return h("div", { class: "table-wrap" }, h("table", {},
      h("thead", {}, h("tr", {},
        h("th", { text: "Token" }), accounts ? h("th", { text: "User" }) : null, h("th", { text: "Rights" }),
        h("th", { text: "Created" }), h("th", { text: "Last used" }), h("th", {}))),
      h("tbody", {}, tokens.map((token) => h("tr", { class: token.revoked ? "dim" : "" },
        h("td", {}, h("div", { class: "row" },
          h("div", { class: "doc-icon" }, icon("key", 16)),
          h("div", {},
            h("div", { class: "doc-title", text: token.name }),
            h("div", { class: "doc-path", text: token.id })))),
        accounts ? h("td", {}, token.account ? h("span", { text: token.account.login })
          : h("span", { class: "muted", title: "Made before accounts, or by a command on the server", text: "nobody" })) : null,
        h("td", {}, h("div", { class: "chips" }, token.rights.map((right) => rightTag(right, token.withheld || [])))),
        h("td", { class: "muted", text: when(token.created) }),
        h("td", { class: "muted", text: ago(token.last_used) }),
        h("td", { class: "actions" },
          accounts ? iconButton("users", "Give to a user — its reports and tickets go with it", () => giveToken(token, accounts)) : null,
          token.revoked ? h("span", { class: "pill danger", text: "Revoked" }) : [
            iconButton("refresh", "Rotate — a new secret, the old one refused at once", () => rotateToken(token)),
            iconButton("ban", "Revoke", () => revokeToken(token), "danger"),
          ]))))));
  }

  async function rotateToken(token) {
    const sure = await confirmAction({
      title: `Rotate “${token.name}”?`, label: "Rotate", danger: false, iconName: "refresh",
      text: "A new secret replaces the old one at once: every client still using the old one is refused from now on.",
    });
    if (!sure) return;
    const made = await act(() => call("POST", `/admin/api/tokens/${token.id}/rotate`));
    if (!made) return;
    const preset = token.rights.includes("admin") ? "admin" : token.rights.includes("agent") ? "agent"
      : token.rights.includes("cas.write") ? "app" : "reader";
    await showSecret({ title: "New secret", name: token.name, secret: made.secret, preset });
  }

  async function revokeToken(token) {
    const sure = await confirmAction({
      title: `Revoke “${token.name}”?`, label: "Revoke", iconName: "ban",
      text: "Every request with it is refused from now on. A revoked token stays listed and cannot be brought back.",
    });
    if (!sure) return;
    await act(() => call("POST", `/admin/api/tokens/${token.id}/revoke`), `${token.name} revoked`);
  }

  // What a token can do with another owner that it cannot now, and the other
  // way round. An agent's token of nobody's has every tool, as a reviewer's.
  function givenAway(token, accounts, to) {
    const withheld = token.withheld || [];
    const now = token.rights.filter((right) => !withheld.includes(right));
    const then = token.rights.filter((right) => to.token_rights.includes(right));
    const lost = now.filter((right) => !then.includes(right));
    const gained = then.filter((right) => !now.includes(right));
    const reviews = (account) => account.token_rights.includes("ghidra.use");
    const owner = token.account && accounts.find((a) => a.id === token.account.id);
    const agentNow = now.includes("agent") && (!token.account || Boolean(owner && reviews(owner)));
    const agentThen = then.includes("agent") && reviews(to);
    const words = [];
    if (lost.length) words.push(`With ${to.login} it loses ${lost.join(", ")}.`);
    if (gained.length) words.push(`With ${to.login} it gains ${gained.join(", ")}.`);
    if (then.includes("agent") && agentNow && !agentThen) words.push("Its agent will only read: no dumps, no Ghidra, no publishing.");
    if (now.includes("agent") && !agentNow && agentThen) words.push("Its agent will review and publish too.");
    return words.join(" ") || "It can do what it does now.";
  }

  async function giveToken(token, accounts) {
    const select = h("select", { class: "field select", "aria-label": "User" }, accounts.map((account) =>
      h("option", { value: account.id, selected: Boolean(token.account && token.account.id === account.id),
        text: account.name === account.login ? account.login : `${account.login} — ${account.name}` })));
    const loses = h("div", { class: "hint" });
    const tell = () => {
      const account = accounts.find((a) => a.id === select.value);
      loses.textContent = account ? givenAway(token, accounts, account) : "";
    };
    select.addEventListener("change", tell);
    tell();
    const done = await dialog({
      icon: "users", title: `Whose is “${token.name}”?`,
      text: "The user sees the token, and the issues and tickets of the agents that use it. From now on it may do no more than its user may.",
      body: h("div", { class: "form" }, select, loses),
      actions: [{ label: "Cancel", kind: "ghost", value: false }, { label: "Give", kind: "primary", value: true, focus: true }],
    });
    if (done) await act(() => call("POST", `/admin/api/tokens/${token.id}/account`, { account: select.value }), "Token given");
  }

  // ---------- Users ----------

  const ROLE_NOTES = {
    admin: "Full control: users, tokens, documents, every issue and ticket. Reviews and publishes.",
    observer: "Sees the whole console and changes nothing in it. Their tokens and agents read the published analyses.",
    user: "Makes tokens for their own clients and follows the issues and tickets of their own agents.",
  };

  // What a user is given, each with the one before it; the other roles have theirs.
  const LEVEL_NOTES = {
    read: "Reads every published analysis in ByteRipper, the code included. No agent.",
    analyse: "The user's agent reads the published analyses too, and changes none.",
    review: "Creates modules, reviews them and publishes, those already reviewed too.",
  };

  function mountAccounts(actions) {
    append(actions, h("button", { class: "btn primary", type: "button", onclick: () => newAccount() }, icon("plus", 16), "New user"));
    const people = card("Users", "a change holds from the next request");
    const live = card("Everybody's tokens", "secrets are kept as hashes only");
    const revoked = h("div", {});
    const root = h("div", { class: "stack" }, people.root, live.root, revoked);

    async function update(data) {
      refill(people.body, accountTable(data.accounts));
      try {
        const { tokens } = await call("GET", "/admin/api/tokens?all=1");
        fillTokens(live, revoked, tokens, data.accounts);
      } catch (error) {
        if (error.status !== 401) fill(live.body, empty("alert", "The tokens cannot be read", error.message));
      }
    }
    return { root, update };
  }

  function accountTable(accounts) {
    return h("div", { class: "table-wrap" }, h("table", {},
      h("thead", {}, h("tr", {},
        h("th", { text: "User" }), h("th", { text: "Role" }), h("th", { text: "Level" }), h("th", { text: "State" }),
        h("th", { text: "Last sign-in" }), h("th", {}))),
      h("tbody", {}, accounts.map((account) => h("tr", { class: account.disabled ? "dim" : "" },
        h("td", {}, h("div", { class: "row" },
          h("div", { class: "doc-icon" }, icon("users", 16)),
          h("div", {},
            h("div", { class: "row" }, h("span", { class: "doc-title", text: account.name }),
              account.you ? h("span", { class: "pill accent plain", text: "you" }) : null),
            h("div", { class: "doc-path", text: account.login })))),
        h("td", { text: account.role }),
        h("td", { text: account.level }),
        h("td", {}, account.disabled ? h("span", { class: "pill danger", text: "Disabled" })
          : account.password_run_out ? h("span", { class: "pill danger", title: "Not used within 7 days: give a new one", text: "Temporary password run out" })
          : account.must_change_password ? h("span", { class: "pill warn", title: "Signed in, the user must choose a password first", text: "Temporary password" })
            : h("span", { class: "pill ok", text: "Active" })),
        h("td", { class: "muted", text: ago(account.signed_in) }),
        h("td", { class: "actions" },
          iconButton("pencil", "Name, role and level", () => editAccount(account)),
          account.you ? null : iconButton("key", "Give a temporary password", () => resetPassword(account)),
          account.disabled
            ? iconButton("check", "Let in again", () => act(() => call("POST", `/admin/api/accounts/${account.id}`, { disabled: false }), `${account.login} may sign in again`))
            : account.you ? null : iconButton("ban", "Disable", () => disableAccount(account), "danger")))))));
  }

  // The fields a new user and an edited one share.
  function accountFields(account) {
    const name = textField("account-name", "Name", { autocomplete: "off", value: account.name || "", maxlength: "100" });
    const levelNote = h("div", { class: "preset-note" });
    const levels = h("div", { class: "seg" });
    let level = account.role === "user" && account.level || "read";
    const chooseLevel = (which) => {
      level = which;
      [...levels.children].forEach((b) => b.classList.toggle("on", b.dataset.level === which));
      levelNote.textContent = LEVEL_NOTES[which];
    };
    append(levels, Object.keys(LEVEL_NOTES).map((which) =>
      h("button", { type: "button", "data-level": which, onclick: () => chooseLevel(which) }, which[0].toUpperCase() + which.slice(1))));
    chooseLevel(level);
    const levelRow = h("div", {}, h("div", { class: "label", text: "Level" }), levels, levelNote);
    const note = h("div", { class: "preset-note" });
    const seg = h("div", { class: "seg" });
    let role = account.role || "user";
    const choose = (which) => {
      role = which;
      [...seg.children].forEach((b) => b.classList.toggle("on", b.dataset.role === which));
      note.textContent = ROLE_NOTES[which];
      levelRow.hidden = which !== "user";
    };
    append(seg, Object.keys(ROLE_NOTES).map((which) =>
      h("button", { type: "button", "data-role": which, onclick: () => choose(which) }, which[0].toUpperCase() + which.slice(1))));
    choose(role);
    return {
      root: [name.root, h("div", {}, h("div", { class: "label", text: "Role" }), seg), note, levelRow],
      values: () => ({ name: name.input.value.trim(), role, ...(role === "user" ? { level } : {}) }),
    };
  }

  function newAccount() {
    const login = textField("account-login", "Login", { autocomplete: "off", autocapitalize: "none", placeholder: "e.g. ada" });
    const fields = accountFields({});
    const error = h("div", {});
    dialog({
      icon: "users", title: "New user", text: "A temporary password is made and shown once; the user changes it at the first sign-in.",
      body: h("div", { class: "form" }, login.root, fields.root, error),
      actions: [{ label: "Cancel", kind: "ghost", value: null }, { label: "Create", kind: "primary", run: async () => {
        if (!login.input.value.trim()) { login.input.focus(); return false; }
        try {
          const made = await call("POST", "/admin/api/accounts", { login: login.input.value.trim(), ...fields.values() });
          setTimeout(() => showPassword(made.account.login, made.password), 0);
          refresh();
          return made;
        } catch (failure) {
          fill(error, h("div", { class: "notice", text: failure.message }));
          return false;
        }
      } }],
    });
    setTimeout(() => login.input.focus(), 30);
  }

  async function editAccount(account) {
    const fields = accountFields(account);
    const done = await dialog({
      icon: "pencil", title: account.login, text: "The user's tokens follow at once: each does no more than the level allows.",
      body: h("div", { class: "form" }, fields.root),
      actions: [{ label: "Cancel", kind: "ghost", value: false }, { label: "Save", kind: "primary", value: true, focus: true }],
    });
    if (!done) return;
    const saved = await act(() => call("POST", `/admin/api/accounts/${account.id}`, fields.values()), "Saved");
    // One's own role may be what changed.
    if (saved && account.you) { state.session = null; render(); }
  }

  async function disableAccount(account) {
    const sure = await confirmAction({
      title: `Disable ${account.login}?`, label: "Disable", iconName: "ban",
      text: "The user is signed out, and every token of theirs is refused until the account is let in again.",
    });
    if (sure) await act(() => call("POST", `/admin/api/accounts/${account.id}`, { disabled: true }), `${account.login} disabled`);
  }

  async function resetPassword(account) {
    const sure = await confirmAction({
      title: `Give ${account.login} a temporary password?`, label: "Give", danger: false, iconName: "key",
      text: "The old password stops working and the user is signed out. Their tokens go on working.",
    });
    if (!sure) return;
    const made = await act(() => call("POST", `/admin/api/accounts/${account.id}/password`));
    if (made) await showPassword(account.login, made.password);
  }

  function showPassword(login, password) {
    return dialog({
      icon: "key", tone: "ok", title: "Temporary password", text: `For ${login}, to be changed at the next sign-in.`,
      body: h("div", {},
        h("div", { class: "secret" }, h("span", { text: password }),
          iconButton("copy", "Copy the password", () => copy(password, "the password"))),
        h("div", { class: "notice" }, icon("alert", 16), h("div", { text: "It is shown only now. Pass it on yourself." }))),
      actions: [{ label: "Done", kind: "primary", value: true, focus: true }],
    });
  }

  // ---------- A new token ----------

  const PRESET_NOTES = {
    reader: "Reads the analysis store. For a Mac or a script that only looks.",
    app: "Reads and writes the store and drives Ghidra: what ByteRipper on another Mac needs.",
    agent: "The server's MCP over HTTP at /mcp, with every tool the local socket has. No other token gets in, not even an admin one; another machine only once remoteMCP is on.",
    admin: "Everything, the console's API included. For an administrator's scripts; keep these few.",
    custom: "Pick the rights one by one. Every token reads the store.",
  };

  // What an agent's token is for an account at the level Analyse.
  const AGENT_READS = "The server's MCP over HTTP at /mcp, read only: the published analyses and the registries. An agent that reviews needs the level Review.";

  function newToken({ presets, rights }) {
    const name = h("input", { class: "field", placeholder: "e.g. studio-mac", autocomplete: "off", spellcheck: "false" });
    const note = h("div", { class: "preset-note" });
    const checks = h("div", { class: "checks" }, rights.map((right) =>
      h("label", { class: "check" }, h("input", { type: "checkbox", value: right, checked: right === "cas.read", disabled: right === "cas.read" }), right)));
    let preset = "reader";
    const seg = h("div", { class: "seg" });
    const choose = (which) => {
      preset = which;
      [...seg.children].forEach((b) => b.classList.toggle("on", b.dataset.preset === which));
      note.textContent = which === "agent" && !can("review") ? AGENT_READS : PRESET_NOTES[which];
      checks.hidden = which !== "custom";
      if (which !== "custom") {
        const granted = presets[which] || [];
        checks.querySelectorAll("input").forEach((box) => { box.checked = granted.includes(box.value) || box.value === "cas.read"; });
      }
    };
    append(seg, [...["reader", "app", "agent", "admin"].filter((which) => which in presets), rights.length > 1 ? "custom" : null].filter(Boolean).map((which) =>
      h("button", { type: "button", "data-preset": which, onclick: () => choose(which) }, which[0].toUpperCase() + which.slice(1))));
    choose("app" in presets ? "app" : "reader");
    const error = h("div", {});
    dialog({
      icon: "key",
      title: "New token",
      text: "Its secret is shown once, when it is made.",
      body: h("div", { class: "form" },
        h("div", {}, h("label", { class: "label", text: "Name" }), name, h("div", { class: "hint", text: `The activity and the logs call it ${state.session.login ? `${state.session.login}/name` : "by this name"}.` })),
        h("div", {}, h("div", { class: "label", text: "Rights" }), seg),
        note, checks, error),
      actions: [
        { label: "Cancel", kind: "ghost", value: null },
        { label: "Create", kind: "primary", run: async () => {
          if (!name.value.trim()) { name.focus(); return false; }
          const body = { name: name.value.trim() };
          if (preset === "custom") body.rights = [...checks.querySelectorAll("input:checked")].map((box) => box.value);
          else body.preset = preset;
          try {
            const made = await call("POST", "/admin/api/tokens", body);
            setTimeout(() => showSecret({ title: "Token created", name: made.name, secret: made.secret, preset }), 0);
            refresh();
            return made;
          } catch (failure) {
            fill(error, h("div", { class: "notice", text: failure.message }));
            return false;
          }
        } },
      ],
    });
    setTimeout(() => name.focus(), 30);
  }

  // ---------- Activity: the modules in work ----------

  function updateLeases(modules, closed, rows, proposals) {
    if (rows === null || rows === undefined) {
      modules.root.hidden = true;
      fill(closed);
      return;
    }
    modules.root.hidden = false;
    const held = rows.filter((row) => row.holder);
    const ended = rows.filter((row) => row.closed);
    refill(modules.body, held.length ? leaseTable(held, proposals || [])
      : empty("layers", "No module in work", "A holder takes a module into work before its first write; it shows here until it gives it back."));
    if (ended.length) {
      fill(closed, h("section", { class: "card" },
        h("details", { class: "revoked" }, h("summary", { text: `Leases closed, not taken again (${ended.length})` }), closedLeaseTable(ended))));
    } else {
      fill(closed);
    }
  }

  // The module by its name; its SHA-256 only on hover, where it does not
  // take the table's width.
  function moduleCell(row) {
    return h("td", {}, h("div", { class: "row", title: row.module },
      h("div", { class: "doc-icon" }, icon("layers", 16)),
      h("div", {},
        h("div", { class: "doc-title", text: row.name || row.module.slice(0, 12) }),
        row.document ? h("div", { class: "doc-note", text: row.document, title: "The file the module was taken from" }) : null)));
  }

  function leaseTable(rows, proposals) {
    return h("div", { class: "table-wrap" }, h("table", {},
      h("thead", {}, h("tr", {},
        h("th", { text: "Module" }), h("th", { text: "Holder" }), h("th", { text: "Connection" }), h("th", { text: "In work since" }),
        h("th", { text: "Last call" }), h("th", { class: "num", text: "Writes" }), h("th", { class: "num", text: "Publishes" }),
        h("th", { text: "Last revision" }), h("th", {}))),
      h("tbody", {}, rows.map((row) => h("tr", {},
        moduleCell(row),
        h("td", { text: row.holder }),
        connectionCell(row),
        h("td", { class: "muted", text: when(row.since) }),
        h("td", {}, row.last_call
          ? h("div", {}, h("div", { class: "mono", text: row.last_call }), h("div", { class: "muted", text: ago(row.last_at) }))
          : h("span", { class: "muted", text: "—" })),
        h("td", { class: "num", text: String(row.writes || 0) }),
        h("td", { class: "num", text: String(row.publishes || 0) }),
        h("td", { class: "muted", text: row.revision ? `rev ${row.revision}` : "—" }),
        h("td", { class: "actions" },
          proposals.filter((p) => p.module === row.module).map((p) => iconButton("proposals",
            `Its proposal to replace shared definitions (${p.state}) — open it`,
            () => openDetail(`proposal:${p.id}`, proposalTitle(p), () => proposalDetail(p, proposalNames(p))))),
          can("console.manage") ? iconButton("ban", "Close the lease — the holder's unpublished changes are dropped", () => closeLease(row), "danger") : null))))));
  }

  // Which connection works on a module the local MCP holds: every agent on
  // the socket is the one holder, so the connection says which agent it is.
  // A token's lease is its token's: nothing to add.
  function connectionCell(row) {
    const use = row.connection || row.taken_on;
    if (!use) return h("td", { class: "muted", text: "—" });
    const title = (u) => connectionTitle(u.number, u.open ? u.agent : null) + (u.open ? "" : " (closed)");
    const taken = row.taken_on && row.connection && row.taken_on.number !== row.connection.number
      ? h("div", { class: "muted", text: `taken on ${title(row.taken_on)}` }) : null;
    return h("td", {},
      h("div", { class: "agent-title", text: title(use) }),
      h("div", { class: "muted", text: use.open ? (use.client || "client not known") : "no longer connected" }),
      taken);
  }

  function closedLeaseTable(rows) {
    return h("div", { class: "table-wrap" }, h("table", {},
      h("thead", {}, h("tr", {},
        h("th", { text: "Module" }), h("th", { text: "Holder" }), h("th", { text: "Closed by" }), h("th", { text: "Closed" }), h("th", {}))),
      h("tbody", {}, rows.map((row) => h("tr", { class: "dim" },
        moduleCell(row),
        h("td", { text: row.closed.holder }),
        h("td", { text: row.closed.closed_by }),
        h("td", { class: "muted", text: when(row.closed.at) }),
        h("td", { class: "actions" }, can("console.manage")
          ? iconButton("trash", "Let the module's project go — its review would begin anew", () => forgetProject(row), "danger") : null))))));
  }

  // A module's kept project let go (TOOL_CONTRACTS §2.1). One in work is
  // refused by the server: its lease is closed first, which tells the holder.
  async function forgetProject(module) {
    const name = module.name || module.module;
    const sure = await confirmAction({
      title: `Let the project of “${name}” go?`, label: "Let it go", iconName: "trash",
      text: "The working project goes to the Trash with every unpublished change. The published revisions stay and can be read, but the next review "
        + "begins from a new analysis: names, types and comments would have to be written again, all but the library functions'. "
        + "To drop only the unpublished changes, close the module's lease instead: it goes back to its last published revision.",
    });
    if (!sure) return;
    await act(() => call("POST", `/admin/api/modules/${module.module}/forget`), (gone) =>
      `${name}: project let go, ${gone.unpublished_changes === null ? "the number of unpublished changes is not known" : `${gone.unpublished_changes} unpublished change(s) with it`}`);
  }

  async function closeLease(row) {
    const name = row.name || row.module;
    const sure = await confirmAction({
      title: `Close the lease of “${name}”?`, label: "Close", iconName: "ban",
      text: `${row.holder} has it in work since ${when(row.since)}. Its unpublished changes are dropped: the working project goes to the Trash, `
        + "and the module opens again at its last published revision. The holder is told at its next call on the module.",
    });
    if (!sure) return;
    await act(() => call("POST", `/admin/api/leases/${row.module}/close`), `${name}: lease closed`);
  }

  // ---------- Configuration ----------

  // The client the agent runs in, then where the text goes and the text: the
  // app's Settings ▸ Agents, for this server's relay.
  function mountConfiguration() {
    const STORE = "byteripper.console.client";
    const FORM = {
      shell: { icon: "terminal", kind: "Terminal command", file: "Terminal" },
      json: { icon: "braces", kind: "Configuration file", file: "JSON" },
      fields: { icon: "list", kind: "Parameters", file: "Parameters" },
    };
    let chosen = null;
    try { chosen = localStorage.getItem(STORE); } catch { /* no storage */ }
    let data = null;
    let shown = "";

    const picker = h("div", { class: "clients", role: "radiogroup", "aria-label": "Client" });
    const destination = h("p", { class: "destination" });
    const block = h("div", {});
    const connect = h("section", { class: "card" },
      h("div", { class: "card-head" }, h("h2", {}, "Connect an agent",
        h("span", { class: "sub", text: "pick the program the agent runs in" }))),
      h("div", { class: "card-body config" }, picker, destination, block,
        h("p", { class: "hint", text: "" })));
    const note = connect.querySelector(".hint");

    const flow = h("div", { class: "flow" });
    const facts = h("dl", { class: "kv" });
    const how = h("section", { class: "card" },
      h("div", { class: "card-head" }, h("h2", {}, "How it connects",
        h("span", { class: "sub", text: "local only: nothing of MCP reaches the network" }))),
      h("div", { class: "card-body config" }, flow, facts,
        h("p", { class: "hint", text: "The socket's file permissions are its only guard: any process of this user can connect to it, and through it publish to the store and drive Ghidra." })));

    const root = h("div", { class: "stack" }, connect, how);

    // A destination's paths set in code: the sentence names the file.
    function sentence(text) {
      const parts = text.split(/((?:~\/|\.)[^,]*?\.json)/);
      return parts.map((part, index) => (index % 2 ? h("code", { class: "path", text: part }) : part));
    }

    function draw() {
      const clients = data.agent.clients;
      const client = clients.find((c) => c.id === chosen) || clients[0];
      chosen = client.id;
      fill(picker, clients.map((c) => h("button", {
        class: `client ${c.id === client.id ? "on" : ""}`, type: "button", role: "radio",
        "aria-checked": c.id === client.id ? "true" : "false",
        onclick: () => { chosen = c.id; try { localStorage.setItem(STORE, c.id); } catch { /* no storage */ } draw(); },
      },
        h("span", { class: "client-icon" }, icon(FORM[c.form].icon, 18)),
        h("span", { class: "client-text" }, h("b", { text: c.title }), h("small", { text: FORM[c.form].kind })))));
      fill(destination, sentence(client.destination));

      const copyAll = h("button", { class: "btn primary small", type: "button", onclick: () => copy(client.text, client.form === "shell" ? "the command" : "the configuration") },
        icon("copy", 15), client.form === "shell" ? "Copy command" : "Copy");
      let body;
      if (client.form === "fields") {
        body = h("div", { class: "fields" }, client.fields.map((field) =>
          h("div", { class: "field-row" },
            h("span", { class: "field-name", text: field.name }),
            h("code", { class: "field-value", text: field.value }),
            iconButton("copy", `Copy ${field.name.toLowerCase()}`, () => copy(field.value, field.name.toLowerCase())))));
      } else {
        body = h("pre", { class: `code code-${client.form}` }, client.form === "shell" ? h("span", { class: "prompt", text: "$ " }) : null, client.text);
      }
      fill(block, h("div", { class: "codeblock" },
        h("div", { class: "codebar" }, h("span", { class: "codebar-title" }, icon(FORM[client.form].icon, 14), FORM[client.form].file), copyAll),
        body));
      note.textContent = `Registered as ${data.agent.server_name}, so it sits beside the ByteRipper app's own byteripper in the same client.`;
    }

    function node(iconName, title, sub) {
      return h("div", { class: "flow-node" }, h("span", { class: "flow-icon" }, icon(iconName, 18)),
        h("span", { class: "flow-text" }, h("b", { text: title }), h("small", { text: sub })));
    }

    function update(next) {
      const text = JSON.stringify(next);
      if (text === shown) return;
      shown = text;
      data = next;
      if (!data.agent) {
        fill(root, empty("plug", "No local MCP socket", "This server answers without one, so there is nothing for an agent to connect to."));
        return;
      }
      draw();
      const arrow = () => h("span", { class: "flow-arrow" }, icon("arrowRight", 16));
      fill(flow,
        node("bot", "The agent's client", "Claude Code, Claude Desktop, Cursor…"), arrow(),
        node("terminal", "relay", "started by the client, stdio"), arrow(),
        node("plug", "mcp.sock", "0600, in the server's folder"), arrow(),
        node("server", "This server", "the documents and the tools"));
      fill(facts,
        h("dt", { text: "Relay binary" }), h("dd", {}, copyLine(data.agent.binary, "the binary's path")),
        h("dt", { text: "Socket" }), h("dd", {}, copyLine(data.agent.socket, "the socket's path")),
        h("dt", { text: "Command" }), h("dd", {}, copyLine(data.agent.command, "the command")));
    }
    return { root, update };
  }

  // ---------- Status ----------

  // ---------- Public entrance ----------

  const MIB = 1024 * 1024;
  // The limits an administrator changes, in the unit they are typed in.
  const ENTRANCE_LIMITS = [
    { key: "bytes", label: "MiB a day", unit: MIB, show: bytes },
    { key: "requests", label: "Requests a minute", unit: 1, show: String },
    { key: "reports", label: "Reports a day", unit: 1, show: String },
    { key: "open_reports", label: "Open reports", unit: 1, show: String },
    { key: "tokens", label: "Live tokens", unit: 1, show: String },
  ];
  const ENTRANCE_REFUSALS = {
    bytes: "the day's bytes", requests: "requests a minute", reports: "reports a day", open_reports: "open reports",
    held: "calls of the user at once", together: "calls of everybody at once", turn: "no turn or no memory in time",
  };

  function mountEntrance() {
    const closed = h("div", {});
    const people = card("Today, by user", "days are UTC");
    const common = h("dl", { class: "kv" });
    const own = h("dl", { class: "kv" });
    const change = h("div", {});
    const section = (title, iconName, ...body) => h("section", { class: "card" },
      h("div", { class: "card-head" }, h("h2", {}, icon(iconName, 17), title)), h("div", { class: "card-body" }, ...body));
    const root = h("div", { class: "stack" }, closed, people.root, h("div", { class: "grid two" },
      section("For every user", "sliders", common, change), section("Of the server itself", "server", own)));
    const kv = (dl, pairs) => fill(dl, pairs.flatMap(([key, value]) => [h("dt", { text: key }), h("dd", { text: value })]));

    function update(data) {
      fill(closed, entranceState(data));
      refill(people.body, entranceTable(data));
      kv(common, ENTRANCE_LIMITS.map(({ key, label, show }) => [key === "bytes" ? "Answered a day" : label, show(data.limits[key].value)
        + (data.limits[key].value === data.limits[key].standard ? "" : `, standard ${show(data.limits[key].standard)}`)]));
      fill(change, can("console.manage")
        ? h("button", { class: "btn small", type: "button", onclick: () => editEntranceLimits(data, null) }, icon("pencil", 15), "Change") : null);
      const s = data.server;
      kv(own, [
        ["Calls of a user at once", `${s.held}, ${s.working} of them running`],
        ["Long waits of a user", `${s.waits} of each kind`],
        ["Calls of everybody at once", String(s.together)],
        ["Answers in memory", `${bytes(s.memory)}, ${bytes(s.account_memory)} of a user`],
        ["Code indexes made at once", String(s.indexes)],
        ["Connections", String(s.connections)],
        ["Without a token", `${s.strangers} requests a minute from an address`],
      ]);
    }
    return { root, update };
  }

  function entranceState(data) {
    if (!data.configured) return h("div", { class: "notice", text: "The public entrance is closed: the server's configuration does not name its socket." });
    const who = data.switched_by ? ` ${data.open ? "Opened" : "Closed"} by ${data.switched_by}, ${new Date(data.switched_at).toLocaleString()}.` : " Nobody has opened it yet.";
    const turn = async () => {
      const open = !data.open;
      if (!await confirmAction(open
        ? { title: "Open the public entrance?", label: "Open", danger: false, iconName: "globe", text: "Users with a token are served from outside again." }
        : { title: "Close the public entrance?", label: "Close", iconName: "globe",
            text: "Nothing from outside is answered from now on, and running answers are cut off at the server; what has left it still arrives. It stays closed after a restart, until it is opened here." })) return;
      try {
        await call("POST", "/admin/api/entrance/switch", { open });
        toast(open ? "The public entrance is open" : "The public entrance is closed", "ok");
      } catch (failure) { toast(failure.message, "error"); }
      refresh();
    };
    return h("div", { class: "notice" }, h("span", { text: `The public entrance is ${data.open ? "open" : "closed"}.${who} ` }),
      can("console.manage") ? h("button", { class: "btn small", type: "button", onclick: turn }, data.open ? "Close the public entrance" : "Open the public entrance") : null);
  }

  function entranceRefusals(refused) {
    const all = Object.entries(refused);
    return h("span", { class: all.length ? "danger-text" : "muted",
      title: all.map(([why, count]) => `${ENTRANCE_REFUSALS[why] || why}: ${count}`).join("\n"),
      text: String(all.reduce((sum, [, count]) => sum + count, 0)) });
  }

  function entranceTable(data) {
    if (!data.accounts.length) return empty("users", "No users", "Make one on the Users page.");
    const none = { requests: 0, bytes: 0, reports: 0, together: 0, refused: {} };
    const of = (used, limit, show = String) => h("td", { class: limit.own ? "strong" : "", title: limit.own ? "a limit of the user's own" : "everybody's limit" },
      show(used), h("span", { class: "muted", text: ` of ${show(limit.value)}` }));
    return h("div", { class: "table-wrap" }, h("table", {},
      h("thead", {}, h("tr", {}, ["User", "Answered", "Requests", "Reports", "Most at once", "Refused", "Tokens", "Last there", ""].map((text) => h("th", { text })))),
      h("tbody", {}, data.accounts.map((account) => {
        const day = account.today || none;
        return h("tr", { class: account.disabled ? "dim" : "" },
          h("td", { title: account.name, text: account.login }),
          of(day.bytes, account.limits.bytes, bytes),
          h("td", {}, String(day.requests), h("span", { class: "muted", text: `, up to ${account.limits.requests.value} a minute` })),
          of(day.reports, account.limits.reports),
          h("td", {}, String(day.together), h("span", { class: "muted", text: ` of ${data.server.held}` })),
          h("td", {}, entranceRefusals(day.refused)),
          of(account.live_tokens, account.limits.tokens),
          h("td", { class: "muted", text: ago(account.seen) }),
          h("td", { class: "actions" },
            iconButton("list", "Each token and the last 30 days", () => showEntranceDays(account)),
            can("console.manage") ? iconButton("pencil", "The user's own limits", () => editEntranceLimits(data, account)) : null));
      }))));
  }

  function showEntranceDays(account) {
    const sum = (days, key) => days.reduce((total, day) => total + day[key], 0);
    const today = (token, key) => (token.today ? token.today[key] : 0);
    const tokens = h("div", { class: "table-wrap" }, h("table", {},
      h("thead", {}, h("tr", {}, ["Token", "Answered today", "30 days", "Requests today", "30 days", "Reports", "Refused today", "Last there"].map((text) => h("th", { text })))),
      h("tbody", {}, account.tokens.map((token) => h("tr", { class: token.revoked ? "dim" : "" },
        h("td", { title: token.revoked ? "revoked, or no longer this user's" : "", text: token.name || `no longer here (${token.id.slice(0, 8)})` }),
        h("td", { text: bytes(today(token, "bytes")) }), h("td", { class: "muted", text: bytes(sum(token.days, "bytes")) }),
        h("td", { text: String(today(token, "requests")) }), h("td", { class: "muted", text: String(sum(token.days, "requests")) }),
        h("td", { text: String(sum(token.days, "reports")) }),
        h("td", {}, entranceRefusals(token.today ? token.today.refused : {})),
        h("td", { class: "muted", text: ago(token.seen) }))))));
    dialog({
      icon: "list", title: account.login, text: "At the public entrance: each token, then the user by day, UTC.", wide: true,
      body: account.days.length ? h("div", { class: "stack" }, tokens, h("div", { class: "table-wrap" }, h("table", {},
        h("thead", {}, h("tr", {}, ["Day", "Answered", "Requests", "Reports", "Most at once", "Refused"].map((text) => h("th", { text })))),
        h("tbody", {}, account.days.map((day) => h("tr", {}, h("td", { text: day.day }), h("td", { text: bytes(day.bytes) }),
          h("td", { text: String(day.requests) }), h("td", { text: String(day.reports) }), h("td", { text: String(day.together) }),
          h("td", {}, entranceRefusals(day.refused))))))))
        : empty("globe", "Not there yet", "Nothing was asked in the last 30 days."),
      actions: [{ label: "Close", kind: "primary", value: null, focus: true }],
    });
  }

  // `account` null: everybody's values. An empty field gives the value back.
  function editEntranceLimits(data, account) {
    const fields = ENTRANCE_LIMITS.map((limit) => {
      const all = data.limits[limit.key];
      const fallback = account ? all.value : all.standard;
      const set = account ? account.limits[limit.key].own : all.value !== all.standard;
      const now = account ? account.limits[limit.key].value : all.value;
      const field = textField(`entrance-${limit.key}`, limit.label, {
        type: "number", autocomplete: "off", step: "any", value: set ? String(now / limit.unit) : "",
        min: String(all.least / limit.unit), max: String(all.most / limit.unit),
        placeholder: `${fallback / limit.unit} (${account ? "everybody's" : "the standard"})` });
      return { ...limit, all, field, before: field.input.value };
    });
    const error = h("div", {});
    dialog({
      icon: "pencil", title: account ? `Limits of ${account.login}` : "Limits of every user",
      text: `They hold from the next request. An empty field is ${account ? "everybody's value" : "the standard value"}.`,
      body: h("div", { class: "form" }, fields.map((f) => f.field.root), error),
      actions: [{ label: "Cancel", kind: "ghost", value: null }, { label: "Save", kind: "primary", run: async () => {
        const limits = {};
        for (const { key, label, unit, all, field, before } of fields) {
          const text = field.input.value.trim();
          // A number field gives an empty text for what is no number.
          if (field.input.validity.badInput) { fill(error, h("div", { class: "notice", text: `${label}: not a number` })); return false; }
          if (text === before) continue;
          const value = text === "" ? null : Math.round(Number(text) * unit);
          if (value !== null && !(value >= all.least && value <= all.most)) {
            fill(error, h("div", { class: "notice", text: `${label}: from ${all.least / unit} to ${all.most / unit}` }));
            return false;
          }
          limits[key] = value;
        }
        if (!Object.keys(limits).length) return null;
        try {
          const saved = await call("POST", "/admin/api/entrance/limits", { ...(account ? { account: account.id } : {}), limits });
          toast("Saved", "ok");
          refresh();
          return saved;
        } catch (failure) {
          fill(error, h("div", { class: "notice", text: failure.message }));
          return false;
        }
      } }],
    });
  }

  // What the server may use, in the unit it is typed in.
  const GIB = 1024 * MIB;
  const RESOURCES = [
    { key: "processes", label: "Ghidra processes at once", unit: 1, show: String, ghidra: true, holds: "at once" },
    { key: "process_memory", label: "Memory of a module's process, at most", typed: "GiB", unit: GIB, show: bytes, ghidra: true, holds: "from its next start" },
    { key: "analysis_memory", label: "Memory of an analysis, at most", typed: "GiB", unit: GIB, show: bytes, ghidra: true, holds: "from the next analysis" },
    { key: "idle", label: "A process ends when idle for", typed: "minutes", unit: 60, show: duration, ghidra: true, holds: "from its next start" },
    { key: "reserve", label: "Memory kept free", typed: "GiB", unit: GIB, show: bytes, ghidra: true, holds: "at once" },
    { key: "documents", label: "Open documents", unit: 1, show: String, holds: "at once" },
    { key: "open_bytes", label: "Bytes of open documents", typed: "MiB", unit: MIB, show: bytes, holds: "at once" },
    { key: "upload_bytes", label: "One upload", typed: "MiB", unit: MIB, show: bytes, holds: "at once" },
  ];

  // What the processes would take together if each took all it may. An
  // analysis counts as one of them, and only one runs at a time.
  function resourceCeiling(value) {
    return (value("processes") - 1) * value("process_memory") + Math.max(value("process_memory"), value("analysis_memory"));
  }

  function ceilingText(ceiling, memory, reserve) {
    return `Together the processes may take up to ${bytes(ceiling)}, more than the ${bytes(memory.total)} the server has. `
      + (reserve ? `Another one waits while less than ${bytes(reserve)} would stay free.` : "Nothing is kept free: the system may stop the server.");
  }

  // An empty field gives the standard value back.
  function editResources(resources) {
    const { values, memory } = resources;
    const fields = RESOURCES.filter((r) => !r.ghidra || resources.processes !== undefined).map((resource) => {
      const now = values[resource.key];
      const field = textField(`resource-${resource.key}`, resource.label + (resource.typed ? `, ${resource.typed}` : ""), {
        type: "number", autocomplete: "off", step: "any", value: now.own ? String(now.value / resource.unit) : "",
        min: String(now.least / resource.unit), max: String(now.most / resource.unit),
        placeholder: `${now.standard / resource.unit} (the standard)`, title: `Holds ${resource.holds}` });
      return { ...resource, now, field, before: field.input.value };
    });
    const read = ({ field, now, unit }) => {
      const text = field.input.value.trim();
      return text === "" ? now.standard : Math.round(Number(text) * unit);
    };
    const warning = h("div", {});
    const warn = () => {
      const given = Object.fromEntries(fields.map((f) => [f.key, read(f)]));
      if (!memory || given.processes === undefined) return;
      const ceiling = resourceCeiling((key) => given[key]);
      fill(warning, ceiling > memory.total ? h("p", { class: "hint", text: ceilingText(ceiling, memory, given.reserve) }) : null);
    };
    for (const { field } of fields) field.input.addEventListener("input", warn);
    warn();
    const error = h("div", {});
    dialog({
      icon: "pencil", title: "Resources of the server",
      text: "Kept over a restart. A process that runs keeps its memory and idle time until it ends, and nothing open or running is stopped. A module in work needs a Ghidra process only while something is done with it. An empty field is the standard value.",
      body: h("div", { class: "form" }, fields.map((f) => f.field.root), warning, error),
      actions: [{ label: "Cancel", kind: "ghost", value: null }, { label: "Save", kind: "primary", run: async () => {
        const changed = {};
        for (const f of fields) {
          const text = f.field.input.value.trim();
          // A number field gives an empty text for what is no number.
          if (f.field.input.validity.badInput) { fill(error, h("div", { class: "notice", text: `${f.label}: not a number` })); return false; }
          if (text === f.before) continue;
          const value = text === "" ? null : read(f);
          if (value !== null && !(value >= f.now.least && value <= f.now.most)) {
            fill(error, h("div", { class: "notice", text: `${f.label}: from ${f.now.least / f.unit} to ${f.now.most / f.unit}` }));
            return false;
          }
          changed[f.key] = value;
        }
        if (!Object.keys(changed).length) return null;
        try {
          const saved = await call("POST", "/admin/api/resources", { values: changed });
          toast("Saved", "ok");
          refresh();
          return saved;
        } catch (failure) {
          fill(error, h("div", { class: "notice", text: failure.message }));
          return false;
        }
      } }],
    });
  }

  // One measure over time. `series` are drawn from the back: `{label, color,
  // value(point), fill, stack, quiet}`; a `stack` stands on the one before it, a
  // `quiet` one is not drawn while it is 0. `steps` is for what is counted. The
  // scale is given by the page and does not follow the values.
  function plot(title, series, { show, unit = "", steps = false }) {
    const ns = "http://www.w3.org/2000/svg";
    const now = h("span", {});
    const svg = document.createElementNS(ns, "svg");
    svg.setAttribute("viewBox", "0 0 1000 100");
    svg.setAttribute("preserveAspectRatio", "none");
    svg.setAttribute("aria-hidden", "true");
    const top = h("span", {}), middle = h("span", {});
    const cursor = h("div", { class: "cursor" }), tip = h("div", { class: "plot-tip" });
    const area = h("div", { class: "plot-area", role: "img" }, svg,
      h("div", { class: "rule" }, top), h("div", { class: "rule half" }, middle), h("div", { class: "rule base" }));
    const from = h("span", {});
    // Set as properties: the page's policy refuses a style attribute.
    const swatch = (color) => { const el = h("i", {}); el.style.background = color; return el; };
    const key = (s) => h("span", { class: "plot-key" }, swatch(s.color), s.label);
    const root = h("div", {}, h("div", { class: "plot-head" }, h("b", { text: title }), now), area,
      h("div", { class: "plot-foot" }, from, h("span", { text: "now" })),
      series.length > 1 ? h("div", { class: "plot-keys" }, series.map(key)) : null);
    let drawn = null;

    const leave = () => { cursor.remove(); tip.remove(); };
    area.addEventListener("pointerleave", leave);
    area.addEventListener("pointermove", (event) => {
      if (!drawn) return;
      const box = area.getBoundingClientRect();
      const at = drawn.start + (event.clientX - box.left) / box.width * drawn.span;
      // A count is drawn from the look before it: its middle is the point's place.
      const place = (p) => p.time - (steps ? drawn.step / 2 : 0);
      const point = drawn.points.reduce((best, p) => Math.abs(place(p) - at) < Math.abs(place(best) - at) ? p : best);
      const x = (place(point) - drawn.start) / drawn.span * box.width;
      cursor.style.left = `${x}px`;
      fill(tip, h("div", { class: "at", text: new Date(point.time * 1000).toLocaleTimeString(undefined, { timeStyle: "short" }) }),
        series.map((s) => h("div", {}, series.length > 1 ? [key(s), " "] : null, s.value(point) === null ? "not measured" : show(s.value(point)) + unit)));
      area.append(cursor, tip);
      tip.style.left = `${Math.max(0, Math.min(box.width - tip.offsetWidth, x + (x > box.width / 2 ? -tip.offsetWidth - 10 : 10)))}px`;
    });

    return { root, draw({ points, span, step, most, text, small, none }) {
      fill(now, text, small ? h("small", { text: ` ${small}` }) : null);
      area.setAttribute("aria-label", `${title}: ${text} ${small || ""}`);
      fill(top, show(most) + unit);
      fill(middle, !steps || most % 2 === 0 ? show(most / 2) + unit : "");
      fill(from, span > 3600 ? "24 hours ago" : "1 hour ago");
      [...svg.children].forEach((child) => child.remove());
      area.querySelector(".none")?.remove();
      const known = points.filter((p) => series.some((s) => s.value(p) !== null));
      if (known.length < 2) {
        drawn = null;
        leave();
        area.append(h("div", { class: "none", text: none || "The first points come within a few minutes." }));
        return;
      }
      const start = points[points.length - 1].time - span;
      drawn = { points: known, start, span, step };
      const x = (p) => ((p.time - start) / span * 1000).toFixed(1), y = (v) => (100 - Math.min(1, v / most) * 100).toFixed(2);
      const below = new Map();
      for (const s of series) {
        // Where the server did not look — it was stopped — the line breaks.
        const runs = [];
        let before = null;
        for (const p of known) {
          if (s.value(p) === null || (s.quiet && !s.value(p))) { before = null; continue; }
          if (!before || p.time - before.time > step * 2.5) runs.push([]);
          const base = s.stack ? below.get(p) || 0 : 0;
          const run = runs[runs.length - 1], top = y(base + s.value(p));
          // A count holds from the look before it to this one.
          if (steps) run.push({ x: x({ time: p.time - step }), top, base: y(base) });
          run.push({ x: x(p), top, base: y(base) });
          below.set(p, base + s.value(p));
          before = p;
        }
        const draw = (d, style) => {
          const path = document.createElementNS(ns, "path");
          path.setAttribute("d", d);
          Object.assign(path.style, style);
          svg.append(path);
        };
        for (const run of runs) {
          const line = `M${run.map((p) => `${p.x} ${p.top}`).join(" L")}`;
          if (s.fill) draw(`${line} L${[...run].reverse().map((p) => `${p.x} ${p.base}`).join(" L")} Z`, { fill: s.color, opacity: s.fill });
          draw(line, { fill: "none", stroke: s.color, strokeWidth: s.quiet ? "3" : "1.5", strokeLinejoin: "round", strokeLinecap: "round" });
        }
      }
    } };
  }

  const DOING = { working: ["at work", "accent"], idle: ["idle", "plain"], starting: ["starting", "info"], analysing: ["analysis", "accent"] };

  // The Ghidra processes and what the server takes of the machine.
  function loadCard() {
    let day = false, asked = 0;
    const processor = plot("Processors", [{ color: "var(--plot)", fill: 0.14, value: (p) => p.processor }],
      { show: (v) => `${Math.round(v * 100)}`, unit: " %" });
    const memory = plot("Memory not free", [{ color: "var(--plot)", fill: 0.14, value: (p) => p.memory }], { show: bytes });
    const pool = plot("Ghidra processes", [
      { label: "at work, at most", color: "var(--plot)", fill: 0.3, stack: true, value: (p) => p.working },
      { label: "idle", color: "var(--muted)", fill: 0.18, stack: true, value: (p) => p.idle },
      { label: "waiting for a place, at most", color: "var(--plot-wait)", quiet: true, value: (p) => p.waiting },
    ], { show: String, steps: true });
    const spans = h("div", { class: "seg" }, [[false, "Hour"], [true, "Day"]].map(([value, label]) =>
      h("button", { type: "button", class: value === day ? "on" : "", "aria-pressed": String(value === day), onclick: (event) => {
        day = value;
        [...spans.children].forEach((b) => { b.classList.toggle("on", b === event.currentTarget); b.setAttribute("aria-pressed", String(b === event.currentTarget)); });
        ask(true);
      } }, label)));
    const rows = h("tbody", {});
    const table = h("div", { class: "table-wrap" }, h("table", {}, h("thead", {}, h("tr", {},
      h("th", { text: "Ghidra process" }), h("th", { text: "Now" }), h("th", { class: "num", text: "Processor" }),
      h("th", { class: "num", text: "Memory" }))), rows));
    const plots = h("div", { class: "plots" }, processor.root, memory.root, pool.root);
    const root = h("section", { class: "card" }, h("div", { class: "card-head" }, h("h2", {}, icon("gauge", 17), "Load"), spans), plots, table);

    function update(data) {
      const named = (values) => Object.fromEntries(data.points_are.map((name, index) => [name, values[index]]));
      const points = data.points.map(named);
      // The figures are of the last look, whatever a point of the graph is.
      const last = data.now ? named(data.now) : {};
      const common = { points, span: data.span, step: data.step };
      const untold = "This system does not tell it.";
      const share = last.processor === undefined ? null : last.processor;
      processor.draw({ ...common, most: 1, text: share === null ? "—" : `${Math.round(share * 100)} %`,
        small: data.processors ? `of ${plural(Math.round(data.processors * 10) / 10, "processor", "processors")}` : "", none: data.processors ? "" : untold });
      memory.draw({ ...common, most: data.memory_total || 1, text: data.memory_total ? bytes(last.memory) : "—",
        small: data.memory_total ? `of ${bytes(data.memory_total)}` : "", none: data.memory_total ? "" : untold });
      pool.root.hidden = table.hidden = !data.pool;
      if (!data.pool) return;
      const { most, waiting, processes } = data.pool;
      const working = processes.filter((p) => p.doing !== "idle").length;
      pool.draw({ ...common, most: Math.max(most, ...points.map((p) => Math.max(p.working + p.idle, p.waiting))),
        text: `${working} at work`, small: `of ${plural(most, "place", "places")}${waiting ? `, ${waiting} waiting` : ""}` });
      fill(rows, processes.length ? processes.map((p) => {
        const [text, tone] = DOING[p.doing] || [p.doing, "plain"];
        return h("tr", {}, h("td", { text: p.name }),
          h("td", {}, h("span", { class: `pill ${tone}`, text: p.doing === "idle" && p.idle_for ? `idle ${duration(p.idle_for)}` : text })),
          h("td", { class: "num", text: p.processors === undefined ? "—" : `${Math.round(p.processors * 100)} %`, title: "Of all the processors the server may use" }),
          h("td", { class: "num", text: p.memory === undefined ? "—" : bytes(p.memory) }));
      }) : h("tr", {}, h("td", { colspan: "4", class: "muted", text: "None runs. One starts when a module is asked for." })));
    }

    // With the page's own polling, but no oftener than the server looks.
    async function ask(again) {
      if (!again && Date.now() - asked < 10000) return;
      asked = Date.now();
      const span = day;
      let data;
      try {
        data = await call("GET", `/admin/api/load?span=${day ? "day" : "hour"}`);
      } catch (error) {
        // Else the page's own poll says that the server does not answer.
        if (error.status === 404) root.hidden = true;
        return;
      }
      if (span === day) update(data);
    }
    return { root, ask };
  }

  function mountStatus() {
    const load = loadCard();
    const uptime = tile("clock", "Uptime");
    const memory = tile("server", "Server memory");
    const documents = tile("chip", "Documents");
    const sessions = tile("users", "Console sessions");
    const server = h("dl", { class: "kv" });
    const network = h("dl", { class: "kv" });
    const roles = h("dl", { class: "kv" });
    const mcp = h("div", { class: "form" });
    const limits = h("dl", { class: "kv" });
    const section = (title, iconName, body) => h("section", { class: "card" },
      h("div", { class: "card-head" }, h("h2", {}, icon(iconName, 17), title)), h("div", { class: "card-body" }, body));
    const change = h("div", {});
    const root = h("div", { class: "stack" },
      h("div", { class: "grid tiles" }, uptime.root, memory.root, documents.root, sessions.root),
      load.root,
      h("div", { class: "grid two" },
        section("Server", "server", server),
        section("Network", "globe", network),
        section("Roles", "database", roles),
        section("Local MCP", "plug", mcp),
        section("Resources", "layers", h("div", {}, limits, change))));

    const kv = (dl, pairs) => fill(dl, pairs.flatMap(([key, value]) => [h("dt", { text: key }), h("dd", {}, value)]));
    const mono = (text) => h("span", { class: "mono", text });

    function update(data) {
      load.ask();
      uptime.set(duration(data.uptime), null, `since ${when(data.started)}`);
      memory.set(data.memory !== undefined ? bytes(data.memory) : "—", null, "resident: snapshots, trees and what they decompressed");
      documents.set(String(data.documents.open), data.documents.missing ? `+ ${data.documents.missing} missing` : null,
        `${bytes(data.documents.bytes)} of ${bytes(data.limits.open_bytes)}`, data.documents.bytes / data.limits.open_bytes);
      sessions.set(String(data.sessions), null, "people signed in");
      kv(server, [
        ["Version", mono(data.version)],
        ["Process", mono(`PID ${data.pid}`)],
        ["Started", when(data.started)],
        ...(data.tokens_file ? [["Accounts and tokens", mono(data.tokens_file)]] : []),
      ]);
      kv(network, [
        ["Listening", h("div", { class: "chips" }, data.addresses.map((a) => h("span", { class: "chip", text: a })))],
        ["Console names", data.server_names.length
          ? h("div", { class: "chips" }, data.server_names.map((n) => h("span", { class: "chip", text: n })))
          : h("span", { class: "muted", text: "the listen addresses only — add more with --server-name" })],
        ["Transport", h("span", { class: "pill warn", title: "Everything that crosses a LAN is readable: prefer loopback or a tailnet", text: "plain HTTP" })],
      ]);
      kv(roles, [
        ["Store", h("div", {}, h("span", { class: "pill ok", text: "on" }), " ", data.store ? mono(data.store) : null)],
        ["Store id", data.store_id ? mono(data.store_id) : h("span", { class: "muted", text: "—" })],
        ["Ghidra", data.ghidra
          ? h("div", {}, h("span", { class: "pill ok", text: "on" }), " ", data.ghidra)
          : h("span", { class: "pill plain", text: "not a role of this server" })],
        ...(data.type_archives ? [["Type archives", h("div", { class: "chips" }, data.type_archives.map((a) =>
          h("span", { class: a.present ? "pill ok" : "pill warn", title: a.present ? "here" : a.absence,
            text: a.present ? a.name : `${a.name}: ${a.absence}` })))]] : []),
        ["Roles", h("div", { class: "chips" }, data.roles.map((r) => h("span", { class: "chip", text: r })))],
      ]);
      if (!data.socket) fill(mcp, h("p", { class: "hint", text: "Its socket and how an agent connects are shown to an administrator." }));
      else fill(mcp,
        h("div", {}, h("div", { class: "label", text: "Socket" }), copyLine(data.socket, "the socket's path")),
        h("div", {}, h("button", { class: "btn small", type: "button", onclick: () => go("/admin/configuration") },
          icon("sliders", 15), "Agent configuration", icon("arrowRight", 14))),
        h("p", { class: "hint", text: "The socket's file permissions are its only guard: any process of this user can connect." }));
      const resources = data.resources;
      if (!resources) return;
      const { values, memory: free } = resources;
      kv(limits, [
        ...RESOURCES.filter((r) => !r.ghidra || resources.processes !== undefined).map(({ key, label, show }) => [label,
          show(values[key].value) + (values[key].value === values[key].standard ? "" : `, standard ${show(values[key].standard)}`)]),
      ]);
      const ceiling = resourceCeiling((key) => values[key].value);
      fill(change,
        resources.processes !== undefined && free && ceiling > free.total
          ? h("p", { class: "hint", text: ceilingText(ceiling, free, values.reserve.value) }) : null,
        can("console.manage")
          ? h("button", { class: "btn small", type: "button", onclick: () => editResources(resources) }, icon("pencil", 15), "Change") : null);
    }
    return { root, update };
  }

  render();
})();
