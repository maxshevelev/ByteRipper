// The frames of the film on a BIOS in two chips: join the two files, look at the whole image, update a microcode, save the two parts.
// The pickers are the browser's own windows, which headless Chrome has not got: they are answered from the page's private folder, with real files.
export default async ({ cdp, shot, press, sleep, js, click, drop, clicks }) => {
  const SECOND = "SPI_207018_128Mbit.orig.bin";
  const leaf = (re, last = false) => js(`(()=>{const r=${re};const l=[...document.querySelectorAll('*')].filter(e=>{const b=e.getBoundingClientRect();return b.width&&b.height&&e.children.length<2&&r.test(e.textContent.trim())});const e=${last}?l.at(-1):l[0];if(!e)return null;const b=e.getBoundingClientRect();return [b.x,b.y,b.width,b.height]})()`);
  const need = async (re, last) => { const b = await leaf(re, last); if (!b) throw Error("nothing matches " + re); return b; };
  const must = async (...a) => { const p = await press(...a); if (!p) throw Error("no " + a[0]); return p; };
  const on = async (name, b, right) => { const p = [b[0] + Math.min(b[2] / 2, 60), b[1] + b[3] / 2]; clicks[name] = p; await click(...p); if (right) { await sleep(400); for (const type of ["mousePressed", "mouseReleased"]) await cdp("Input.dispatchMouseEvent", { type, x: p[0], y: p[1], button: "right", clickCount: 1 }); } await sleep(700); };
  const dialog = () => js(`(()=>{const e=[...document.querySelectorAll('dialog[open],[role=dialog],[role=alertdialog]')].filter(e=>e.getBoundingClientRect().width).pop();if(!e)return null;const b=e.getBoundingClientRect();return [b.x,b.y,b.width,b.height,e.innerText.replace(/\\s+/g,' ').slice(0,500)]})()`);
  const menu = async (n, top, item) => { clicks.menu = [28, 22]; await click(28, 22); await sleep(700); for (let i = 0; i < 2 && !(await leaf(item)); i++) { await on(n + "top", await need(top)); } await shot(n); clicks[n + "item"] = await need(item); const b = clicks[n + "item"]; await click(b[0] + 40, b[1] + b[3] / 2); await sleep(2500); };
  const said = async (n) => { const d = await dialog(); clicks[n] = d?.slice(0, 4); console.log("DIALOG", n, d?.[4]); await shot(n); };
  await js(`(async()=>{const d=await navigator.storage.getDirectory(),h=await d.getFileHandle('${SECOND}',{create:true}),w=await h.createWritable();await w.write(await (await fetch('/demo/${SECOND}')).blob());await w.close();const out=await d.getDirectoryHandle('BIOS',{create:true});window.out=out;window.showOpenFilePicker=async()=>[h];window.showDirectoryPicker=async()=>out})()`);
  const FIT = /^\|\|(Таблица FIT|FIT Table)/, UEFI = /^\|\|(Структура UEFI|UEFI Structure)/, TOOLS = /^(Инструменты|Tools|Таблица FIT|FIT Table|Структура UEFI|UEFI Structure)\|/;
  await drop("SPI_C84017_64Mbit.orig.bin"); await press(/(Миникарта|Minimap)/i); await sleep(1500); await shot("one");
  await must(TOOLS, 1, "tools"); await must(UEFI); await sleep(5000); await shot("onetree"); console.log("ONE", (await js("document.body.innerText")).replace(/\s+/g, " ").slice(0, 900));
  // The panel is closed for the joining: an open tree kept the first chip's regions.
  if (!process.env.STALE) { await on("shut", [329 * 1.28 - 8, 45 * 1.28 - 8, 16, 16]); await sleep(600); await shot("shut"); }
  await menu("file", /^(Файл|File)$/, /^(Дописать файл в конец|Append File)/); await sleep(5000); await shot("joined"); console.log("TWO", (await js("document.body.innerText")).replace(/\s+/g, " ").slice(0, 1200));
  await menu("seg", /^(Сегменты|Segments)$/, /^(Сегменты…|Segments…)$/); await said("form"); await must(/^\|\|(Закрыть|Close)$/, 1, "close"); await shot("closed");
  if (process.env.STALE) { await sleep(20000); await shot("stale"); console.log("STALE", (await js("document.body.innerText")).replace(/\s+/g, " ").slice(0, 400)); return; }
  await must(TOOLS, 1, "tools2"); await shot("toolmenu0"); await must(UEFI, 1, "uefiItem"); await sleep(8000); await shot("tree"); console.log("TREE", (await js("document.body.innerText")).replace(/\s+/g, " ").slice(0, 500)); clicks.bios = await leaf(/^BIOS region$/); clicks.me = await leaf(/^ME region$/);
  await must(TOOLS, 1, "tools3"); await shot("toolmenu"); await must(FIT, 1, "fitItem"); await sleep(8000); await shot("fit"); console.log("FIT", (await js("document.body.innerText")).replace(/\s+/g, " ").slice(0, 1500));
  const r = await js(`(()=>{const c=[...document.querySelectorAll('*')].find(e=>e.children.length<2&&e.textContent.trim().startsWith('CPUID 806D1')&&e.getBoundingClientRect().width).getBoundingClientRect();return [c.x,c.y,c.width,c.height]})()`); clicks.row = r;
  await on("rowc", [150, r[1] - 23, 60, r[3]], true); await shot("context"); await must(/(Заменить микрокод|Replace Microcode)/, 1, "replace"); await sleep(3000);
  await js(`(()=>{const e=[...document.querySelectorAll('input')].filter(e=>/search|text/.test(e.type)&&e.getBoundingClientRect().width>100).pop();e.focus();return 1})()`); await cdp("Input.insertText", { text: "806D1" }); await sleep(1500);
  const f = await js(`(()=>{const b=[...document.querySelectorAll('tbody tr')].find(e=>e.getBoundingClientRect().width&&e.innerText.trim().startsWith('806D1')&&/20\\d\\d-/.test(e.innerText)).getBoundingClientRect();return [b.x,b.y,b.width,b.height]})()`); clicks.found = f; await on("pick", [f[0] + 330, f[1], 60, f[3]]); await shot("picked");
  await must(/^\|\|?(Обновить|Update|Заменить|Replace)$/, 1, "ok"); await sleep(8000); await said("updated"); await must(/^\|\|?OK$/, 1, "okd"); await sleep(1500); await shot("after");
  await menu("seg2", /^(Сегменты|Segments)$/, /^(Сегменты…|Segments…)$/); await sleep(1500); await said("form2"); clicks.changed = await leaf(/(изменён|modified|changed|edited)/i, true);
  await must(/^\|\|(Сохранить всё отдельными|Save All)/, 1, "save"); await sleep(6000); await said("saving"); await must(/^\|\|(Сохранить|Save)$/, 1, "saveOk"); await sleep(6000); await said("saved"); console.log("TEXT", (await js("document.body.innerText")).replace(/\s+/g, " ").slice(-700));
  console.log("FILES", await js(`(async()=>{const l=[];for await(const [n,h] of window.out.entries()){const f=await h.getFile(),a=await crypto.subtle.digest('SHA-256',await f.arrayBuffer());l.push(n+' '+f.size+' '+[...new Uint8Array(a)].map(x=>x.toString(16).padStart(2,'0')).join('').slice(0,16))}return l.join(' | ')})()`));
  console.log(JSON.stringify(clicks));
};
