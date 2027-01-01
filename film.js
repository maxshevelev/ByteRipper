// On a phone or a tablet a film plays in full screen from its start, and a swipe down closes it. The front page's own animation (#v) stays where it is.
{
  const iPhone = /iPhone|iPod/.test(navigator.userAgent), full = () => document.fullscreenElement ?? document.webkitFullscreenElement;
  if (document.documentElement.classList.contains("touch")) for (const id of ["fv", "cv"]) {
    const v = document.getElementById(id); if (!v) continue;
    const dlg = id === "fv" ? v.closest("dialog") : null; let on = false, from = null;
    const shut = () => { on = false; v.style.touchAction = ""; if (dlg?.open) dlg.close(); else { v.pause(); v.dispatchEvent(new Event("shut")); } };
    // The iPhone opens its own full screen player for a video that is not marked as inline, and closes it by a swipe itself.
    v.removeAttribute("playsinline");
    if (iPhone) { v.addEventListener("webkitendfullscreen", () => { if (v.webkitPresentationMode !== "picture-in-picture") shut(); }); continue; }
    v.addEventListener("play", async () => { if (full()) return; try { await (v.requestFullscreen ?? v.webkitRequestFullscreen).call(v); } catch {} });
    for (const n of ["fullscreenchange", "webkitfullscreenchange"]) document.addEventListener(n, () => { if (full() === v) { on = true; v.style.touchAction = "none"; } else if (on) shut(); });
    v.addEventListener("touchstart", (e) => { from = e.touches.length === 1 ? e.touches[0] : null; }, { passive: true });
    v.addEventListener("touchmove", (e) => {
      if (!from || e.touches.length > 1 || !(on || dlg)) return;
      const y = e.touches[0].clientY - from.clientY, x = Math.abs(e.touches[0].clientX - from.clientX);
      if (y < 80 || y < 2 * x) return;
      from = null; if (on) (document.exitFullscreen ?? document.webkitExitFullscreen).call(document); else shut();
    }, { passive: true });
  }
}
