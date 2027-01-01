// Takes frames of the desktop edition (the one with tabs), run from a copy of its sources: node shoot-desktop.mjs LANG
// BYTERIPPER_DESKTOP the copy's desktop/, BYTERIPPER_ELECTRON the Electron to run it, FILM and STEPS as in shoot.mjs.
// A window is several pages (title and menus, toolbar, tabs, the tab's own page): each is taken and laid at its place.
import { spawn, execFileSync } from "node:child_process"; import fs from "node:fs"; import path from "node:path";
const lang = process.argv[2] ?? "ru", here = import.meta.dirname, out = path.join(here, "..", "shots", process.env.FILM, lang); fs.mkdirSync(out, { recursive: true });
const media = fs.realpathSync(path.join(here, "..", "media")), prof = fs.mkdtempSync(path.join(media, "brshot-")), port = lang === "ru" ? 9381 : 9382, sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const app = spawn(process.env.BYTERIPPER_ELECTRON, [".", `--remote-debugging-port=${port}`, `--lang=${lang}`, "-AppleLanguages", `(${lang})`, "--force-device-scale-factor=2", "--disable-features=MacWebContentsOcclusion", "--disable-backgrounding-occluded-windows", "--disable-renderer-backgrounding", "--host-resolver-rules=MAP *.posthog.com 127.0.0.1:9"], { cwd: process.env.BYTERIPPER_DESKTOP, env: { ...process.env, BYTERIPPER_PROFILE: prof, BYTERIPPER_TITLED: "1" }, stdio: "ignore" });
const list = async () => { try { return (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).filter((t) => t.type === "page"); } catch { return []; } };
const pages = new Map();
// A page by its target id, with its own calls: cdp, js, and what it says of an intercepted drag.
const attach = async (t) => { if (pages.has(t.id)) return pages.get(t.id); const ws = new WebSocket(t.webSocketDebuggerUrl); await new Promise((r) => (ws.onopen = r)); let id = 0; const wait = new Map(), p = { id: t.id, url: t.url };
  ws.onmessage = (m) => { const d = JSON.parse(m.data); if (d.id) { wait.get(d.id)?.(d); wait.delete(d.id); } else if (d.method === "Input.dragIntercepted") p.drag = d.params.data; };
  p.cdp = (method, params = {}) => new Promise((r, j) => { const late = setTimeout(() => j(new Error(method + ": no answer from " + t.url)), 15000); wait.set(++id, (d) => { clearTimeout(late); d.error ? j(new Error(method + ": " + d.error.message)) : r(d.result); }); ws.send(JSON.stringify({ id, method, params })); });
  p.js = async (e) => (await p.cdp("Runtime.evaluate", { expression: e, awaitPromise: true, returnByValue: true })).result.value;
  await p.cdp("Emulation.setEmulatedMedia", { features: [{ name: "prefers-color-scheme", value: "dark" }] }); await sleep(400); pages.set(t.id, p); return p; }; // the wait: a page that has just come is drawn light for a moment
// The window's parts, of those that are shown.
let second = new Set();
const parts = async (n = 1) => { const r = { tabs: [] }; for (const t of await list()) { if (!/^(file|app):/.test(t.url)) continue; if (/tabstrip\.html|part=/.test(t.url) && second.has(t.id) !== (n === 2)) continue; const p = await attach(t); p.url = t.url; if (/part=head/.test(t.url)) r.head = p; else if (/part=toolbar/.test(t.url)) r.bar = p; else if (/tabstrip\.html/.test(t.url)) r.strip = p; else { p.shown = (await p.js("document.visibilityState")) === "visible"; p.title = t.title; r.tabs.push(p); if (p.shown) r.page = p; } }
  // Under a drag the tab it came from stays in the window below the one that came forward: the page is the selected tab's.
  const chosen = r.strip && (await r.strip.js("(document.querySelector('.tab.selected,.tab[aria-selected=true]')||{}).textContent?.trim()")); r.page = r.tabs.find((p) => chosen && p.title.includes(chosen)) ?? r.page; r.chosen = chosen; return r; };
// From here on, strips and toolbars that appear are the second window's.
const split = async () => { const was = new Set((await list()).map((t) => t.id)); return async () => { second = new Set((await list()).filter((t) => !was.has(t.id)).map((t) => t.id)); }; };
// A window of one tab hides its strip.
const shot = async (n, win = 1) => { const r = await parts(win), a = [], f = []; let y = 0, i = 0; for (const k of ["head", "bar", "strip", "page"]) { const p = r[k]; if (!p) continue; const h = await p.js("innerHeight"); if (!h) continue; if (k === "strip" && (await p.js("document.querySelectorAll('.tab').length")) < 2) continue; const file = path.join(prof, k + ".png"); fs.writeFileSync(file, Buffer.from((await p.cdp("Page.captureScreenshot", { format: "png" })).data, "base64")); a.push("-i", file); f.push([i++, y]); y += h; }
  execFileSync("/usr/local/bin/ffmpeg", ["-v", "error", "-y", ...a, "-filter_complex", f.map(([i]) => `[${i}]scale=2560:-1[s${i}]`).join(";") + ";" + f.map(([i]) => `[s${i}]`).join("") + (f.length > 1 ? `vstack=${f.length}` : "null"), "-frames:v", "1", path.join(out, n + ".png")]); console.log("shot", n, y); };
// A shoot that hangs ends by itself, and takes its window with it.
setTimeout(() => { console.log("too long"); app.kill(); process.exit(1); }, +(process.env.LIMIT ?? 90) * 1000).unref();
const clicks = {};
try { for (let i = 0; i < 80 && !(await list()).some((t) => /^app:.*index\.html$/.test(t.url)); i++) await sleep(250); await sleep(3000);
  await (await import(process.env.STEPS)).default({ parts, split, shot, sleep, lang, clicks, files: path.join(media, "..", "dumps", "drag", lang) }); fs.writeFileSync(path.join(out, "clicks.json"), JSON.stringify(clicks));
} finally { app.kill(); await sleep(900); fs.rmSync(prof, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); }
process.exit(0);
