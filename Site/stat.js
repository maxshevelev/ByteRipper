// The site's statistics: page views, films watched, downloads. No cookie and nothing stored in the visitor's browser; PostHog counts visitors by a hash that changes every day.
// Loaded by every page after the page itself. The SDK (posthog.js, from this site) sends nothing for known robots and for browsers driven by a program.
(() => {
  const TOKEN = "phc_"; // the app's PostHog project; empty: nothing is loaded or sent
  const me = document.currentScript, lang = document.documentElement.lang, say = [];
  // ?nostat=1 leaves the author's own browser out of the numbers, ?nostat=0 puts it back.
  const q = new URLSearchParams(location.search).get("nostat"); let out = false;
  try { if (q === "1") localStorage.setItem("nostat", "1"); if (q === "0") localStorage.removeItem("nostat"); out = !!localStorage.getItem("nostat"); } catch {}
  if (!TOKEN || out || location.hostname !== "maxshevelev.github.io" || navigator.webdriver) return;
  const send = (name, props) => (window.posthog?.__loaded ? posthog.capture(name, props) : say.push([name, props]));
  // A film counts as watched by how far it really played: skipping ahead does not add to it.
  const watch = (v, place) => {
    let film, played, last, told;
    const name = () => /([a-z]+)-[a-z]{2}\.mp4/.exec(v.currentSrc)?.[1];
    v.addEventListener("play", () => { if (film !== v.currentSrc) { film = v.currentSrc; played = 0; told = 0; last = v.currentTime; send("film_started", { film: name(), place }); } });
    v.addEventListener("seeking", () => { last = null; });
    v.addEventListener("timeupdate", () => {
      const t = v.currentTime; if (film !== v.currentSrc || v.seeking) return;
      if (last !== null && t > last && t - last < 2) played += t - last; last = t;
      for (const p of [25, 50, 75, 95]) if (p > told && (100 * played) / v.duration >= p) { told = p; send("film_watched", { film: name(), place, percent: p }); }
    });
  };
  for (const [id, place] of [["v", "front"], ["fv", "dialog"], ["av", "page"]]) { const v = document.getElementById(id); if (v) watch(v, place); }
  document.addEventListener("click", (e) => {
    const a = e.target.closest?.("a"); if (!a) return;
    const to = a.dataset.dl ?? (/ByteRipperWeb\/releases/.test(a.href) ? "portable" : a.href === "https://maxshevelev.github.io/ByteRipperWeb/" ? "browser" : null);
    if (to) send("download_clicked", { to });
  });
  const s = document.createElement("script"); s.src = new URL("posthog.js", me.src); s.async = true;
  s.onload = () => posthog.init(TOKEN, {
    api_host: "https://eu.i.posthog.com", cookieless_mode: "always", person_profiles: "never", respect_dnt: true,
    capture_pageview: true, capture_pageleave: true, autocapture: false, capture_dead_clicks: false, rageclick: false, enable_heatmaps: false, capture_performance: false, capture_exceptions: false,
    disable_session_recording: true, disable_surveys: true, disable_product_tours: true, disable_conversations: true, disable_web_experiments: true, advanced_disable_flags: true, disable_external_dependency_loading: true,
    loaded: (p) => { p.register({ edition: "site", site_language: lang }); for (const x of say.splice(0)) p.capture(...x); },
  });
  document.head.append(s);
})();
