// The frames of copying the board's data into a clean BIOS: two Acer dumps side by side. FILM=dmi/transfer, NODROP=1.
export default async ({ cdp, shot, press, sleep, js, click, drop, clicks }) => {
  const B = `const b=e.getBoundingClientRect();return [b.x,b.y,b.width,b.height]`;
  const item = async (name, re, frame, go = true) => { const b = await js(`(()=>{const e=[...document.querySelectorAll('[role^=menuitem]')].filter(e=>e.getBoundingClientRect().width&&${re}.test(e.innerText.trim())).at(-1);if(!e)return null;${B}})()`); if (!b) throw Error("no item " + re + (await js(`[...document.querySelectorAll('[role^=menuitem]')].map(e=>e.innerText.trim()+(e.getAttribute('aria-disabled')||'')).join(' / ')`))); clicks[name] = b; await cdp("Input.dispatchMouseEvent", { type: "mouseMoved", x: b[0] + b[2] / 2, y: b[1] + b[3] / 2, button: "none" }); await sleep(500); await shot(frame); if (go) await click(b[0] + b[2] / 2, b[1] + b[3] / 2); await sleep(700); };
  await drop("Acer_AN517_16MB.bin"); await drop("Acer_Clean_BIOS.bin", 1150, 400); await sleep(2500); await shot("pair");
  await press(/Acer_AN517/, 1, "left"); await press(/^(Инструменты|Tools)\|/, 1, "tools"); await item("uefi", /^(Структура UEFI|UEFI Structure)/, "menu"); await sleep(7000); await shot("tree");
  clicks.badge = await js(`(()=>{const e=[...document.querySelectorAll('button')].find(e=>/DMI$/.test(e.textContent.trim())&&e.getBoundingClientRect().width);if(!e)return null;${B}})()`); console.log("BADGE", clicks.badge);
  await click(clicks.badge[0] + clicks.badge[2] / 2, clicks.badge[1] + clicks.badge[3] / 2); await sleep(2500); await shot("dmi");
  console.log("STATUS", await js(`document.body.innerText.split('\\n').filter(l=>/0x|выдел|select/i.test(l)).slice(0,14).join(' ¦ ')`));
  const right = async (x, y) => { for (const type of ["mousePressed", "mouseReleased"]) await cdp("Input.dispatchMouseEvent", { type, x, y, button: "right", clickCount: 1 }); await sleep(900); };
  const main = async (n) => { const b = await js(`(()=>{const e=[...document.querySelectorAll('button')].filter(e=>e.getBoundingClientRect().width).sort((a,b)=>a.getBoundingClientRect().x+a.getBoundingClientRect().y*9-b.getBoundingClientRect().x-b.getBoundingClientRect().y*9)[0];${B}})()`); clicks.main = b; await click(b[0] + b[2] / 2, b[1] + b[3] / 2); await sleep(700); await shot(n); };
  // The zone is selected from the dump's own menu, over the bytes the DMI button has led to.
  // An undo takes the caret back to where it stood: it is put in the area first, so the view stays.
  const rest = async () => { await click(960, 402); await sleep(500); await click(660, 58); await sleep(400); }; await rest();
  clicks.bytes = [620, 402]; await right(...clicks.bytes); await shot("ctx"); console.log("MENU", await js(`[...document.querySelectorAll('[role^=menuitem]')].filter(e=>e.getBoundingClientRect().width).map(e=>e.innerText.trim().replace(/\s+/g,' ')).join(' / ')`));
  await item("zone", /^(Выбрать зону|Select Zone)/, "zone"); await sleep(900); await shot("selected");
  await main("app"); await item("edit", /^(Правка|Edit)/, "edit", false); await item("copy", /^(Скопировать в соседнюю панель|Copy to Other Pane)/, "copy"); await sleep(2500); await shot("copied");
  await main("app2"); await item("edit2", /^(Правка|Edit)/, "edit2", false); await item("block", /^(Выделить блок|Select Block)/, "blockitem"); await sleep(1000);
  const F = `[...document.querySelectorAll('dialog input,[role=dialog] input')].filter(e=>e.getBoundingClientRect().width>100)`, val = (i) => js(`${F}[${i}].value`);
  // The field holds "0x" already, and drops it or keeps it as the focus comes: what stands there is read, and typed again if it is not the address.
  const fill = async (i, t) => { for (const text of [t, "0x" + t, t]) { await js(`(()=>{const e=${F}[${i}];e.focus();e.select()})()`); await sleep(300); await js(`${F}[${i}].select()`); await cdp("Input.insertText", { text }); await sleep(400); if ((await val(i)) === "0x" + t) return; } throw Error("field " + i + ": " + (await val(i))); };
  clicks.dialog = await js(`(()=>{const e=[...document.querySelectorAll('dialog[open],[role=dialog]')].filter(e=>e.getBoundingClientRect().width).pop();${B}})()`); clicks.fields = await js(`${F}.map(e=>{${B}})`); await shot("block0");
  const radio = await js(`(()=>{const e=[...document.querySelectorAll('input[type=radio]')].filter(e=>e.getBoundingClientRect().width).at(-1);${B}})()`); await click(radio[0] + radio[2] / 2, radio[1] + radio[3] / 2); await sleep(400);
  await fill(0, process.env.FROM ?? "649000"); await shot("block1"); await fill(2, process.env.LENGTH ?? "1000"); await shot("block2");
  clicks.ok = await js(`(()=>{const e=[...document.querySelectorAll('button')].filter(e=>e.getBoundingClientRect().width&&/^(Выделить|Select)$/.test(e.textContent.trim())).pop();${B}})()`); await click(clicks.ok[0] + clicks.ok[2] / 2, clicks.ok[1] + clicks.ok[3] / 2); await sleep(1800); await rest(); await shot("blocksel");
  await main("app3"); await item("edit3", /^(Правка|Edit)/, "edit3", false); await item("copy2", /^(Скопировать в соседнюю панель|Copy to Other Pane)/, "copy2"); await sleep(2500); await shot("blockcopied");
  // The undo belongs to the file that took the bytes: its pane is clicked first.
  clicks.other = [960, 560]; await click(...clicks.other); await sleep(700); await shot("other");
  await main("app1"); await item("edit1", /^(Правка|Edit)/, "edit1", false); await item("undo", /^(Отменить|Undo)/, "undo"); await sleep(2000); await shot("undone");
};
