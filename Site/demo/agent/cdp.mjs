// node cdp.mjs [shot FILE] | js EXPR ; drives the film copy of the desktop program
import fs from "node:fs";
export async function page(port = 9333) {
  const t = (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find((x) => x.type === "page" && x.url.endsWith("index.html"));
  const ws = new WebSocket(t.webSocketDebuggerUrl); await new Promise((r) => (ws.onopen = r)); let id = 0; const wait = new Map();
  ws.onmessage = (m) => { const d = JSON.parse(m.data); if (d.id) { wait.get(d.id)(d); wait.delete(d.id); } };
  const cdp = (method, params = {}) => new Promise((r, j) => { wait.set(++id, (d) => (d.error ? j(new Error(d.error.message)) : r(d.result))); ws.send(JSON.stringify({ id, method, params })); });
  const js = async (e) => { const r = await cdp("Runtime.evaluate", { expression: e, awaitPromise: true, returnByValue: true }); if (r.exceptionDetails) throw Error(r.exceptionDetails.exception?.description); return r.result.value; };
  const shot = async (f) => fs.writeFileSync(f, Buffer.from((await cdp("Page.captureScreenshot", { format: "png" })).data, "base64"));
  return { cdp, js, shot, close: () => ws.close() };
}
if (process.argv[1].endsWith("cdp.mjs")) { const p = await page(); for (let i = 2; i < process.argv.length; i += 2) process.argv[i] === "shot" ? await p.shot(process.argv[i + 1]) : console.log(await p.js(process.argv[i + 1])); p.close(); }
