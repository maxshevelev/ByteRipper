// node render.mjs LANG [t1,t2,…]: the whole film to page/FILM-LANG.mp4, or single frames. FILM=hero is the front page's animation.
// VOICE=1: the film with its voice-over, to page/FILM-voice-LANG.mp4; the recorded lines are in shots/FILM/voice/LANG/ (see stage-film.html).
// The film is drawn in JOBS pieces at once (default: half the processor's threads), each by its own headless Chrome and its
// own encoder; every piece starts on a key frame with the same settings, so the pieces are joined without encoding again.
import { spawn } from "node:child_process"; import http from "node:http"; import fs from "node:fs"; import path from "node:path"; import os from "node:os"; import { once } from "node:events";
const [lang, only] = process.argv.slice(2), root = path.join(import.meta.dirname, ".."), FPS = 25, film = process.env.FILM ?? "hero", stage = "stage-film", voice = process.env.VOICE ? "1" : "", name = `${film}${voice ? "-voice" : ""}-${lang}`;
// The films, stills and Chrome profiles go to media/, a link to the HDD (Site/README.md, "Where the video files live"); page/ holds a link to each film.
const media = fs.existsSync(path.join(root, "media")) ? fs.realpathSync(path.join(root, "media")) : null, out = path.join(media ?? path.join(root, "page"), `${name}.mp4`);
// lstat, not exists: a link left by a stopped render points at no film yet, and is the right link all the same.
if (media) { try { fs.lstatSync(path.join(root, "page", `${name}.mp4`)); } catch { fs.symlinkSync(out, path.join(root, "page", `${name}.mp4`)); } }
const JOBS = Math.max(1, +process.env.JOBS || Math.floor(os.cpus().length / 2));
const srv = http.createServer((q, r) => fs.readFile(path.join(root, path.normalize(q.url.split("?")[0])), (e, d) => { r.writeHead(e ? 404 : 200, { "content-type": q.url.includes(".html") ? "text/html" : q.url.endsWith(".js") ? "text/javascript" : q.url.endsWith(".png") ? "image/png" : "application/json", "cache-control": "max-age=999" }); r.end(d); })).listen(0, "127.0.0.1"); await once(srv, "listening");
const sleep = (ms) => new Promise((r) => setTimeout(r, ms)), closers = [];
// A stopped render still takes its Chrome profiles away: each is up to 175 MB of a small disk.
const profiles = [], pieces = [], drop = () => { for (const f of pieces.splice(0)) fs.rmSync(f, { force: true }); for (const [c, d] of profiles.splice(0)) { c.kill("SIGKILL"); fs.rmSync(d, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); } };
process.on("exit", drop); for (const sig of ["SIGINT", "SIGTERM", "SIGHUP"]) process.on(sig, () => process.exit(1));
// One headless Chrome with the film's stage loaded: js() evaluates in it, grab(t) returns the frame at second t.
async function stageAt() {
  const prof = fs.mkdtempSync(path.join(media ?? os.tmpdir(), "brvid-"));
  const chrome = spawn("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", ["--headless=new", `--user-data-dir=${prof}`, "--remote-debugging-port=0", "about:blank"], { stdio: "ignore" });
  profiles.push([chrome, prof]); closers.push(async () => { chrome.kill(); await sleep(500); fs.rmSync(prof, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); });
  let f; while (!f) { await sleep(150); try { f = fs.readFileSync(path.join(prof, "DevToolsActivePort"), "utf8").split("\n")[0]; } catch {} }
  const ws = new WebSocket((await (await fetch(`http://127.0.0.1:${f}/json`)).json()).find((x) => x.type === "page").webSocketDebuggerUrl); await once(ws, "open");
  let id = 0; const w = new Map(); ws.onmessage = (m) => { const d = JSON.parse(m.data); w.get(d.id)?.(d); w.delete(d.id); };
  const cdp = (method, params = {}) => new Promise((r, j) => { w.set(++id, (d) => (d.error ? j(Error(d.error.message)) : r(d.result))); ws.send(JSON.stringify({ id, method, params })); });
  const js = async (e) => { const r = await cdp("Runtime.evaluate", { expression: e, awaitPromise: true, returnByValue: true }); if (r.exceptionDetails) throw Error(JSON.stringify(r.exceptionDetails)); return r.result.value; };
  await cdp("Emulation.setDeviceMetricsOverride", { width: 1280, height: 720, deviceScaleFactor: 1.5, mobile: false });
  await cdp("Page.navigate", { url: `http://127.0.0.1:${srv.address().port}/video/${stage}.html?l=${lang}&f=${film}&v=${voice}${only && process.env.CLEAN ? "&clean=1" : ""}` }); // Eight Chromes start at once on a busy machine: wait for the stage's script, not a fixed time.
  for (let i = 0; !(await js("typeof init==='function'").catch(() => false)); i++) { if (i > 200) throw Error("the stage did not load"); await sleep(150); } await js("init()");
  const grab = async (t) => { await js(`render(${t});Promise.all([...document.images].map(i=>i.decode()))`); return Buffer.from((await cdp("Page.captureScreenshot", { format: only ? "jpeg" : "png", ...(only ? { quality: 93 } : {}) })).data, "base64"); };
  return { js, grab };
}
const encode = (file) => spawn("ffmpeg", ["-v", "error", "-y", "-f", "image2pipe", "-framerate", FPS, "-c:v", "png", "-i", "-", "-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,setparams=range=tv:colorspace=bt709:color_primaries=bt709:color_trc=iec61966-2-1", "-c:v", "libx264", "-preset", "veryslow", "-g", "250", "-crf", "31", "-pix_fmt", "yuv420p", "-movflags", "+faststart", file], { stdio: ["pipe", "inherit", "inherit"] });
const run = (args) => once(spawn("ffmpeg", ["-v", "error", "-y", ...args], { stdio: "inherit" }), "exit");
const first = await stageAt();
if (only) for (const t of only.split(",")) fs.writeFileSync(path.join(media ? path.join(media, "..", "stills") : path.join(root, "video"), `${name}-${t}.jpg`), await first.grab(+t));
else {
  const D = await first.js("D"), cues = voice ? await first.js("CUES") : [], frames = Math.round(D * FPS), per = Math.ceil(frames / JOBS), video = voice ? out + ".video.mp4" : out;
  const parts = Array.from({ length: Math.ceil(frames / per) }, (_, k) => [k * per, Math.min(frames, (k + 1) * per), `${out}.part${k}.mp4`]); pieces.push(...parts.map(([, , f]) => f), `${out}.parts.txt`, `${out}.video.mp4`);
  let done = 0; const tick = setInterval(() => console.log(`${film}-${lang}  ${Math.round((100 * done) / frames)} %  ${done} of ${frames} frames, ${parts.length} pieces`), 15000);
  await Promise.all(parts.map(async ([a, b, file], k) => {
    const s = k ? await stageAt() : first, ff = encode(file);
    for (let i = a; i < b; i++) { if (!ff.stdin.write(await s.grab(i / FPS))) await once(ff.stdin, "drain"); done++; }
    ff.stdin.end(); await once(ff, "exit");
  }));
  clearInterval(tick);
  const list = `${out}.parts.txt`; fs.writeFileSync(list, parts.map(([, , f]) => `file '${f.replaceAll("'", "'\\''")}'`).join("\n"));
  await run(["-f", "concat", "-safe", "0", "-i", list, "-c", "copy", "-movflags", "+faststart", video]);
  for (const [, , f] of parts) fs.rmSync(f); fs.rmSync(list);
  // The sound track: every line at its second of the film, mixed, brought to -16 LUFS, laid under the picture.
  // One gain for the whole film and a limiter for the peaks: loudnorm in one pass moves the gain while it runs, and the noise under the voice with it.
  if (voice) { const dir = path.join(root, "shots", film, "voice", lang), args = ["-i", video];
    for (const [, id] of cues) args.push("-i", path.join(dir, `${id}.wav`));
    const mix = cues.map(([t], i) => `[${i + 1}]adelay=${Math.round(t * 1000)}:all=1[a${i}]`).join(";") + ";" + cues.map((_, i) => `[a${i}]`).join("") + `amix=inputs=${cues.length}:normalize=0`;
    const heard = spawn("ffmpeg", ["-v", "info", ...args, "-filter_complex", mix + ",ebur128[a]", "-map", "[a]", "-f", "null", "-"], { stdio: ["ignore", "ignore", "pipe"] }); let log = ""; heard.stderr.on("data", (x) => (log += x)); await once(heard, "close");
    const lufs = +log.match(/Integrated loudness:\s+I:\s+(-?[\d.]+) LUFS/)[1], level = `,volume=${(-16 - lufs).toFixed(2)}dB,alimiter=limit=0.84:level=0:attack=3:release=60[a]`;
    await run([...args, "-filter_complex", mix + level, "-map", "0:v", "-map", "[a]", "-c:v", "copy", "-c:a", "aac", "-ac", "1", "-b:a", "64k", // a voice needs no stereo: mono 64 kbit/s AAC plays in every browser and is a third of 160k stereo
       "-shortest", "-movflags", "+faststart", out]); fs.rmSync(video); }
}
for (const c of closers) await c(); srv.close(); process.exit(0);
