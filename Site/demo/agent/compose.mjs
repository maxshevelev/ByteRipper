// compose.mjs LANG SPEC.json : frames of the agent film from the recorded session. Spec: [{n, at, mode: type|desk|rep|main, row, log, page, tb}], in order of time
import fs from "node:fs"; import { spawn } from "node:child_process"; import os from "node:os"; import path from "node:path"; import { pathToFileURL } from "node:url";
const [, , L, specf] = process.argv, here = import.meta.dirname, spec = JSON.parse(fs.readFileSync(specf)), d = JSON.parse(fs.readFileSync(spec.session)), out = spec.out; fs.mkdirSync(out, { recursive: true });
const prof = fs.mkdtempSync(path.join(os.tmpdir(), "comp-")), ch = spawn("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", ["--headless=new", "--allow-file-access-from-files", `--user-data-dir=${prof}`, "--remote-debugging-port=0", "about:blank"], { stdio: "ignore" });
const sleep = (m) => new Promise((r) => setTimeout(r, m)); let port; while (!port) { await sleep(150); try { port = fs.readFileSync(path.join(prof, "DevToolsActivePort"), "utf8").split("\n")[0]; } catch {} }
const t = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find((x) => x.type === "page"), ws = new WebSocket(t.webSocketDebuggerUrl); await new Promise((r) => (ws.onopen = r));
let id = 0; const w = new Map(); ws.onmessage = (m) => { const x = JSON.parse(m.data); if (x.id) w.get(x.id)(x); }; const c = (method, params = {}) => new Promise((r) => { w.set(++id, (x) => r(x.result ?? Promise.reject(Error(x.error.message)))); ws.send(JSON.stringify({ id, method, params })); });
const js = async (e) => { const r = await c("Runtime.evaluate", { expression: e, awaitPromise: true, returnByValue: true }); if (r.exceptionDetails) throw Error(r.exceptionDetails.exception?.description); return r.result.value; };
await c("Emulation.setDeviceMetricsOverride", { width: 1280, height: 720, deviceScaleFactor: 3, mobile: false }); await c("Page.navigate", { url: pathToFileURL(path.join(here, "term/comp.html")).href }); await sleep(1200);
await js(`(async()=>{window.X=new Terminal({cols:${d.cols},rows:${d.rows},fontSize:17,lineHeight:1.24,fontFamily:'SF Mono, Menlo, monospace',theme:{background:'#16171b',foreground:'#e6e6ea'},scrollback:0,allowProposedApi:true,cursorBlink:false});X.open(ts);await document.fonts.ready;ab.textContent=${JSON.stringify(L === "ru" ? "Агент" : "Agent")};return 1})()`);
const cw = await js("new Promise(r=>setTimeout(()=>r(document.querySelector('.xterm-screen').offsetWidth/X.cols),400))"); console.log('cell', cw);
await sleep(1500);
const url = (f) => (f ? pathToFileURL(path.resolve(here, f)).href : ""), rows = {}; let i = 0;
for (const s of spec.frames) {
  for (; i < d.events.length && d.events[i][0] <= s.at; i++) { const e = d.events[i]; await js(e[2] ? `new Promise(r=>X.write('',()=>{X.resize(X.cols,${e[2]});r()}))` : `new Promise(r=>X.write(Uint8Array.from(atob('${e[1]}'),c=>c.charCodeAt(0)),r))`); }
  // where the windows stand: type and rep show the terminal alone, desk the terminal beside the Agent window, main the program
  const scr = await js("(()=>{const b=X.buffer.active,o=[];for(let i=0;i<X.rows;i++)o.push(b.getLine(b.viewportY+i)?.translateToString(true)??'');return o})()"), idx = (re, from = 0) => { const k = scr.findIndex((l, i) => i >= from && new RegExp(re).test(l)); if (k < 0) throw Error(s.n + ': no line ' + re); return k; };
  if (s.rowOf) s.row = Math.max(0, idx(s.rowOf, s.after ? idx(s.after) : 0) - (s.above ?? 1));
  const rh = await js(`(async()=>{const s=${JSON.stringify({ ...s, log: url(s.log), page: url(s.page), tb: url(s.tb) })},rh=document.querySelector('.xterm-screen').offsetHeight/X.rows,desk=s.mode==='desk',z=desk?.72:1.18,W=desk?618:994;
    for(const [n,o] of [['M',s.mode==='main'],['A',desk],['T',s.mode!=='main']])document.getElementById(n).style.display=o?'block':'none';
    Object.assign(T.style,desk?{left:'14px',top:'110px',width:W+'px',height:'470px'}:{left:'143px',top:'16px',width:W+'px',height:'688px'});ts.style.transform='scale('+z+')';ts.style.top=(desk?12:14)-(s.row||0)*rh*z+'px';
    Object.assign(A.style,{left:'646px',top:'110px',width:'620px',height:'362px'});if(desk)ai.src=s.log;if(s.mode==='main'){mt.src=s.tb;mp.src=s.page}await Promise.all([...document.images].filter(i=>i.src&&i.offsetParent).map(i=>i.decode()));return rh})()`);
  // the terminal's own advertising under the spinner ("Tip: …") is not shown
  await js("(()=>{const r=[...document.querySelectorAll('.xterm-rows>div')];let h=false;for(const e of r){const x=e.textContent;if(/Tip: /.test(x))h=true;else if(!x.trim()||/^[─❯]/.test(x))h=false;e.style.visibility=h||/scratchpad/.test(x)?'hidden':''}})()");
  await sleep(120); fs.writeFileSync(path.join(out, s.n + ".png"), Buffer.from((await c("Page.captureScreenshot", { format: "png" })).data, "base64"));
  for (const [k, [a, b]] of Object.entries(s.marks ?? {})) { const p = idx(a, s.row), q = b ? idx(b, p) : p, z = 1.18, ls = scr.slice(p, q + 1).filter((l) => l.trim()), x0 = Math.min(...ls.map((l) => l.search(/\S/))), x1 = Math.max(...ls.map((l) => l.trimEnd().length)), CW = cw;
    rows[k] = [143 + 14 + x0 * CW * z - 5, 16 + 30 + 14 + (p - s.row) * rh * z - 2, (x1 - x0) * CW * z + 10, (q - p + 1) * rh * z + 4].map((v) => Math.round(v * 10) / 10); if (rows[k][1] + rows[k][3] > 704) console.log("outside", s.n, k, rows[k]); }
}
fs.writeFileSync(path.join(out, "clicks.json"), JSON.stringify(rows)); ws.close(); ch.kill(); await new Promise((r) => setTimeout(r, 500)); fs.rmSync(prof, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); console.log("frames", spec.frames.length); process.exit(0);
