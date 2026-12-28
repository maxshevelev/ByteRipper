// Drives the built web edition in headless Chrome and takes frames. node shoot.mjs LANG
import { spawn } from "node:child_process"; import http from "node:http"; import fs from "node:fs"; import path from "node:path"; import os from "node:os";
const lang = process.argv[2] ?? "ru", here = import.meta.dirname, dist = process.env.BYTERIPPERWEB_DIST ?? path.join(here, "../../../ByteRipperWeb/dist");
const out = path.join(here, "..", "shots", process.env.FILM ?? "", lang); fs.mkdirSync(out, { recursive: true });
const mime = { ".html": "text/html", ".js": "text/javascript", ".css": "text/css", ".png": "image/png", ".wasm": "application/wasm", ".svg": "image/svg+xml" };
const srv = http.createServer((q, r) => { let p = decodeURIComponent(q.url.split("?")[0]).replace("/ByteRipperWeb", ""); if (p === "/" || p === "") p = "/index.html";
  if (p.startsWith("/demo/")) return fs.createReadStream(path.join(here, path.basename(p))).on("error", () => { r.writeHead(404); r.end(); }).pipe(r);
  fs.readFile(path.join(dist, path.normalize(p)), (e, d) => { r.writeHead(e ? 404 : 200, { "content-type": mime[path.extname(p)] ?? "application/octet-stream" }); r.end(d); }); }).listen(0, "127.0.0.1");
await new Promise((r) => srv.once("listening", r)); const port = srv.address().port;
// The profile holds the opened dumps; on the HDD when Site/media links there, to spare the small system disk.
const media = path.join(import.meta.dirname, "..", "media"), prof = fs.mkdtempSync(path.join(fs.existsSync(media) ? fs.realpathSync(media) : os.tmpdir(), "brshot-"));
const chrome = spawn("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", ["--headless=new", `--user-data-dir=${prof}`, "--remote-debugging-port=0", "--window-size=1440,900", `--lang=${lang}`, "--no-first-run", "--host-resolver-rules=MAP *.posthog.com 127.0.0.1:9", "about:blank"], { stdio: "ignore" });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
try {
  let f; for (let i = 0; i < 80 && !f; i++) { await sleep(150); try { f = fs.readFileSync(path.join(prof, "DevToolsActivePort"), "utf8").split("\n")[0]; } catch {} }
  const t = (await (await fetch(`http://127.0.0.1:${f}/json`)).json()).find((x) => x.type === "page");
  const ws = new WebSocket(t.webSocketDebuggerUrl); await new Promise((r) => (ws.onopen = r));
  let id = 0; const wait = new Map(); ws.onmessage = (m) => { const d = JSON.parse(m.data); if (d.id) { wait.get(d.id)(d); wait.delete(d.id); } };
  const cdp = (method, params = {}) => new Promise((r, j) => { wait.set(++id, (d) => d.error ? j(new Error(method + ": " + d.error.message)) : r(d.result)); ws.send(JSON.stringify({ id, method, params })); });
  const js = async (e) => (await cdp("Runtime.evaluate", { expression: e, awaitPromise: true, returnByValue: true })).result.value;
  const shot = async (n) => { fs.writeFileSync(path.join(out, n + ".png"), Buffer.from((await cdp("Page.captureScreenshot", { format: "png" })).data, "base64")); console.log("shot", n); };
  const click = async (x, y, clickCount = 1) => { for (const type of ["mouseMoved", "mousePressed", "mouseReleased"]) await cdp("Input.dispatchMouseEvent", { type, x, y, button: type === "mouseMoved" ? "none" : "left", clickCount }); };
  // Clicks the first visible element whose label, title or text matches.
  const find = (re) => js(`(()=>{const r=${re};for(const e of document.querySelectorAll('button,[role=button],[role=treeitem],[role=menuitem],[role=row],a,li,span')){const s=[e.getAttribute('aria-label'),e.title,e.textContent.length<90?e.textContent:''].join('|');const b=e.getBoundingClientRect();if(b.width&&b.height&&r.test(s))return [b.x+b.width/2,b.y+b.height/2,s]}return null})()`);
  const clicks = {}; const press = async (re, n, name) => { const p = await find(re); if (name && p) clicks[name] = [p[0], p[1]]; console.log("press", re, "->", p && p[2]); if (p) await click(p[0], p[1], n); await sleep(900); return p; };
  // A dump dropped before the page takes drops is a download to Chrome, which put it into the person's Downloads: none are allowed.
  await cdp("Browser.setDownloadBehavior", { behavior: "deny" });
  await cdp("Emulation.setDeviceMetricsOverride", { width: 1280, height: 720, deviceScaleFactor: 2, mobile: false });
  await cdp("Emulation.setEmulatedMedia", { features: [{ name: "prefers-color-scheme", value: "dark" }] });
  await cdp("Emulation.setLocaleOverride", { locale: lang }).catch(() => {});
  await cdp("Emulation.setUserAgentOverride", { userAgent: await js("navigator.userAgent"), acceptLanguage: lang });
  await cdp("Page.navigate", { url: `http://127.0.0.1:${port}/ByteRipperWeb/` }); await sleep(3000); await shot("0-empty");
  // Drops a dump and waits until its name stands on the page. Under load a drop is sometimes lost, so it is repeated if nothing opened.
  const drop = async (name, x = 640, y = 380) => { const data = { items: [], files: [path.join(here, name)], dragOperationsMask: 1 }, opened = () => js(`[...document.querySelectorAll('*')].some(e=>!e.children.length&&e.textContent.trim()===${JSON.stringify(name)}&&e.getBoundingClientRect().width)`);
    for (let n = 0; n < 4; n++) { for (const type of ["dragEnter", "dragOver", "dragOver", "drop"]) { await cdp("Input.dispatchDragEvent", { type, x, y, data }); await sleep(250); }
      for (let i = 0; i < 30; i++) { if (await opened()) return void (await sleep(2500)); await sleep(200); } console.log("dropped again:", name); }
    throw Error("not opened: " + name); };
  if (!process.env.NODROP) { await drop("Lenovo_BIOS_16MB.bin"); await shot("1-open"); }
  if (process.env.LABELS) fs.writeFileSync(path.join(out, "labels.txt"), await js(`[...document.querySelectorAll('button,[role=button]')].map(e=>[e.getAttribute('aria-label'),e.title,e.textContent.slice(0,60)].join(' | ')).join('\\n')`));
  if (process.env.STEPS) await (await import(process.env.STEPS)).default({ cdp, js, shot, click, press, find, sleep, lang, clicks, drop }); fs.writeFileSync(path.join(out, 'clicks.json'), JSON.stringify(clicks));
} finally { chrome.kill(); srv.close(); await sleep(500); fs.rmSync(prof, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); }
process.exit(0);
