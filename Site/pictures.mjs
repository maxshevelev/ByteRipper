// node pictures.mjs [FILM …]: cuts the pictures of the task cards' popups out of the finished films, the program's window without its caption.
// A film that was rendered again has its times to be looked at again: every picture is a moment of the film, [seconds in ru, seconds in en].
import path from "node:path"; import fs from "node:fs"; import { execFile } from "node:child_process"; import { promisify } from "node:util";
const AT = {
  inside: [[36.1, 42.75], [128.9, 157.25]],
  dmi: [[20.6, 25.5], [65.5, 73.5]],
  drag: [[97, 112]],
  me: [[45.1, 47.75], [114.4, 134.75]],
  meclean: [[68.6, 81], [141.7, 161.5]],
  segments: [[54.3, 59.5], [126.8, 135]],
  microcode: [[128.4, 142], [42.8, 46.5]],
  search: [[180, 197.5], [86.1, 94]],
  section: [[34.3, 38.25], [141.2, 151.75]],
  eclog: [[43.1, 50], [90.2, 111.5]],
  agent: [[83.9, 93.75], [95.1, 106]],
};
const CLEAN = ["drag"]; // the film's counter means nothing outside the film: these pictures are stills drawn without it
const page = path.join(import.meta.dirname, "page"), media = path.dirname(fs.realpathSync(path.join(page, "poster-inside-ru.jpg"))), run = promisify(execFile);
const only = process.argv.slice(2), jobs = Object.entries(AT).filter(([f]) => !only.length || only.includes(f)).flatMap(([f, list]) => list.flatMap((t, i) => ["ru", "en"].map((l, k) => [f, i + 1, l, t[k]])));
const cut = async ([f, n, l, t]) => {
  const name = `pic-${f}-${n}-${l}.jpg`, film = path.join(media, `${f}-voice-${l}.mp4`), still = CLEAN.includes(f) && path.join(media, "..", "stills", `${f}-voice-${l}-${t}.jpg`);
  if (still) await run("node", ["video/render.mjs", l, String(t)], { cwd: import.meta.dirname, env: { ...process.env, FILM: f, VOICE: "1", CLEAN: "1", JOBS: "1" } });
  await run("ffmpeg", ["-v", "error", "-y", ...(still ? ["-i", still] : ["-ss", String(t), "-i", film]), "-frames:v", "1", "-vf", "crop=1734:954:93:20,scale=1280:-2:flags=lanczos", "-q:v", "4", path.join(media, name)]);
  fs.rmSync(path.join(page, name), { force: true }); fs.symlinkSync(path.join(media, name), path.join(page, name));
};
while (jobs.length) await Promise.all(jobs.splice(0, 4).map(cut));
