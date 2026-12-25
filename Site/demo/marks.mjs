// Where the hex view marks bytes, read from a frame: the view draws its grid on a canvas, so a found match or a
// selection has no element to measure, and an outline put at fixed places misses a match that wraps to the next row.
// marks(png, kind, area) finds the pixels of that kind in the area (CSS px) and returns the box around each column
// of them ([x, y, w, h], CSS px, left to right): the hex bytes first, then their text, so one outline can cover the
// whole match on every row it takes. Kinds: "found", the search highlight; "selected", the selection.
import zlib from "node:zlib";

// An RGBA or RGB PNG of 8 bits a channel, decoded to { w, h, px, n }.
export function decode(buf) {
  let i = 8, w, h, n, idat = [];
  while (i < buf.length) {
    const len = buf.readUInt32BE(i), type = buf.toString("latin1", i + 4, i + 8), d = buf.subarray(i + 8, i + 8 + len);
    if (type === "IHDR") { w = d.readUInt32BE(0); h = d.readUInt32BE(4); n = d[9] === 6 ? 4 : 3; if (d[8] !== 8 || d[12]) throw Error("unsupported PNG"); }
    if (type === "IDAT") idat.push(d);
    i += 12 + len;
  }
  const raw = zlib.inflateSync(Buffer.concat(idat)), stride = w * n, px = Buffer.alloc(h * stride);
  for (let y = 0; y < h; y++) {
    const f = raw[y * (stride + 1)], s = raw.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1)), o = y * stride;
    for (let x = 0; x < stride; x++) {
      const a = x >= n ? px[o + x - n] : 0, b = y ? px[o - stride + x] : 0, c = x >= n && y ? px[o - stride + x - n] : 0;
      const p = a + b - c, pa = Math.abs(p - a), pb = Math.abs(p - b), pc = Math.abs(p - c);
      px[o + x] = (s[x] + [0, a, b, (a + b) >> 1, pa <= pb && pa <= pc ? a : pb <= pc ? b : c][f]) & 255;
    }
  }
  return { w, h, px, n };
}

const kinds = {
  // The search highlight's pale yellow, #F0F090 or near it.
  found: (r, g, b) => r > 215 && g > 215 && b > 110 && b < 190 && r - b > 50,
  // The selection's slate blue, #304050 or near it, darker than any blue of the chrome.
  selected: (r, g, b) => r >= 40 && r <= 60 && g >= 56 && g <= 76 && b >= 72 && b <= 96 && b - r >= 20,
};

export function marks(buf, kind, [ax, ay, aw, ah], scale = 2) {
  const { w, px, n } = decode(buf), test = kinds[kind];
  const X0 = Math.round(ax * scale), Y0 = Math.round(ay * scale), W = Math.round(aw * scale), H = Math.round(ah * scale);
  const m = new Uint8Array(W * H);
  for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) { const o = ((Y0 + y) * w + X0 + x) * n; m[y * W + x] = test(px[o], px[o + 1], px[o + 2]) ? 1 : 0; }
  // Each pixel row's runs of marked pixels, joined across gaps under 24 px (12 CSS px), so a byte column's spacing
  // does not split it but the gap between the hex bytes and their text does. Consecutive rows whose runs start and end
  // within 6 px of each other make one box; the glyphs drawn over a mark lie inside it and do not move its edges: a match that wraps gives a box for each row, in the hex and in the text.
  const boxes = [], open = [];
  for (let y = 0; y <= H; y++) {
    const runs = [];
    if (y < H) for (let x = 0; x < W; x++) if (m[y * W + x]) { const r = runs.at(-1); if (r && x - r[1] <= 24) r[1] = x; else runs.push([x, x]); }
    for (let i = runs.length - 1; i >= 0; i--) if (runs[i][1] - runs[i][0] < 16) runs.splice(i, 1); // a glyph's stroke, not a mark
    for (let i = open.length - 1; i >= 0; i--) {
      const b = open[i], r = runs.find((r) => Math.abs(r[0] - b[0]) <= 6 && Math.abs(r[1] - b[1]) <= 6);
      if (r) { b[3] = y; runs.splice(runs.indexOf(r), 1); } else { boxes.push(b); open.splice(i, 1); }
    }
    for (const r of runs) open.push([r[0], r[1], y, y]);
  }
  // A glyph touching a mark's edge moves the edge for a few pixel rows and cuts the box into pieces: pieces that
  // overlap across and together stay within one row of text (17 CSS px) are one box. A box still lower than a row then
  // takes the height of the box beside it in the same row (the hex bytes and their text stand in one row).
  let out = boxes.filter((b) => b[3] - b[2] >= 2).map(([x0, x1, y0, y1]) => [(X0 + x0) / scale, (Y0 + y0) / scale, (X0 + x1 + 1) / scale, (Y0 + y1 + 1) / scale]);
  for (let joined = true; joined; ) {
    joined = false;
    for (let i = 0; i < out.length && !joined; i++) for (let j = i + 1; j < out.length && !joined; j++) {
      const a = out[i], b = out[j], u = [Math.min(a[0], b[0]), Math.min(a[1], b[1]), Math.max(a[2], b[2]), Math.max(a[3], b[3])];
      const across = Math.min(a[2], b[2]) - Math.max(a[0], b[0]);
      if (across > 0.5 * Math.min(a[2] - a[0], b[2] - b[0]) && u[3] - u[1] <= 17) { out[i] = u; out.splice(j, 1); joined = true; }
    }
  }
  for (const b of out) if (b[3] - b[1] < 12) {
    const mid = (b[1] + b[3]) / 2, row = out.find((o) => o !== b && o[3] - o[1] >= 12 && o[1] <= mid && o[3] >= mid);
    if (row) { b[1] = row[1]; b[3] = row[3]; }
  }
  return out.filter((b) => b[3] - b[1] >= 6 && b[2] - b[0] >= 16) // narrower is a rule or a glyph of the chrome.sort((a, b) => a[0] - b[0] || a[1] - b[1])
    .map(([x0, y0, x1, y1]) => [x0, y0, x1 - x0, y1 - y0].map((v) => Math.round(v * 10) / 10));
}

// node demo/marks.mjs FILM: after shooting, reads the frames each film names below and adds the marks to the
// clicks.json of their scene, for every language shot: [frame, name, kind, area to look in].
const films = {
  search: {
    dump: [["t1-found", "m1", "found", [0, 100, 1160, 560]], ["t2-found", "m2", "found", [0, 100, 1160, 560]], ["t3-found", "m3", "found", [0, 100, 1160, 560]],
      ["t4-found", "m4", "found", [0, 100, 1160, 560]], ["t5-row2", "m5", "found", [0, 100, 1160, 560]]],
    tree: [["c-part", "mc", "selected", [500, 100, 660, 560]]],
    lenv: [["x-row1", "mx", "selected", [700, 100, 460, 560]], ["x-part", "mxp", "selected", [500, 100, 660, 560]]],
  },
};
if (import.meta.url === `file://${process.argv[1]}`) {
  const fs = await import("node:fs"), path = await import("node:path"), film = process.argv[2], root = path.join(import.meta.dirname, "..", "shots", film);
  for (const [scene, list] of Object.entries(films[film]))
    for (const lang of fs.readdirSync(path.join(root, scene))) {
      const dir = path.join(root, scene, lang), file = path.join(dir, "clicks.json");
      if (!fs.existsSync(file)) continue;
      const clicks = JSON.parse(fs.readFileSync(file, "utf8"));
      for (const [frame, name, kind, area] of list) { clicks[name] = marks(fs.readFileSync(path.join(dir, frame + ".png")), kind, area); console.log(scene, lang, name, JSON.stringify(clicks[name])); }
      fs.writeFileSync(file, JSON.stringify(clicks));
    }
}
