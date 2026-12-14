// extra.mjs DIR : after the session, the places the agent wrote about, in the program as it left them
import fs from "node:fs"; const dir = process.argv[2], sleep = (m) => new Promise((r) => setTimeout(r, m));
const open = async (t) => { const ws = new WebSocket(t.webSocketDebuggerUrl); await new Promise((r) => (ws.onopen = r)); let id = 0; const w = new Map(); ws.onmessage = (m) => { const d = JSON.parse(m.data); if (d.id) w.get(d.id)(d.result ?? d); };
  const c = (method, params = {}) => new Promise((r) => { w.set(++id, r); ws.send(JSON.stringify({ id, method, params })); }); const js = async (e) => (await c("Runtime.evaluate", { expression: e, returnByValue: true, awaitPromise: true })).result?.value;
  return { c, js, shot: async (n) => { await sleep(900); fs.writeFileSync(`${dir}/${n}.png`, Buffer.from((await c("Page.captureScreenshot", { format: "png" })).data, "base64")); console.log("shot", n); },
    click: async (x, y, n = 1) => { for (const type of ["mouseMoved", "mousePressed", "mouseReleased"]) await c("Input.dispatchMouseEvent", { type, x, y, button: type === "mouseMoved" ? "none" : "left", clickCount: n }); },
    at: (re, sel = "button") => js(`(()=>{const e=[...document.querySelectorAll(${JSON.stringify(sel)})].find(b=>${re}.test(b.getAttribute('aria-label')||b.title||b.textContent));if(!e)return null;const r=e.getBoundingClientRect();return [r.x+r.width/2,r.y+r.height/2]})()`),
    key: async (key, code = key, vk = 0, mod = 0) => { for (const type of ["keyDown", "keyUp"]) await c("Input.dispatchKeyEvent", { type, key, code, windowsVirtualKeyCode: vk, modifiers: mod, ...(key === "Enter" && type === "keyDown" ? { text: "\r" } : {}) }); } }; };
const list = (await (await fetch("http://127.0.0.1:9333/json")).json()).filter((t) => t.type === "page"); let A, P;
for (const t of list.filter((t) => t.url.endsWith("index.html"))) { const p = await open(t); if (/Очистить журнал|Clear Log/i.test(await p.js("document.body.innerText"))) A = p; else P = p; }
const T = await open(list.find((t) => t.url.includes("part=toolbar")));
await P.c("Emulation.setDeviceMetricsOverride", { width: 1280, height: 677, deviceScaleFactor: 2, mobile: false }); await A.c("Emulation.setDeviceMetricsOverride", { width: 1120, height: 600, deviceScaleFactor: 2, mobile: false });
const rows = await A.js("JSON.stringify([...document.querySelectorAll('[role=row],tr')].map((e,i)=>[i,e.textContent.slice(0,60)]).filter(x=>/copy_to/.test(x[1])))"); console.log(rows);
for (const n of [0, 1, 2, 3, 4, 5]) { const r = await A.js(`(()=>{const e=[...document.querySelectorAll('[role=row],tr')].filter(x=>/copy_to/.test(x.textContent))[${n}];if(!e)return null;e.scrollIntoView({block:'center'});const r=e.getBoundingClientRect();return [r.x+260,r.y+r.height/2]})()`); if (r) { await sleep(400); await A.click(...r); await A.shot("copy" + (n + 1)); } }
for (const [n, adr] of [["bad", "800000"], ["ver", "6CE000"], ["dmi", "668000"]]) { const b = await T.at("/^(Перейти|Go)/"); await T.click(...b); await sleep(700); if (n === "bad") await P.shot("goto");
  await P.c("Input.insertText", { text: adr }); await sleep(300); await P.key("Enter", "Enter", 13); await sleep(900); await P.key("Escape", "Escape", 27); await P.shot(n); }
const b = await T.at("/^(Заметки|Annotations|Notes)/"); await T.click(...b); await sleep(900); await P.shot("notes"); process.exit(0);
