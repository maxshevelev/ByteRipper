// The site of a person's own account. No framework: DOM calls, and every text
// set as text, whoever wrote it. What it shows comes from /site/v1.
"use strict";

(() => {
  const T = window.siteTexts;
  const app = document.getElementById("app"), says = document.getElementById("says");
  let me = null, drawn = 0;

  // ---------- DOM ----------

  function h(tag, props, ...children) {
    const el = document.createElement(tag);
    for (const [key, value] of Object.entries(props || {})) {
      if (value === undefined || value === null || value === false) continue;
      if (key.startsWith("on")) el.addEventListener(key.slice(2), value);
      else if (key === "class") el.className = value;
      else if (key === "value") el.value = value;
      else el.setAttribute(key, value === true ? "" : value);
    }
    el.append(...children.flat(Infinity).filter((c) => c !== undefined && c !== null && c !== false));
    return el;
  }

  let silence;
  function say(text) {
    clearTimeout(silence);
    says.textContent = text;
    silence = setTimeout(() => { says.textContent = ""; }, 4000);
  }

  // ---------- The server ----------

  class Refusal extends Error {
    constructor(status, message, code, wait) { super(message); Object.assign(this, { status, code, wait }); }
  }

  async function call(method, path, body) {
    let response, data = {};
    try {
      response = await fetch(`/site/v1/${path}`, {
        method, credentials: "same-origin", cache: "no-store",
        ...(method === "GET" ? {} : { headers: { "content-type": "application/json" }, body: JSON.stringify(body || {}) }),
      });
      data = await response.json();
    } catch { if (!response || response.ok) throw new Refusal(0, T.noAnswer); }
    if (response.ok) return data;
    throw new Refusal(response.status, data.error || T.noAnswer, data.code, Number(response.headers.get("retry-after")) || 0);
  }

  // A session that has ended leads back to signing in, wherever it shows.
  function lost(error) {
    if (error.status === 401 && me) { signIn(T.ended); return true; }
    if (error.code === "password_must_change") { me = { ...me, must_change_password: true }; firstPassword(); return true; }
    return false;
  }
  const words = (error) => (error.status === 429 && error.wait ? T.signIn.wait(error.wait) : error.message);

  // A form: its fields, one button, what went wrong beside it.
  function form(fields, button, work, props) {
    const error = h("p", { class: "error", role: "alert" }), go = h("button", { class: "main", type: "submit" }, button);
    return h("form", { ...props, onsubmit: async (event) => {
      event.preventDefault();
      go.disabled = true;
      error.textContent = "";
      try { await work(event.target); } catch (e) { if (!lost(e)) error.textContent = words(e); }
      go.disabled = false;
    } }, fields, error, h("div", {}, go));
  }

  function field(label, props, hint) {
    const input = h("input", { required: true, ...props });
    return { input, label: h("label", {}, label, input, hint && h("span", { class: "hint" }, hint)) };
  }

  // ---------- Amounts and times ----------

  const number = (n) => new Intl.NumberFormat(T.language).format(n || 0);
  function size(bytes) {
    const units = ["B", "KB", "MB", "GB", "TB"];
    let n = bytes || 0, at = 0;
    while (n >= 1024 && at < units.length - 1) { n /= 1024; at += 1; }
    return `${new Intl.NumberFormat(T.language, { maximumFractionDigits: n < 10 && at > 1 ? 1 : 0 }).format(n)} ${units[at]}`;
  }
  const when = (text) => new Date(text).toLocaleString(undefined, { dateStyle: "medium", timeStyle: "short" });
  const refusals = (refused) => Object.values(refused || {}).reduce((sum, n) => sum + n, 0);
  // An account's token is "login/device": here the login is always one's own.
  const device = (name) => name.slice(name.indexOf("/") + 1);

  // ---------- Dialogs ----------

  function dialog(title, ...rest) {
    const id = `t${Date.now()}`;
    const box = h("dialog", { "aria-labelledby": id, onclose: () => box.remove() }, h("h2", { id }, title), rest);
    document.body.append(box);
    box.showModal();
    return box;
  }

  function ask(title, text, button, work, { keep = T.cancel, more } = {}) {
    const error = h("p", { class: "error", role: "alert" });
    const go = h("button", { class: "danger", onclick: async () => {
      go.disabled = true;
      try { await work(); box.close(); } catch (e) {
        if (lost(e)) return box.close();
        error.textContent = words(e);
        go.disabled = false;
      }
    } }, button);
    const box = dialog(title, h("p", {}, text), more, error,
      h("div", { class: "buttons" }, h("button", { onclick: () => box.close() }, keep), go));
  }

  function copyable(label, value) {
    const input = h("input", { readonly: true, value, onfocus: () => input.select() });
    return h("label", {}, label, h("span", { class: "copyable" }, input, h("button", { type: "button", onclick: async () => {
      try { await navigator.clipboard.writeText(value); say(T.tokens.copied); } catch { input.focus(); say(T.tokens.cannotCopy); }
    } }, T.tokens.copy)));
  }

  function secret(name, value) {
    const box = dialog(T.tokens.secretTitle(name), h("p", {}, T.tokens.secretText), copyable(T.tokens.secret, value),
      copyable(T.tokens.server, location.origin), h("p", { class: "muted" }, T.tokens.how),
      h("div", { class: "buttons" }, h("button", { class: "main", onclick: () => box.close() }, T.tokens.done)));
  }

  // ---------- Signing in ----------

  const brand = () => h("div", { class: "brand" }, h("img", { src: "/assets/icon.png", alt: "" }), T.brand);

  function alone(title, ...rest) {
    drawn += 1;
    document.querySelectorAll("dialog").forEach((d) => d.close());
    document.title = `${title} – ${T.brand}`;
    app.replaceChildren(h("div", { class: "narrow" }, brand(), h("main", { class: "card" }, h("h1", {}, title), rest)));
    app.querySelector("input")?.focus();
  }

  function signIn(note) {
    me = null;
    const login = field(T.signIn.login, { autocomplete: "username", autocapitalize: "none", spellcheck: "false" });
    const password = field(T.signIn.password, { type: "password", autocomplete: "current-password" });
    alone(T.signIn.title, h("p", { class: "muted" }, note || T.signIn.text), form([login.label, password.label], T.signIn.button, async () => {
      try { me = await call("POST", "sign-in", { login: login.input.value, password: password.input.value }); } catch (e) {
        password.input.value = "";
        throw e.status === 401 ? new Refusal(0, T.signIn.wrong) : e;
      }
      start();
    }), h("p", { class: "muted" }, T.signIn.kept));
  }

  function passwordForm(oldLabel, done) {
    const old = field(oldLabel, { type: "password", autocomplete: "current-password" });
    const next = field(T.password.new, { type: "password", autocomplete: "new-password", minlength: 10 }, T.password.rule);
    const again = field(T.password.repeat, { type: "password", autocomplete: "new-password" });
    return form([h("input", { type: "text", autocomplete: "username", value: me.login, readonly: true, hidden: true }), old.label, next.label, again.label],
      T.password.button, async (el) => {
        if (next.input.value !== again.input.value) throw new Refusal(0, T.password.differ);
        try { me = await call("POST", "password", { old: old.input.value, new: next.input.value }); } catch (e) {
          throw e.code === "wrong_password" ? new Refusal(0, T.password.wrong) : e;
        }
        el.reset();
        say(T.password.done);
        await done();
      });
  }

  function firstPassword() {
    alone(T.password.first, h("p", { class: "muted" }, T.password.firstText), passwordForm(T.password.temporary, () => { start(); return offerToRevoke(); }),
      h("div", {}, h("button", { onclick: signOut }, T.signIn.out)));
  }

  async function signOut() {
    try { await call("POST", "sign-out"); } catch (e) { if (e.status !== 401) return say(words(e)); }
    signIn();
  }

  // ---------- The frame ----------

  const pages = { tokens: showTokens, usage: showUsage, records: showRecords, profile: showProfile };
  const current = () => { const page = location.pathname.slice(1); return page in pages ? page : "tokens"; };

  function start() {
    if (me.must_change_password) return firstPassword();
    open(current());
  }

  function open(page) {
    drawn += 1;
    document.title = `${T.pages[page]} – ${T.brand}`;
    const main = h("main", { tabindex: "-1" }, h("div", {}, h("h1", {}, T.pages[page]), T[page].text && h("p", { class: "muted" }, T[page].text)));
    app.replaceChildren(h("header", {}, h("div", { class: "bar" }, brand(),
      h("nav", {}, Object.keys(pages).map((p) => h("a", { href: `/${p}`, "aria-current": p === page && "page", onclick: (event) => {
        if (event.metaKey || event.ctrlKey || event.shiftKey) return;
        event.preventDefault();
        history.pushState(null, "", `/${p}`);
        open(p);
        app.querySelector("main").focus();
      } }, T.pages[p]))),
      h("div", { class: "who" }, h("span", { class: "muted" }, me.name), h("button", { onclick: signOut }, T.signIn.out)))), main);
    const body = h("div", {}), mine = drawn;
    main.append(body);
    // What the page shows is asked for anew each time; an answer that comes
    // after another page was opened is dropped.
    async function load() {
      body.className = "";
      body.replaceChildren(h("p", { class: "muted" }, T.loading));
      try {
        const cards = await pages[page](load);
        if (mine === drawn) body.replaceWith(...cards);
      } catch (e) {
        if (mine !== drawn || lost(e)) return;
        body.className = "card";
        body.replaceChildren(h("p", { class: "error", role: "alert" }, words(e)), h("button", { onclick: load }, T.again));
      }
    }
    load();
  }
  const reopen = () => open(current());
  window.addEventListener("popstate", () => { if (me && !me.must_change_password) reopen(); });

  // ---------- Pages ----------

  // Each cell carries its heading, which a narrow window shows beside it.
  const table = (heads, rows) => rows.forEach((row) => [...row.children].forEach((cell, at) => heads[at] && cell.setAttribute("data-label", heads[at]))) || h("div", { class: "scroll" },
    h("table", {}, h("thead", {}, h("tr", {}, heads.map((t) => h("th", { scope: "col" }, t)))), h("tbody", {}, rows)));

  async function showTokens() {
    const [{ tokens, most }, usage] = await Promise.all([call("GET", "tokens"), call("GET", "usage")]);
    const live = tokens.filter((t) => !t.revoked), revoked = tokens.filter((t) => t.revoked);
    const read = Object.fromEntries(usage.tokens.map((t) => [t.id, t.today ? t.today.bytes : 0]));
    const row = (t) => h("tr", {}, h("td", { class: "name" }, device(t.name), !t.revoked && !t.renewable && h("div", { class: "hint" }, T.tokens.inside)),
      h("td", {}, when(t.created)), h("td", {}, t.last_used ? when(t.last_used) : T.tokens.never), h("td", {}, size(read[t.id])),
      h("td", { class: "acts" }, t.revoked ? h("span", { class: "muted" }, T.tokens.revoked) : [
        t.renewable && h("button", { onclick: () => ask(T.tokens.renewTitle(device(t.name)), T.tokens.renewText, T.tokens.renew, async () => {
          const made = await call("POST", `tokens/${encodeURIComponent(t.id)}/rotate`);
          reopen();
          secret(device(t.name), made.secret);
        }) }, T.tokens.renew),
        h("button", { class: "danger", onclick: () => ask(T.tokens.revokeTitle(device(t.name)), T.tokens.revokeText, T.tokens.revoke, async () => {
          await call("POST", `tokens/${encodeURIComponent(t.id)}/revoke`);
          reopen();
        }) }, T.tokens.revoke)]));
    const heads = [T.tokens.device, T.tokens.made, T.tokens.used, T.tokens.today, ""];
    const name = field(T.tokens.name, { maxlength: 40, placeholder: T.tokens.example, autocomplete: "off" });
    const making = form([name.label], T.tokens.create, async () => {
      const made = await call("POST", "tokens", { name: name.input.value });
      reopen();
      secret(device(made.name), made.secret);
    });
    return [
      h("section", { class: "card" }, h("h2", {}, T.tokens.make), live.length < most ? making : h("p", {}, T.tokens.full)),
      h("section", { class: "card" }, h("div", { class: "row" }, h("h2", {}, T.tokens.list), h("span", { class: "muted" }, T.tokens.count(live.length, most))),
        live.length ? table(heads, live.map(row)) : h("p", { class: "muted" }, T.tokens.none),
        revoked.length > 0 && h("details", {}, h("summary", {}, T.tokens.showRevoked(revoked.length)), table(heads, revoked.map(row)))),
    ];
  }

  async function showUsage() {
    const usage = await call("GET", "usage"), today = usage.today || {}, limit = (key) => usage.limits[key].value;
    const tile = (label, value, most, foot) => h("section", { class: "card" }, h("div", { class: "muted" }, label), h("div", { class: "value" }, value),
      most && h("progress", { max: most[1], value: Math.min(most[0] || 0, most[1]), "aria-label": label }), h("div", { class: "muted" }, foot));
    const next = new Date();
    next.setUTCHours(24, 0, 0, 0);
    const cells = (d) => [h("td", {}, number(d.requests)), h("td", {}, size(d.bytes)), h("td", {}, number(d.reports)), h("td", {}, number(refusals(d.refused)))];
    const sum = (t) => t.days.reduce((all, d) => ({ requests: all.requests + d.requests, bytes: all.bytes + d.bytes, reports: all.reports + d.reports,
      refused: { all: all.refused.all + refusals(d.refused) } }), { requests: 0, bytes: 0, reports: 0, refused: { all: 0 } });
    const heads = [T.usage.dayRequests, T.usage.dayBytes, T.usage.dayReports, T.usage.dayRefused];
    const who = (t) => (t.id === "site" ? T.usage.site : !t.name ? T.usage.gone : t.revoked ? `${device(t.name)} (${T.usage.revoked})` : device(t.name));
    return [
      h("div", { class: "tiles" },
        tile(T.usage.bytes, size(today.bytes), [today.bytes, limit("bytes")], T.usage.of(size(limit("bytes")))),
        tile(T.usage.reports, number(today.reports), [today.reports, limit("reports")], T.usage.of(number(limit("reports")))),
        tile(T.usage.requests, number(today.requests), null, T.usage.perMinute(number(limit("requests")))),
        tile(T.usage.refused, number(refusals(today.refused)), null, T.usage.refusedText)),
      h("p", { class: "muted" }, T.usage.anew(next.toLocaleTimeString(undefined, { timeStyle: "short" }))),
      ...(usage.days.length ? [
        h("section", { class: "card" }, h("h2", {}, `${T.usage.byToken}, ${T.usage.total}`),
          table([T.usage.token, ...heads], usage.tokens.map((t) => h("tr", {}, h("td", { class: "name" }, who(t)), cells(sum(t)))))),
        h("section", { class: "card" }, h("h2", {}, T.usage.days),
          table([T.usage.day, ...heads], usage.days.map((d) => h("tr", {}, h("td", {}, d.day), cells(d))))),
      ] : [h("section", { class: "card" }, h("p", { class: "muted" }, T.usage.none))]),
    ];
  }

  async function showRecords() {
    const [issues, tickets] = await Promise.all([call("GET", "issues"), call("GET", "tickets")]);
    const R = T.records, state = (s) => R.states[s] || s;
    const said = (pairs) => h("dl", { class: "said" }, pairs.filter(([, text]) => text).map(([label, text]) => h("div", {}, h("dt", {}, label), h("dd", {}, text))));
    // A record's texts are asked for when it is opened.
    const entry = (title, at, s, path, show) => {
      const inside = h("div", {}), error = (e) => inside.replaceChildren(h("p", { class: "error", role: "alert" }, words(e)));
      let asked = false;
      return h("details", { ontoggle: async (event) => {
        if (!event.target.open || asked) return;
        asked = true;
        inside.replaceChildren(h("p", { class: "muted" }, T.loading));
        try { inside.replaceChildren(...show(await call("GET", path))); } catch (e) { asked = false; if (!lost(e)) error(e); }
      } }, h("summary", {}, h("span", { class: "state" }, state(s)), title, " ", h("span", { class: "muted" }, when(at))), inside);
    };
    const part = ({ rows, all }, make) => [h("div", {}, rows.map(make)), all > rows.length && h("p", { class: "muted" }, R.newest(rows.length, all))];
    // The closed ones are folded away, with their number.
    const list = (title, open, make, none, allClosed) => h("section", { class: "card" }, h("h2", {}, title),
      ...(open.rows.length ? part(open, make) : [h("p", { class: "muted" }, open.closed.all ? allClosed : none)]),
      open.closed.all > 0 && h("details", { class: "closed" }, h("summary", {}, R.closed(open.closed.all)), ...part(open.closed, make)));
    const who = (own) => (own ? R.own : R.other);
    return [
      list(R.issues, issues, (i) => entry(h("code", {}, i.tool), i.at, i.status, `issues/${encodeURIComponent(i.id)}`, (full) => [
        said([[R.resolution, full.resolution], [R.expected, full.expected], [R.sent, full.arguments], [R.answered, full.answer], [R.note, full.note], [R.module, full.module]])]), R.noIssues, R.issuesClosed),
      list(R.tickets, tickets, (t) => entry(`${t.name || t.module.slice(0, 12)}, ${R.remarks(t.remarks)}`, t.opened, t.state, `tickets/${encodeURIComponent(t.module)}`, (full) => [
        full.left_out > 0 && h("p", { class: "muted" }, R.leftOut(full.left_out)),
        said([[R.module, full.module], ...full.shown.flatMap((r) => [
          [[who(r.own), r.function || r.address, state(r.severity), state(r.status)].filter(Boolean).join(" · "), r.text],
          ...r.thread.map((a) => [[who(a.own), when(a.at), a.status && state(a.status)].filter(Boolean).join(" · "), a.text || (a.status && state(a.status))])])])].filter(Boolean)), R.noTickets, R.ticketsClosed),
    ];
  }

  async function liveTokens() { return (await call("GET", "tokens")).tokens.filter((t) => !t.revoked); }
  async function revokeAll(tokens) { for (const t of tokens) await call("POST", `tokens/${encodeURIComponent(t.id)}/revoke`); }

  // After a change of password. The password is changed whatever becomes of
  // this: a list that does not come is no error of the change.
  async function offerToRevoke() {
    const left = await liveTokens().catch(() => []);
    if (left.length) ask(T.revokeAll.title, T.revokeAll.text(left.length), T.revokeAll.button, async () => {
      await revokeAll(left);
      reopen();
      say(T.revokeAll.done);
    }, { keep: T.revokeAll.keep });
  }

  async function showProfile() {
    const live = await liveTokens(), P = T.profile;
    const name = field(P.name, { maxlength: 60, value: me.name, autocomplete: "name" });
    const too = h("input", { type: "checkbox" });
    return [
      h("section", { class: "card" }, h("dl", { class: "said" }, h("div", {}, h("dt", {}, P.login), h("dd", {}, me.login)),
        h("div", {}, h("dt", {}, P.level), h("dd", {}, P.levels[me.level] || me.level))),
        form([name.label], P.save, async () => { me = await call("POST", "profile", { name: name.input.value }); reopen(); say(P.saved); })),
      h("section", { class: "card" }, h("h2", {}, T.password.title), h("p", { class: "muted" }, T.password.text), passwordForm(T.password.old, offerToRevoke)),
      h("section", { class: "card" }, h("h2", {}, P.everywhere), h("p", { class: "muted" }, P.everywhereText),
        h("button", { class: "danger", onclick: () => ask(`${P.everywhere}?`, P.everywhereText, P.everywhereButton, async () => {
          if (too.checked) await revokeAll(await liveTokens());
          await call("POST", "sign-out-everywhere");
          signIn();
        }, { more: live.length > 0 && h("label", { class: "check" }, too, P.everywhereRevoke(live.length)) }) }, P.everywhereButton)),
    ];
  }

  // ---------- Start ----------

  document.documentElement.lang = T.language;
  call("GET", "me").then((found) => { me = found; start(); }, (e) => {
    if (e.status === 401) return signIn();
    alone(T.brand, h("p", { class: "error", role: "alert" }, words(e)), h("div", {}, h("button", { onclick: () => location.reload() }, T.again)));
  });
})();
