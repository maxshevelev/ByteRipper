// node render.mjs LANG [t1,t2,…]: the whole film to page/FILM-LANG.mp4, or single frames. FILM=hero is the front page's animation
import { spawn } from "node:child_process"; import http from "node:http"; import fs from "node:fs"; import path from "node:path"; import os from "node:os"; import { once } from "node:events";
const [lang, only] = process.argv.slice(2), root = path.join(import.meta.dirname, ".."), FPS = 25, film = process.env.FILM ?? "hero", stage = "stage-film";
const srv = http.createServer((q, r) => fs.readFile(path.join(root, path.normalize(q.url.split("?")[0])), (e, d) => { r.writeHead(e ? 404 : 200, { "content-type": q.url.includes(".html") ? "text/html" : q.url.endsWith(".js") ? "text/javascript" : q.url.endsWith(".png") ? "image/png" : "application/json", "cache-control": "max-age=999" }); r.end(d); })).listen(0, "127.0.0.1"); await once(srv, "listening");
const prof = fs.mkdtempSync(path.join(os.tmpdir(), "brvid-")), sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const chrome = spawn("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", ["--headless=new", `--user-data-dir=${prof}`, "--remote-debugging-port=0", "about:blank"], { stdio: "ignore" });
let f; while (!f) { await sleep(150); try { f = fs.readFileSync(path.join(prof, "DevToolsActivePort"), "utf8").split("\n")[0]; } catch {} }
const ws = new WebSocket((await (await fetch(`http://127.0.0.1:${f}/json`)).json()).find((x) => x.type === "page").webSocketDebuggerUrl); await once(ws, "open");
let id = 0; const w = new Map(); ws.onmessage = (m) => { const d = JSON.parse(m.data); w.get(d.id)?.(d); w.delete(d.id); };
const cdp = (method, params = {}) => new Promise((r, j) => { w.set(++id, (d) => (d.error ? j(Error(d.error.message)) : r(d.result))); ws.send(JSON.stringify({ id, method, params })); });
const js = async (e) => { const r = await cdp("Runtime.evaluate", { expression: e, awaitPromise: true, returnByValue: true }); if (r.exceptionDetails) throw Error(JSON.stringify(r.exceptionDetails)); return r.result.value; };
await cdp("Emulation.setDeviceMetricsOverride", { width: 1280, height: 720, deviceScaleFactor: 1.5, mobile: false });
await cdp("Page.navigate", { url: `http://127.0.0.1:${srv.address().port}/video/${stage}.html?l=${lang}&f=${film}` }); await sleep(1500); await js("init()");
const grab = async (t) => { await js(`render(${t});Promise.all([...document.images].map(i=>i.decode()))`); return Buffer.from((await cdp("Page.captureScreenshot", { format: only ? "jpeg" : "png", ...(only ? { quality: 93 } : {}) })).data, "base64"); };
if (only) for (const t of only.split(",")) fs.writeFileSync(path.join(root, "video", `${film}-${lang}-${t}.jpg`), await grab(+t));
else { const D = await js("D"), ff = spawn("ffmpeg", ["-v", "error", "-y", "-f", "image2pipe", "-framerate", FPS, "-c:v", "png", "-i", "-", "-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,setparams=range=tv:colorspace=bt709:color_primaries=bt709:color_trc=iec61966-2-1", "-c:v", "libx264", "-preset", "veryslow", "-g", "250", "-crf", "31", "-pix_fmt", "yuv420p", "-movflags", "+faststart", path.join(root, "page", `${film}-${lang}.mp4`)], { stdio: ["pipe", "inherit", "inherit"] });
  for (let i = 0; i < D * FPS; i++) { if (i % 125 === 0) console.log(`${film}-${lang}  ${Math.round((100 * i) / D / FPS)} %  frame ${i} of ${Math.round(D * FPS)}`); if (!ff.stdin.write(await grab(i / FPS))) await once(ff.stdin, "drain"); } ff.stdin.end(); await once(ff, "exit"); }
chrome.kill(); srv.close(); process.exit(0);
