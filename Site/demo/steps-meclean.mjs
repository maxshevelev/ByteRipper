// The frames of the film on Clear ME and Unlock FD: SCENE=acer (Acer_AN517_16MB.bin cleaned, then unlocked, then both undone), twin (NM-E231_after.bin cleaned beside NM-E231_before.bin), imac (iMac_27_8MB.bin, whose OEM settings are gone).
export default async ({ cdp, shot, press, sleep, js, click, drop, clicks }) => {
  const scene = process.env.SCENE ?? "acer", B = "const b=e.getBoundingClientRect();return [b.x,b.y,b.width,b.height]", mid = (b) => [b[0] + b[2] / 2, b[1] + b[3] / 2];
  const box = async (name, list, need = true) => { const b = await js(`(()=>{const e=${list}.filter(e=>e.getBoundingClientRect().width).at(-1);if(!e)return null;${B}})()`); if (!b && need) throw Error("nothing for " + name); clicks[name] = b; console.log("BOX", name, b?.map(Math.round)); return b; };
  const all = (sel, re) => `[...document.querySelectorAll('${sel}')].filter(e=>${re}.test((e.innerText||'').trim()))`, wait = async (what, ms = 60000) => { for (let t = 0; t < ms; t += 300) { if (await js(what)) return; await sleep(300); } throw Error("waited for " + what); };
  const over = async (b) => { const [x, y] = mid(b); await cdp("Input.dispatchMouseEvent", { type: "mouseMoved", x, y, button: "none", buttons: 0 }); await sleep(500); };
  const settled = async () => { await sleep(2500); await wait(`!/Loading|Загрузка|Чтение ME|Reading (the )?ME/.test(document.querySelector('.me-content').innerText+document.querySelector('.me-tool').parentElement.innerText)`); await sleep(800); };
  const DLG = "[...document.querySelectorAll('dialog[open]')]", FILE = { acer: "Acer_AN517_16MB.bin", twin: "NM-E231_after.bin", imac: "iMac_27_8MB.bin" }[scene];
  // The rows of the summary or of the configuration, and of an open dialog: the name with the value, and where it stands.
  const rows = (n) => js(`[...document.querySelectorAll('.me-content .tool-detail-row')].map(e=>{const b=e.getBoundingClientRect();return {n:e.innerText.replace(/\\s+/g,' '),r:[b.x,b.y,b.width,b.height]}}).filter(e=>e.r[2])`).then((r) => { clicks[n] = r; console.log("ROWS", n, r.filter((x) => /^(File System|EOM on|Manufacturing Lock)/.test(x.n)).map((x) => x.n)); });
  const texts = async (n) => { await box(n, DLG); clicks[n + "rows"] = await js(`[...${DLG}.at(-1).querySelectorAll('.me-clean-row,p,h3,label,button')].map(e=>{const b=e.getBoundingClientRect();return {t:e.innerText.replace(/\\s+/g,' '),r:[b.x,b.y,b.width,b.height]}})`); console.log("DLG", n, await js(`${DLG}.at(-1).innerText`)); };
  const btn = (n, label) => box(n, `[...document.querySelectorAll('.me-clean')].filter(e=>e.getAttribute('aria-label')==='${label}')`);
  const act = async (n, label) => { const b = await btn(n + "btn", label); await over(b); await shot(n + "btn"); await click(...mid(b)); await wait(`${DLG}.some(d=>d.querySelector('button.is-default'))`); await sleep(900); await texts(n + "dlg"); await shot(n + "dlg"); };
  const agree = async (n) => { const b = await box(n + "ok", `[...document.querySelectorAll('dialog[open] button.is-default')]`); await over(b); await shot(n + "ok"); await click(...mid(b)); await wait(`!${DLG}.length`); await settled(); };
  const tab = async (n, k) => { clicks.tabs = await js(`[...document.querySelectorAll('.me-tab')].map(e=>{${B}})`); await click(...mid(clicks.tabs[k])); await sleep(1200); await rows(n); await shot(n); };
  // Undo is a command of the Edit menu, under the program's own menu; the menu says what it takes back.
  const undo = async (n) => { await click(700, 300); await sleep(600); await click(28, 22); await sleep(700); clicks.menu = [28, 22]; await shot(n + "app"); const t = await box(n + "top", all("[role^=menuitem]", /^(Правка|Edit)$/)); await over(t); const re = /^(Отменить|Undo)/; if (!(await js(`${all("[role^=menuitem]", re)}.length`))) await click(...mid(t)); await sleep(500); const b = await box(n + "item", all("[role^=menuitem]", re)); console.log("UNDO", await js(`${all("[role^=menuitem]", re)}.at(-1).innerText`)); await over(b); await shot(n + "menu"); await click(...mid(b)); await settled(); await rows(n); await shot(n); };
  await drop(FILE); await press(/(Миникарта|Minimap)/i); await sleep(800); await shot("one");
  if (scene === "twin") { await drop("NM-E231_before.bin", 1000, 400); await sleep(3000); await click(500, 300); await sleep(600); await shot("two"); }
  await press(/^(Инструменты|Tools)\|/, 1, "tools"); await sleep(500); const it = await box("toolsitem", all("[role^=menuitem],[role=option]", /^ME Analyzer/)); await over(it); await shot("menu"); await click(...mid(it));
  await wait(`document.querySelectorAll('.me-content .tool-detail-row').length>5`); await wait(`[...document.querySelectorAll('.me-clean')].some(e=>!e.disabled)`); await settled(); await rows("sum"); await shot("sum");
  if (scene === "acer") { await tab("conf", 1); clicks.head = await js(`[...document.querySelectorAll('.me-configuration-heading *')].filter(e=>!e.children.length&&e.innerText?.trim()).map(e=>{const b=e.getBoundingClientRect();return [e.innerText,b.x,b.y,b.width,b.height]})`); await tab("sum1", 0); }
  await act("clean", "Clear ME");
  // The OEM settings are gone: the second page lists what cannot be read and offers a file or Intel's defaults, the third asks.
  if (scene === "imac") {
    const next = async (n) => { const b = await box(n + "next", "[...document.querySelectorAll('dialog[open] button.is-default')]"); await over(b); await shot(n + "next"); await click(...mid(b)); await sleep(1200); await texts(n); await shot(n); };
    const pick = async (n, re) => { const b = await box(n + "opt", all("dialog[open] label", re)); await click(b[0] + 9, b[1] + b[3] / 2); await sleep(900); await texts(n); await shot(n); };
    await next("lost"); await pick("file", /^(Взять|Take)/); await pick("asis", /^(Очистить|Clear)/); await next("ask"); return; }
  await agree("clean"); await rows("cleaned"); await shot("cleaned");
  if (scene === "twin") { clicks.same = await js(`(()=>{const e=document.querySelector('.toolbar-identical');if(!e)return null;${B}})()`); console.log("SAME", clicks.same); return; }
  await act("unlock", "Unlock FD"); await agree("unlock");
  // What has been done is told on a dialog with the new access rights; it is closed before anything else can be pressed.
  await wait(`document.querySelector('dialog.me-unlocked-dialog')?.open`); await sleep(1000); await texts("rights"); clicks.rightstables = await js(`[...document.querySelectorAll('.me-unlocked-tables > *')].map(e=>{${B}})`); await shot("rights");
  { const b = await box("close", all("dialog[open] button", /^(Закрыть|Close)$/)); await over(b); await shot("close"); await click(...mid(b)); await wait(`!${DLG}.length`); await settled(); }
  await rows("unlocked"); await shot("unlocked");
  await undo("undo1"); await undo("undo2");
};
