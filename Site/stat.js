// The site's statistics: page views, films watched, downloads. No cookie and nothing stored in the visitor's browser: the identifier lives as long as the open page. PostHog finds the approximate location (country, city) by the IP address and does not keep the address. (Its own cookieless mode drops the address before the country is found.)
// Loaded by every page after the page itself. The SDK (posthog.js, from this site) sends nothing for known robots and for browsers driven by a program.
(() => {
  const TOKEN = "phc_oAgeUoiUcPhX7ETgzCFYx3FRpREqwWgi4WcDcap9AJoY"; // the app's PostHog project; empty: nothing is loaded or sent
  const me = document.currentScript, lang = document.documentElement.lang, say = [];
  // ?nostat=1 leaves the author's own browser out of the numbers, ?nostat=0 puts it back.
  const params = new URLSearchParams(location.search), q = params.get("nostat"); let out = false;
  try { if (q === "1") localStorage.setItem("nostat", "1"); if (q === "0") localStorage.removeItem("nostat"); out = !!localStorage.getItem("nostat"); } catch {}
  // The front page sends a browser on to its language and says in ?from= where the visitor came from; the address is put right at once.
  const from = /^[\w.:-]{1,100}$/.exec(params.get("from") ?? "")?.[0];
  if (params.has("from")) { params.delete("from"); history.replaceState(null, "", location.pathname + (params.size ? "?" + params : "") + location.hash); }
  if (!TOKEN || out || location.hostname !== "maxshevelev.github.io" || navigator.webdriver) return;
  // A visit starts on a page that was not opened from another page of the site.
  let entry = true; try { const r = new URL(document.referrer); entry = !!from || !(r.host === location.host && r.pathname.startsWith("/ByteRipper/")); } catch {}
  const send = (name, props) => (window.posthog?.__loaded ? posthog.capture(name, props) : say.push([name, props]));
  // A film counts as watched by how far it really played: skipping ahead does not add to it.
  const watch = (v, place) => {
    let film, played, last, told;
    const name = () => /([a-z]+)(?:-voice)?-[a-z]{2}\.mp4/.exec(v.currentSrc)?.[1];
    v.addEventListener("play", () => { if (film !== v.currentSrc) { film = v.currentSrc; played = 0; told = 0; last = v.currentTime; send("film_started", { film: name(), place }); } });
    v.addEventListener("seeking", () => { last = null; });
    v.addEventListener("timeupdate", () => {
      const t = v.currentTime; if (film !== v.currentSrc || v.seeking) return;
      if (last !== null && t > last && t - last < 2) played += t - last; last = t;
      for (const p of [25, 50, 75, 95]) if (p > told && (100 * played) / v.duration >= p) { told = p; send("film_watched", { film: name(), place, percent: p }); }
    });
  };
  for (const [id, place] of [["v", "front"], ["fv", "dialog"], ["cv", "card"]]) { const v = document.getElementById(id); if (v) watch(v, place); }
  document.addEventListener("click", (e) => {
    const a = e.target.closest?.("a"); if (!a) return;
    const to = a.dataset.dl ?? (/ByteRipperWeb\/releases/.test(a.href) ? "portable" : a.href === "https://maxshevelev.github.io/ByteRipperWeb/" ? "browser" : null);
    if (to) send("download_clicked", { to });
  });
  const s = document.createElement("script"); s.src = new URL("posthog.js", me.src); s.async = true;
  s.onload = () => posthog.init(TOKEN, {
    api_host: "https://eu.i.posthog.com", persistence: "memory", person_profiles: "never", respect_dnt: true,
    capture_pageview: true, capture_pageleave: true, autocapture: false, capture_dead_clicks: false, rageclick: false, enable_heatmaps: false, capture_performance: false, capture_exceptions: false,
    disable_session_recording: true, disable_surveys: true, disable_product_tours: true, disable_conversations: true, disable_web_experiments: true, advanced_disable_flags: true, disable_external_dependency_loading: true,
    before_send: (e) => { if (e && from) { e.properties.$referring_domain = from === "direct" ? "$direct" : from; e.properties.$referrer = from === "direct" ? "$direct" : "https://" + from + "/"; } return e; },
    loaded: (p) => { p.register({ edition: "site", site_language: lang, entry }); for (const x of say.splice(0)) p.capture(...x); },
  });
  document.head.append(s);
})();
