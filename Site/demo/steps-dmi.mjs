// The frames of the film on where each manufacturer keeps the board's data. MAKER=lenovo|asus|acer|hp|huawei|panasonic|apple, FILM=dmi/<maker>.
const M = {
  lenovo: { dump: "Lenovo_BIOS_16MB.bin" },
  asus: { dump: "ASUS_G614J_32MB.bin", rows: [["sn", /MFG0/], ["key", /OA30/]] },
  acer: { dump: "Acer_AN517_16MB.bin", rows: [["sn", /Серийный номер системы|System serial/], ["mb", /Серийный номер платы|MB Serial/]] },
  hp: { dump: "HP_ZBook_32MB.bin", rows: [["sn", /^\s*(Серийный номер|Serial number) =/], ["uuid", /^\s*UUID =/]] },
  huawei: { dump: "Huawei_CREF_32MB.bin", rows: [["old", /Серийный номер системы|System serial number/], ["sn", /Серийный номер системы|System serial number/, 1]] },
  panasonic: { dump: "Panasonic_FZ55_32MB.bin", rows: [["sn", /0x03/], ["key", /0x16/]] },
  apple: { dump: "iMac_27_8MB.bin", rows: [["sn", /ssn/], ["mlb", /AMAC-1/]] },
}[process.env.MAKER];
export default async ({ cdp, shot, press, sleep, js, click, drop, clicks }) => {
  const key = async (k, vk, text) => { for (const type of ["keyDown", "keyUp"]) await cdp("Input.dispatchKeyEvent", { type, key: k, code: k, windowsVirtualKeyCode: vk, text: type === "keyDown" ? text : undefined }); await sleep(1300); };
  const R = `[...document.querySelectorAll('[role=treeitem],[role=row]')].filter(e=>e.getBoundingClientRect().width)`, B = `const b=e.getBoundingClientRect();return [b.x,b.y,b.width,b.height]`;
  const sel = (name) => js(`(()=>{const e=${R}.filter(e=>e.getAttribute('aria-selected')==='true').at(-1);if(!e)return null;${B}})()`).then((b) => (clicks[name] = b));
  const row = async (name, re, i = 0, last = false) => { const b = await js(`(()=>{const l=${R}.filter(e=>${re}.test(e.innerText));const e=${last}?l.at(-1):l[${i}];if(!e)return null;e.scrollIntoView({block:'nearest'});${B}})()`); if (!b) throw Error("no row " + re + (await js(`${R}.map(e=>e.innerText.replace(/\\s+/g,' ')).join('\\n')`))); clicks[name] = b; await click(b[0] + 130, b[1] + b[3] / 2); await sleep(1000); await sel(name); return clicks[name]; };
  const box = async (name, re) => { clicks[name] = await js(`(()=>{const e=[...document.querySelectorAll('*')].filter(e=>e.children.length<3&&e.getBoundingClientRect().width&&${re}.test(e.textContent.trim())).pop();if(!e)return null;e.scrollIntoView({block:'center'});${B}})()`); console.log("BOX", name, clicks[name]); await sleep(500); };
  const item = async (name, re, frame) => { const b = await js(`(()=>{const e=[...document.querySelectorAll('[role^=menuitem]')].filter(e=>e.getBoundingClientRect().width&&${re}.test(e.innerText.trim())).at(-1);if(!e)return null;${B}})()`); if (!b) throw Error("no item " + re); clicks[name] = b; await cdp("Input.dispatchMouseEvent", { type: "mouseMoved", x: b[0] + b[2] / 2, y: b[1] + b[3] / 2, button: "none" }); await sleep(500); await shot(frame); await click(b[0] + b[2] / 2, b[1] + b[3] / 2); };
  await drop(M.dump); await press(/(Миникарта|Minimap)/i); await sleep(800); await shot("open");
  await press(/^(Инструменты|Tools)\|/, 1, "tools"); await sleep(800); await item("uefi", /^(Структура UEFI|UEFI Structure)/, "menu"); await sleep(8000);
  // The panel as wide as the sixteen bytes beside it allow, so the values in the tree are read whole.
  const drag = (type, x, o = {}) => cdp("Input.dispatchMouseEvent", { type, x, y: 300, button: "left", buttons: 1, clickCount: 1, ...o }); await drag("mouseMoved", 440, { button: "none", buttons: 0 }); await drag("mousePressed", 440); for (let x = 450; x <= 530; x += 10) { await drag("mouseMoved", x); await sleep(40); } await drag("mouseReleased", 530, { buttons: 0 }); await sleep(900);
  const val = async (name, re) => { clicks[name] = await js(`(()=>{const e=[...document.querySelectorAll('*')].filter(e=>!e.children.length&&e.getBoundingClientRect().width&&e.getBoundingClientRect().x<520&&e.getBoundingClientRect().y>485&&${re}.test(e.textContent.trim())).pop();if(!e)return null;e.scrollIntoView({block:'center'});${B}})()`); await sleep(500); console.log("VAL", name, clicks[name]); if (clicks[name]) await shot(name); };
  await shot("tree");
  clicks.badge = await js(`(()=>{const e=[...document.querySelectorAll('button')].find(e=>/DMI$/.test(e.textContent.trim())&&e.getBoundingClientRect().width);${B}})()`); await click(clicks.badge[0] + clicks.badge[2] / 2, clicks.badge[1] + clicks.badge[3] / 2); await sleep(2500); await sel("area"); await shot("dmi");
  if (process.env.MAKER === "lenovo") { await val("keyV", /^DEMO1-BENCH/); await val("snV", /^PF0DEMO1/); }
  if (process.env.MAKER === "apple") { await box("note", /^(Серийный номер начинается|Серийный номер .*плат|The serial does not begin)/); await shot("note"); }
  if (M.rows) { await click(clicks.area[0] + 130, clicks.area[1] + clicks.area[3] / 2); await sleep(400); await key("ArrowRight", 39); await sel("area2"); await shot("list"); for (const [n, re, i] of M.rows) { await row(n, re, i); await shot(n); await val(n + "V", /^(DEMO1-BENCH|RCDEMO|NHQDEMO|NBDEM|5CGDEMO|00112233|7RXPDEMO|DEMO0000)/); } }
  if (process.env.MAKER === "huawei") { await key("ArrowLeft", 37); await key("ArrowLeft", 37); await row("key", /MSDM/); await shot("key"); }
  if (process.env.MAKER === "acer") {
    // The machine's own key: a record after the NVRAM, found by its length and the first dash. Then the same search in the compressed section, where every Acer image has one and the same placeholder.
    const find = async (n) => { if (!(await js(`[...document.querySelectorAll('input')].some(e=>/search|text/.test(e.type)&&e.getBoundingClientRect().width>100)`)) || n) { await press(/^(Найти|Find)\|/, 1, "find" + n); await sleep(600); }
      clicks["field" + n] = await js(`(()=>{const e=[...document.querySelectorAll('input')].filter(e=>/search|text/.test(e.type)&&e.getBoundingClientRect().width>100).pop();e.focus();e.select();${B}})()`); await cdp("Input.insertText", { text: "1D 00 00 00 ?? ?? ?? ?? ?? 2D" }); await sleep(600); await shot("typed" + n); await key("Enter", 13, "\r"); await sleep(5000); await shot("found" + n); };
    const reveal = async (n) => { const re = /^(Показать узел под курсором|(Show|Reveal)[^|]*(caret|cursor))/i; const p = await js(`(()=>{const e=[...document.querySelectorAll('button')].filter(e=>${re}.test([e.getAttribute('aria-label'),e.title].join('|'))&&e.getBoundingClientRect().width).pop();if(!e)return null;${B}})()`); clicks["reveal" + n] = p; if (p) { await click(p[0] + p[2] / 2, p[1] + p[3] / 2); await sleep(5000); await sel("node" + n); await shot("node" + n); } };
    await find(""); await reveal(""); console.log("NODE", await js("document.body.innerText.slice(0,2500)"));
    if (process.env.PROBE) return;
    await row("vol", /FFSv3/); await key("ArrowRight", 39); let b = await sel("vol"); await click(b[0] + 130, b[1] + 33); await sleep(800); await key("ArrowRight", 39); b = await sel("file"); await click(b[0] + 130, b[1] + 33); await sleep(800); b = await sel("sec"); await shot("sec");
    for (const type of ["mousePressed", "mouseReleased"]) await cdp("Input.dispatchMouseEvent", { type, x: b[0] + 130, y: b[1] + 11, button: "right", clickCount: 1 }); await sleep(900); await item("unpack", /^(Open Decompressed|Открыть распаков)/, "ctx"); await sleep(6000); await shot("part");
    await find("2"); await reveal("2"); }
  console.log(JSON.stringify(clicks));
};
