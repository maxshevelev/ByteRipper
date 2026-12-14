// watch.mjs DIR : the program's window while the agent works: page and toolbar, every change with its time
import fs from "node:fs"; const dir = process.argv[2], S = import.meta.dirname, sleep = (m) => new Promise((r) => setTimeout(r, m));
const list = await (await fetch("http://127.0.0.1:9333/json")).json();
const open = async (t, h) => { const ws = new WebSocket(t.webSocketDebuggerUrl); await new Promise((r) => (ws.onopen = r)); let id = 0; const w = new Map(); ws.onmessage = (m) => { const d = JSON.parse(m.data); if (d.id) w.get(d.id)(d.result ?? d); };
  const c = (method, params = {}) => new Promise((r) => { w.set(++id, r); ws.send(JSON.stringify({ id, method, params })); }); const js = async (e) => (await c("Runtime.evaluate", { expression: e, returnByValue: true, awaitPromise: true })).result?.value;
  await c("Emulation.setDeviceMetricsOverride", { width: 1280, height: h, deviceScaleFactor: 2, mobile: false });
  return { c, js, png: async () => Buffer.from((await c("Page.captureScreenshot", { format: "png" })).data ?? "", "base64"), click: async (x, y, n = 1) => { for (const type of ["mouseMoved", "mousePressed", "mouseReleased"]) await c("Input.dispatchMouseEvent", { type, x, y, button: type === "mouseMoved" ? "none" : "left", clickCount: n }); } }; };
const P = await open(list.find((x) => x.url.endsWith("index.html")), 677), T = await open(list.find((x) => x.url.includes("part=toolbar")), 43); await sleep(1500);
const mark = () => { try { return fs.readFileSync(S + "/mark", "utf8"); } catch { return ""; } }, log = [];
const shot = async (n) => { fs.writeFileSync(`${dir}/${n}.png`, await P.png()); fs.writeFileSync(`${dir}/${n}-tb.png`, await T.png()); console.log("shot", n); };
const agent = async () => { const b = await T.js("(()=>{const e=[...document.querySelectorAll('button')].find(b=>/^(Агент|Agent)/.test(b.getAttribute('aria-label')||b.title)),r=e.getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2]})()"); await T.click(...b); await sleep(1200); return b; };
const key = async (o) => { for (const type of ["keyDown", "keyUp"]) await P.c("Input.dispatchKeyEvent", { type, ...o }); await sleep(700); };
await shot("both"); console.log("agent button", await agent()); await shot("log-empty");
let last = "", n = 0; const t0 = Date.now(); while (mark() !== "done2") { const p = await P.png(), s = p.toString("base64"); if (s !== last && p.length) { last = s; const f = String(++n).padStart(3, "0"); fs.writeFileSync(`${dir}/r-${f}.png`, p); log.push([f, mark(), Date.now() - t0]); } await sleep(600); if (Date.now() - t0 > 900000) break; }
fs.writeFileSync(dir + "/log.json", JSON.stringify(log)); console.log("frames", n); await sleep(1500); await shot("end");
P.js && console.log((await P.js("document.body.innerText")).slice(0, 300).replace(/\n/g, " | "));
