// The frames of the film on the EC event log, one run per dump: SCENE=d562 (a read of the controller's chip), d711 (another board's) and bios (the EC copy in a BIOS dump, which has no log).
export default async ({ cdp, shot, press, sleep, js, click, drop, clicks }) => {
  const scene = process.env.SCENE ?? "d562", file = { d562: "NM-D562_EC.bin", d711: "NM-D711_EC.bin", bios: "NM-D562_BIOS.bin" }[scene];
  const B = `const b=e.getBoundingClientRect();return [b.x,b.y,b.width,b.height]`, to = (x, y) => cdp("Input.dispatchMouseEvent", { type: "mouseMoved", x, y, button: "none", buttons: 0 });
  const TOOLS = /^(Инструменты|Tools)\|/, UEFI = /^(Структура UEFI|UEFI Structure)/, EC = /^EC Firmware \(ITE/i, RUN = /^(Рабочие данные EC|EC run-time data)/i, LOG = /^(Журнал событий|Event log)/i, FREE = /^(Свободное место|Free space)/i;
  const row = async (name, re) => { const b = await js(`(()=>{const e=[...document.querySelectorAll('[role=treeitem],[role=row]')].find(e=>e.getBoundingClientRect().width&&${re}.test(e.innerText.trim()));if(!e)return null;${B}})()`); if (!b) throw Error("no row " + re); clicks[name] = b; return b; };
  // Opens a branch by its arrow, which stands 10 px into the row, 16 px further for every level.
  const open = async (name, re, level) => { const b = await row(name, re); clicks[name + "c"] = [b[0] + 10 + 16 * level, b[1] + b[3] / 2]; await click(...clicks[name + "c"]); await sleep(1200); await row(name, re); await to(1200, 705); await sleep(300); };
  const pick = async (name, re) => { const b = await row(name, re); clicks[name + "c"] = [b[0] + 130, b[1] + b[3] / 2]; await click(...clicks[name + "c"]); await sleep(1500); await row(name, re); };
  const item = async (name, re, frame) => { const b = await js(`(()=>{const e=[...document.querySelectorAll('[role^=menuitem],[role=option]')].filter(e=>e.getBoundingClientRect().width&&${re}.test(e.innerText.trim())).at(-1);if(!e)return null;${B}})()`); if (!b) throw Error("no item " + re); clicks[name] = b; await to(b[0] + b[2] * 0.7, b[1] + b[3] / 2); await sleep(500); if (frame) await shot(frame); await click(b[0] + b[2] * 0.7, b[1] + b[3] / 2); await sleep(700); };
  const big = async (name) => { const b = await js(`(()=>{const e=[...document.querySelectorAll('button')].find(e=>e.getBoundingClientRect().width&&/[(](Пробел|Space)[)]/.test((e.title||'')+(e.getAttribute('aria-label')||'')));if(!e)return null;${B}})()`); if (!b) throw Error("no large view"); clicks[name] = b; await click(b[0] + b[2] / 2, b[1] + b[3] / 2); await sleep(1300); };
  // The records of the large view by their printed numbers: each from its own number down to the next one.
  const records = () => js(`(()=>{const o={};for(const e of document.querySelectorAll('*')){if(e.children.length)continue;const m=/^(\\d+)\\.$/.exec(e.textContent.trim()),b=e.getBoundingClientRect();if(m&&b.width&&b.x>450)o[m[1]]=[b.x,b.y,b.width,b.height]}return o})()`);
  const leaf = (re) => js(`(()=>{const l=[...document.querySelectorAll('*')].filter(e=>{const b=e.getBoundingClientRect();return b.width&&b.x>450&&e.children.length<2&&${re}.test(e.textContent.trim())});const e=l.at(-1);if(!e)return null;${B}})()`);
  const esc = async () => { await cdp("Input.dispatchKeyEvent", { type: "keyDown", key: "Escape", code: "Escape", windowsVirtualKeyCode: 27 }); await cdp("Input.dispatchKeyEvent", { type: "keyUp", key: "Escape", code: "Escape", windowsVirtualKeyCode: 27 }); await sleep(800); };
  await drop(file); await sleep(2500); await shot("one"); await press(TOOLS, 1, "tools"); await sleep(1200); await item("toolsitem", UEFI, "menu"); await sleep(scene === "bios" ? 9000 : 5000); await to(1200, 705); await sleep(300); await shot("tree");
  if (scene === "bios") { await open("pad", /^Padding/, 0); await shot("pad"); await open("ec", EC, 1); await shot("ec"); clicks.kids = await js(`[...document.querySelectorAll('[role=treeitem],[role=row]')].filter(e=>e.getBoundingClientRect().width).map(e=>[e.innerText.replace(/\\s+/g,' '),e.getBoundingClientRect().y,e.getBoundingClientRect().height])`); await pick("free", FREE); await shot("free"); return; }
  await row("ec", EC); await open("ec", EC, 0); await shot("ec"); await open("run", RUN, 1); await shot("run"); await pick("log", LOG); await shot("log");
  await big("bigb"); await to(1200, 705); await sleep(300); await shot("big"); clicks.rec = await records(); clicks.end = await leaf(/^(Записано|\d+ of \d+)/);
  if (scene === "d562") {
    const r = clicks.rec[4]; const i = await js(`(()=>{const e=[...document.querySelectorAll('button,[role=button]')].find(e=>{const b=e.getBoundingClientRect();return b.width&&b.x>500&&b.x<640&&Math.abs(b.y+b.height/2-${r[1] + r[3] / 2})<9});if(!e)return null;${B}})()`); clicks.info = i; await click(i[0] + i[2] / 2, i[1] + i[3] / 2); await sleep(900); await shot("info");
    clicks.pop = await js(`(()=>{const e=[...document.querySelectorAll('[popover],[class*=popover],[class*=callout],[role=dialog],[role=tooltip]')].filter(e=>{const b=e.getBoundingClientRect();return b.width>80&&b.width<700&&b.height>30&&b.height<400}).at(-1);if(!e)return null;console.log(1);${B.replace("return [", "return [e.innerText,")}})()`); console.log("POP", clicks.pop);
    // Escape closes the large view together with the note, so it is opened again.
    await esc(); if (!(await records())[4]) await big("bigb"); await to(1200, 705); await sleep(300);
    // The second record of the same event, further down the list.
    await js(`(()=>{const e=[...document.querySelectorAll('*')].find(e=>!e.children.length&&e.textContent.trim()==='21.'&&e.getBoundingClientRect().x>450);e.scrollIntoView({block:'center'})})()`); await sleep(900); await to(1200, 705); await sleep(300); await shot("low"); clicks.low = await records();
    await esc();
    await pick("run2", RUN); await big("bigr"); await to(1200, 705); await sleep(300); await shot("board"); clicks.board = await leaf(/^(Плата|Board)/); clicks.boardv = await leaf(/^Lenovo Legion/);
  }
  console.log("TEXT", (await js("document.body.innerText")).replace(/\s+/g, " ").slice(-1800)); console.log(JSON.stringify(clicks));
};
