// The frames of the film on search: text in any encoding, hex and GUIDs, the results; the tree by names and by contents, through compressed and encoded nodes; recent queries, the pattern library and its shared folder.
// SCENE=dump (the default), tree, lenv or library, each with FILM=search/SCENE; each run opens demo/Lenovo_BIOS_16MB.bin itself.
import fs from "node:fs";
export default async ({ cdp, shot, press, sleep, js, click, drop, clicks, lang }) => {
  const R = lang === "ru", scene = process.env.SCENE ?? "dump";
  const mouse = (type, x, y, o = {}) => cdp("Input.dispatchMouseEvent", { type, x, y, button: "left", buttons: type === "mouseReleased" ? 0 : 1, clickCount: 1, ...o });
  const hover = async (x, y) => { await mouse("mouseMoved", x, y, { button: "none", buttons: 0 }); await sleep(400); };
  const keyDown = async (key, code, vk, mods = 0) => { for (const type of ["keyDown", "keyUp"]) await cdp("Input.dispatchKeyEvent", { type, key, code, windowsVirtualKeyCode: vk, modifiers: mods, text: type === "keyDown" && key === "Enter" ? "\r" : undefined }); };
  const enter = () => keyDown("Enter", "Enter", 13);
  const box = (sel) => js(`(()=>{const e=${sel};if(!e)return null;const b=e.getBoundingClientRect();return [b.x,b.y,b.width,b.height]})()`);
  const visible = `e=>{const b=e.getBoundingClientRect();return b.width&&b.height}`;
  // The text field of a find bar: the dump's (the widest) or the tree's (inside the tool panel, at the right).
  const fieldSel = (where) => where === "tree" ? `[...document.querySelectorAll('input')].filter(${visible}).filter(e=>e.getBoundingClientRect().x<440).sort((a,b)=>b.getBoundingClientRect().width-a.getBoundingClientRect().width)[0]` : `[...document.querySelectorAll('input[role=combobox]')].filter(${visible}).sort((a,b)=>b.getBoundingClientRect().x-a.getBoundingClientRect().x)[0]`;
  const type = async (text, where = "dump", name) => { const b = await box(fieldSel(where)); if (name) clicks[name] = b; await js(`(()=>{const e=${fieldSel(where)};e.focus();e.select();return 1})()`); await cdp("Input.insertText", { text }); await sleep(500); };
  const select = (label) => js(`[...document.querySelectorAll('select')].filter(${visible}).find(e=>e.getAttribute('aria-label')==='${label}')?.selectedOptions[0]?.textContent`);
  const bar = () => js(`[...document.querySelectorAll('[role=status],output,.find-bar-status,[aria-live]')].filter(${visible}).map(e=>e.textContent.trim()).filter(Boolean).join(' / ')`);
  const ui = async (n) => fs.writeFileSync(`${process.env.UI_DIR ?? "/tmp"}/ui-${scene}-${n}.txt`, await js(`[...document.querySelectorAll('button,[role=button],input,select,[role=menuitem],[role=option],[role=row],[role=treeitem],[role=tab],[role=checkbox],[role=radio],label,h2,h3')].filter(${visible}).map(e=>{const b=e.getBoundingClientRect();return [e.tagName,e.getAttribute('role')||'',Math.round(b.x),Math.round(b.y),Math.round(b.width),Math.round(b.height),e.getAttribute('aria-label')||'',e.title||'',(e.value||'').slice(0,30),e.innerText?.replace(/\\s+/g,' ').trim().slice(0,90)].join(' | ')}).join('\\n')`));
  const named = async (name, label) => { clicks[name] = await box(`[...document.querySelectorAll('button,select,[role=button]')].filter(${visible}).find(e=>e.getAttribute('aria-label')===${JSON.stringify(label)}||e.title===${JSON.stringify(label)})`); return clicks[name]; };
  const at = (b) => click(b[0] + b[2] / 2, b[1] + b[3] / 2);
  // Measured boxes for the outlines, in the language being shot: what press() would click, the smallest element whose text matches,
  // the union of several, and the text typed into a field.
  const pb = async (name, re) => { clicks[name] = await js(`(()=>{const r=${re};for(const e of document.querySelectorAll('button,[role=button],[role=treeitem],[role=menuitem],[role=row],a,li,span')){const s=[e.getAttribute('aria-label'),e.title,e.textContent.length<90?e.textContent:''].join('|');const b=e.getBoundingClientRect();if(b.width&&b.height&&r.test(s))return [b.x,b.y,b.width,b.height]}return null})()`); return clicks[name]; };
  const tb = async (name, re, ymax = 9999) => { clicks[name] = await js(`(()=>{let m=null,a=1e9;for(const e of document.querySelectorAll('body *')){const b=e.getBoundingClientRect();if(!b.width||!b.height||b.y>${ymax})continue;if(!${re}.test((e.innerText??'').trim()))continue;if(b.width*b.height<a){a=b.width*b.height;m=[b.x,b.y,b.width,b.height]}}return m})()`); return clicks[name]; };
  const ub = async (name, list) => { clicks[name] = await js(`(()=>{const l=${list}.filter(${visible}).map(e=>e.getBoundingClientRect());if(!l.length)return null;const x=Math.min(...l.map(b=>b.x)),y=Math.min(...l.map(b=>b.y));return [x,y,Math.max(...l.map(b=>b.right))-x,Math.max(...l.map(b=>b.bottom))-y]})()`); return clicks[name]; };
  const typed = async (name, where) => { clicks[name] = await js(`(()=>{const e=${fieldSel(where)};const c=getComputedStyle(e),x=document.createElement('canvas').getContext('2d');x.font=c.font;const b=e.getBoundingClientRect(),w=x.measureText(e.value).width;return [b.x+parseFloat(c.paddingLeft)+parseFloat(c.borderLeftWidth)-3,b.y+3,w+6,b.height-6]})()`); return clicks[name]; };
  const opts = (re) => `[...document.querySelectorAll('[role=option],[role^=menuitem]')].filter(e=>${re}.test(e.innerText.trim()))`;
  const nameInputs = (re) => `[...document.querySelectorAll('input')].filter(e=>${re}.test(e.value))`;
  // The row selected in the tree, and the rows of the contents search's results, as they stand when the frame is taken.
  const selected = async (name) => { clicks[name] = await box(`[...document.querySelectorAll('[role=treeitem][aria-selected=true]')].filter(${visible}).at(-1)`); };
  const results = async (name) => { clicks[name] = await js(`[...document.querySelectorAll('button')].filter(${visible}).filter(e=>e.getBoundingClientRect().width>300&&/^(LZMA|XOR)/.test(e.innerText.trim())).map(e=>{const b=e.getBoundingClientRect();return [b.x,b.y,b.width,b.height]})`); };

  await drop("Lenovo_BIOS_16MB.bin"); await press(/(Миникарта|Minimap)/i); await sleep(1200);
  if (scene === "dump") {
    await shot("opened"); await pb("findB", /^(Найти|Find)\|/); await press(/^(Найти|Find)\|/, 1, "find"); await sleep(600); await shot("bar"); await ui("bar");
    await named("enc", R ? "Кодировка" : "Encoding"); await named("smart", R ? "Умный поиск" : "Smart Search"); await named("list", R ? "Результаты поиска" : "Search Results");
    await type("Lenovo", "dump", "field"); await typed("tx1", "dump"); await shot("t1-typed"); await enter(); await sleep(2500); await shot("t1-found"); await tb("count1", /^\d+ (из|of) \d+$/); console.log("T1", await select(R ? "Кодировка" : "Encoding"), "|", await bar());
    // The encoding list, open: the browser draws a select's list outside the page, where a screenshot does not reach, so for this one frame
    // a list of the field's own options stands where the browser puts it, under the field and as wide, the chosen one marked; then it goes.
    await named("enc1", R ? "Кодировка" : "Encoding");
    clicks.encList = await js(`(()=>{const s=[...document.querySelectorAll('select')].find(e=>e.getAttribute('aria-label')===${JSON.stringify(R ? "Кодировка" : "Encoding")}&&e.offsetParent);const b=s.getBoundingClientRect(),cs=getComputedStyle(s);
      const l=document.createElement('div');l.id='__enclist';l.style.cssText=\`position:fixed;left:\${b.left}px;top:\${b.bottom+3}px;min-width:\${b.width}px;z-index:99999;padding:5px;border-radius:8px;background:#2a2a2c;border:1px solid #4a4a4e;box-shadow:0 10px 30px rgba(0,0,0,.5);font:\${cs.fontSize} \${cs.fontFamily};color:#e8e8e8\`;
      for(const o of s.options){const d=document.createElement('div');d.textContent=o.textContent;d.style.cssText='padding:4px 18px 4px 10px;border-radius:5px;white-space:nowrap'+(o.selected?';background:#0a64d6;color:#fff':'');l.appendChild(d)}
      document.body.appendChild(l);const r=l.getBoundingClientRect();return [r.x,r.y,r.width,r.height]})()`);
    await sleep(300); await shot("enc-open"); await js(`(()=>{document.getElementById('__enclist')?.remove();return 1})()`); console.log("ENCLIST", JSON.stringify(clicks.encList));
    await type("SecureBoot"); await typed("tx2", "dump"); await shot("t2-typed"); await enter(); await sleep(2500); await shot("t2-found"); await named("enc2", R ? "Кодировка" : "Encoding"); await named("smart2", R ? "Умный поиск" : "Smart Search"); await named("caseB", R ? "С учётом регистра" : "Case Sensitive"); { const m = clicks.smart2; await click(m[0] + m[2] / 2, m[1] + m[3] / 2); await sleep(1500); await shot("t2-smartoff"); console.log("SMART OFF", await select(R ? "Кодировка" : "Encoding"), "|", await bar()); await click(m[0] + m[2] / 2, m[1] + m[3] / 2); await sleep(1500); } // Smart Search turned off, shot, and on again for the searches after it console.log("T2", await select(R ? "Кодировка" : "Encoding"), "|", await bar());
    await type("5473C07A-3DCB-4DCA-BD6F-1E9689E7349A"); await typed("tx3", "dump"); await shot("t3-typed"); await enter(); await sleep(2500); await shot("t3-found"); console.log("T3", await select(R ? "Кодировка" : "Encoding"), "|", await bar());
    await type("24 ?? 4D 49"); await typed("tx4", "dump"); await shot("t4-typed"); await enter(); await sleep(2500); await shot("t4-found"); console.log("T4", await select(R ? "Кодировка" : "Encoding"), "|", await bar());
    await type("5473C07A-3DCB-4DCA-BD6F-1E9689E7349A"); await enter(); await sleep(2500);
    await at(clicks.list); await sleep(1500); await shot("t5-list"); await ui("list");
    clicks.row2 = await box(`[...document.querySelectorAll('*')].filter(${visible}).filter(e=>e.children.length<40&&/^00EDACD4/.test(e.innerText?.trim()??'')).at(0)`); console.log("ROW2", clicks.row2);
    await click(clicks.row2[0] + 300, clicks.row2[1] + clicks.row2[3] / 2); await sleep(2000); await shot("t5-row2");
    return;
  }
  if (scene === "library") {
    await press(/^(Найти|Find)\|/, 1, "find");
    for (const q of ["Lenovo", "SecureBoot", "5473C07A-3DCB-4DCA-BD6F-1E9689E7349A", "24 ?? 4D 49"]) { await type(q, "dump", "field"); await enter(); await sleep(2200); }
    await type("", "dump"); await sleep(300); await shot("h-before");
    await pb("menuB", /^(Меню поиска|Search [Mm]enu)\|/); await press(/^(Меню поиска|Search [Mm]enu)\|/, 1, "menu"); await sleep(900); await shot("h-menu"); await ui("hmenu"); await ub("recent", opts('/^"/'));
    const opt = async (name, re) => { const b = await box(`[...document.querySelectorAll('[role=option],[role^=menuitem]')].filter(${visible}).filter(e=>${re}.test(e.innerText.trim())).at(-1)`); if (!b) throw Error("no option " + re); clicks[name] = b; await hover(b[0] + b[2] / 2, b[1] + b[3] / 2); return b; };
    await opt("h2", /SecureBoot/); await shot("h-pick"); await at(clicks.h2); await sleep(2500); await shot("h-found"); await named("enc3", R ? "Кодировка" : "Encoding"); console.log("H", await select(R ? "Кодировка" : "Encoding"), "|", await bar());
    await type("24 ?? 4D 49"); await enter(); await sleep(2200);
    await press(/^(Меню поиска|Search [Mm]enu)\|/); await sleep(900); await opt("save", /^(Сохранить шаблон поиска|Save Search Pattern)/); await shot("s-menu"); await at(clicks.save); await sleep(1200); await shot("s-dialog");
    const dlgInput = `[...document.querySelectorAll('[role=dialog] input, dialog input')].filter(${visible})[0]`;
    clicks.sname = await box(dlgInput); await js(`(()=>{const e=${dlgInput};e.focus();e.select();return 1})()`); await cdp("Input.insertText", { text: R ? "Сигнатура $DMI" : "$DMI signature" }); await sleep(600); await shot("s-named");
    await pb("addB", /^\|\|(Добавить|Add)$/); await press(/^\|\|(Добавить|Add)$/, 1, "add"); await sleep(1500); await shot("s-added"); await sleep(3500);
    await press(/^(Меню поиска|Search [Mm]enu)\|/); await sleep(900); await shot("s-inmenu"); await ui("sinmenu"); await ub("dmiOpt", opts('/(Сигнатура \\$DMI|\\$DMI signature)/'));
    await opt("manage", /^(Управление шаблонами поиска|Manage Search Patterns)/); await shot("m-menu"); await at(clicks.manage); await sleep(1500); await shot("m-settings"); await ui("msettings"); await ub("dmiRow", nameInputs('/(Сигнатура \\$DMI|\\$DMI signature)/')); await pb("moveB", /\|(Переместить|Move)…$/);
    // The shared folder. A headless browser shows no folder picker, so the picker is answered with a folder of the browser's own storage,
    // where another machine's library file already lies, written as the program writes it: two patterns kept on that machine.
    const other = { device: "8F1C2A4E-6B3D-4E5F-9A70-1B2C3D4E5F60", machine: R ? "Ноутбук на втором столе" : "Laptop on the second bench" };
    const t = "2026-12-20T10:00:00.000Z", entry = (id, name, pattern, encoding, k) => ({ caseSensitive: false, device: other.device, encoding, id, modifiedAt: t, name, pattern, sortKey: k });
    const file = JSON.stringify({ entries: [entry("2B6E1D4A-0C3F-4A1B-8E2D-5F6A7B8C9D01", R ? "Заголовок тома _FVH" : "Volume header _FVH", "_FVH", "ascii", 1024), entry("7C1D2E3F-4A5B-4C6D-9E8F-0A1B2C3D4E02", R ? "Таблица разделов ME $FPT" : "ME partition table $FPT", "$FPT", "ascii", 2048)], format: 1, machine: other.machine, tombstones: [], vector: { [other.device]: 2 } }, null, 2);
    const hash = await js(`crypto.subtle.digest('SHA-256',new TextEncoder().encode(${JSON.stringify(other.device)})).then(b=>[...new Uint8Array(b)].slice(0,6).map(x=>x.toString(16).padStart(2,'0')).join('').toUpperCase())`);
    await js(`(async()=>{const r=await navigator.storage.getDirectory();const d=await (await r.getDirectoryHandle('OneDrive',{create:true})).getDirectoryHandle('ByteRipper',{create:true});const f=await d.getFileHandle(${JSON.stringify(`ByteRipper Patterns (${hash}).json`)},{create:true});const w=await f.createWritable();await w.write(${JSON.stringify(file)});await w.close();window.showDirectoryPicker=async()=>d;return 1})()`);
    await press(/\|(Переместить|Move)…$/, 1, "move"); await sleep(3000); await shot("f-ask");
    const merge = await box(`[...document.querySelectorAll('button')].filter(${visible}).filter(e=>/^(Объединить|Merge)$/.test(e.innerText.trim())).at(-1)`); clicks.merge = merge; await hover(merge[0] + merge[2] / 2, merge[1] + merge[3] / 2); await shot("f-ask2"); await at(merge); await sleep(3000); await shot("f-merged"); await ui("fmerged"); await tb("folder", /^(Папка библиотеки|Library folder)/); await ub("rows", nameInputs('/(_FVH|\\$FPT|\\$DMI)/'));
    await press(/^(Close|Закрыть)[^|]*(Шаблоны поиска|Search Patterns)/i); await sleep(1000);
    await press(/^(Меню поиска|Search [Mm]enu)\|/); await sleep(900); await opt("fvh", /_FVH/); await shot("f-menu"); await at(clicks.fvh); await sleep(2500); await shot("f-found"); console.log("F", await bar());
    console.log("FOLDER", await js(`(async()=>{const r=await navigator.storage.getDirectory();const d=await (await r.getDirectoryHandle('OneDrive')).getDirectoryHandle('ByteRipper');const n=[];for await(const k of d.keys())n.push(k);return n.join(' / ')})()`));
    return;
  }
  await press(/^(Инструменты|Tools)\|/, 1, "tools"); await sleep(600);
  const item = async (name, re) => { const b = await box(`[...document.querySelectorAll('[role^=menuitem],[role=option]')].filter(${visible}).filter(e=>${re}.test(e.innerText.trim())).at(-1)`); if (!b) throw Error("no item " + re); clicks[name] = b; await hover(b[0] + b[2] / 2, b[1] + b[3] / 2); return b; };
  await at(await item("uefi", /^(Структура UEFI|UEFI Structure)/)); await sleep(5000);
  // The tool panel is widened, so that the names in the tree and in the results are read whole.
  await mouse("mouseMoved", 440, 400, { button: "none", buttons: 0 }); await mouse("mousePressed", 440, 400); for (let x = 450; x <= 580; x += 10) { await mouse("mouseMoved", x, 400); await sleep(30); } await mouse("mouseReleased", 580, 400); await sleep(1200);
  await shot("tree"); await ui("tree");
  if (scene === "tree") {
    await pb("magB", /^(Поиск в дереве|Search the tree|Tree search|Find in tree)/i); await press(/^(Поиск в дереве|Search the tree|Tree search|Find in tree)/i, 1, "magnifier"); await sleep(800); await shot("tbar");
    await type("SetupUtility", "tree", "tfield"); await shot("n-typed"); await enter(); await sleep(5000); await shot("n-found"); await selected("nrow1"); await named("next", R ? "Следующее совпадение" : "Next match"); await at(clicks.next); await sleep(3000); await shot("n-found2"); await selected("nrow2"); await ui("names");
    await press(/^(Найти|Find)\|/, 1, "find"); await type("Boot Menu", "dump", "field"); await enter(); await sleep(3000); await shot("b-dump"); await tb("nf", /^(Не найдено|Not found)$/); console.log("BDUMP", await bar()); await ui("bdump");
    await press(/^\|\|(Содержание|Содержимое|Contents)$/, 1, "contents"); await sleep(800); await shot("c-mode"); clicks.contB = await js(`(()=>{for(const e of document.querySelectorAll("body *"))if(/^(Содержание|Содержимое|Contents)$/.test((e.textContent??"").trim())&&!e.children.length){const b=(e.closest("button,[role=tab],[role=radio],label")??e).getBoundingClientRect();if(b.width)return [b.x,b.y,b.width,b.height]}return null})()`); // the segment itself, as it stands once chosen, not its label
    await named("all", R ? "Найти все" : "Find All"); await type("Boot Menu", "tree", "cfield"); await shot("c-typed"); await at(clicks.all); await sleep(9000); await shot("c-found"); await results("crows"); await ui("cfound");
    const result = (i) => box(`[...document.querySelectorAll('button')].filter(${visible}).filter(e=>e.getBoundingClientRect().width>300&&/^(LZMA|XOR)/.test(e.innerText.trim()))[${i}]`);
    clicks.r1 = await result(0); await at(clicks.r1); await sleep(2500); await shot("c-row1"); await selected("crow1sel");
    await click(clicks.r1[0] + clicks.r1[2] / 2, clicks.r1[1] + clicks.r1[3] / 2, 2); await sleep(5000); await shot("c-part"); await ui("cpart"); await tb("lzma", /^LZMA$/, 100);
  }
  if (scene === "lenv") {
    await press(/^(Поиск в дереве|Search the tree)/i, 1, "magnifier"); await sleep(800); await press(/^\|\|(Содержание|Содержимое|Contents)$/, 1, "contents"); await sleep(600);
    await named("all", R ? "Найти все" : "Find All");
    await press(/^(Найти|Find)\|/, 1, "find"); await type("PF0DEMO1", "dump", "field"); await enter(); await sleep(3000); await shot("x-dump"); await tb("nf", /^(Не найдено|Not found)$/); console.log("XDUMP", await bar());
    await type("PF0DEMO1", "tree", "cfield"); await at(clicks.all); await sleep(9000); await shot("x-found"); await results("xrows"); await ui("xfound");
    clicks.x1 = await box(`[...document.querySelectorAll('button')].filter(${visible}).filter(e=>e.getBoundingClientRect().width>300&&/^XOR/.test(e.innerText.trim()))[0]`); await at(clicks.x1); await sleep(2500); await shot("x-row1"); await selected("xsel"); await results("xrows2");
    const r2 = clicks.xrows2[0]; await click(r2[0] + r2[2] / 2, r2[1] + r2[3] / 2, 2); await sleep(5000); await shot("x-part"); await ui("xpart"); await tb("xlenv", /^(LENV|Блок LENV|LENV block)/, 100);
  }
};
