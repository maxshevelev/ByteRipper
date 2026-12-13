// The frames of the front page's animation: SCENE=me|cmp|ucode|pic. The places to click and to outline go to clicks.json.
export default async ({ cdp, shot, press, sleep, js, click, drop, clicks }) => {
  const enter = async () => { for (const type of ["keyDown", "keyUp"]) await cdp("Input.dispatchKeyEvent", { type, key: "Enter", code: "Enter", windowsVirtualKeyCode: 13, ...(type === "keyDown" ? { text: "\r" } : {}) }); };
  // The box [x, y, width, height] of the last visible leaf whose text matches.
  const box = (re) => js(`(()=>{const r=${re};for(const e of [...document.querySelectorAll('*')].reverse()){const b=e.getBoundingClientRect();if(b.width&&b.height&&b.y<700&&e.children.length<2&&r.test(e.textContent.trim()))return [b.x,b.y,b.width,b.height]}return null})()`);
  const on = async (name, b, n = 1) => { if (!b) throw Error("nothing to click: " + name); const p = [b[0] + Math.min(b[2] / 2, 60), b[1] + b[3] / 2]; clicks[name] = p; await click(...p, n); await sleep(900); return p; };
  const field = () => js(`(()=>{const e=[...document.querySelectorAll('input')].filter(e=>/search|text/.test(e.type)&&e.getBoundingClientRect().width>100).pop();e.focus();e.select();const b=e.getBoundingClientRect();return [b.x,b.y,b.width,b.height]})()`);
  const tool = async (re) => { await press(/^(Инструменты|Tools)\|/, 1, "tools"); await shot("menu"); await press(re, 1, "tool"); };
  const scene = process.env.SCENE;
  if (scene === "me") { await tool(/^\|\|ME Analyzer/); await sleep(12000); await shot("me");
    for (const n of ["Family", "Version", "File System State", "EOM on First Boot", "Manufacturing Lock", "Boot Guard"]) clicks[n] = await js(`(()=>{const e=[...document.querySelectorAll('*')].find(e=>e.children.length<2&&e.textContent.trim()===${JSON.stringify(n)}&&e.getBoundingClientRect().width);const b=e?.getBoundingClientRect();return b&&[b.x,b.y,b.width,b.height]})()`); }
  if (scene === "cmp") { await drop("Board_1.bin"); await drop("Board_2.bin", 1150, 400); await sleep(4000); await press(/(Миникарта|Minimap)/i, 1, "minimap"); await sleep(3000); await shot("c0");
    for (let i = 1; i < 6; i++) { await press(/^(След|Next)/, 1, "next"); await sleep(1200); await shot("c" + i); } }
  if (scene === "ucode") { await tool(/^\|\|(Таблица FIT|FIT Table)/); await sleep(7000); await shot("fit");
    await press(/^(Процессоры|Processors)/, 1, "cpuid"); await sleep(600); await shot("cpuid"); await cdp("Input.dispatchKeyEvent", { type: "keyDown", key: "Escape", code: "Escape", windowsVirtualKeyCode: 27 }); await sleep(500);
    const row = await box(new RegExp(process.env.ROW ?? "r\\.B8")); const p = await on("row", row); await shot("row");
    for (const type of ["mousePressed", "mouseReleased"]) await cdp("Input.dispatchMouseEvent", { type, x: p[0], y: p[1], button: "right", clickCount: 1 }); await sleep(700); await shot("context");
    await press(/(Заменить микрокод|Replace Microcode)/i, 1, "replace"); await sleep(3000); await shot("form");
    const f = await field(); clicks.field = [f[0] + 60, f[1] + f[3] / 2]; await cdp("Input.insertText", { text: process.env.QUERY ?? "8265U" }); await sleep(1800); await shot("query");
    const r = await js(`(()=>{const r=[...document.querySelectorAll('tbody tr')].filter(e=>e.getBoundingClientRect().width&&e.closest('dialog,[role=dialog]')).at(0)?.getBoundingClientRect();return r&&[r.x,r.y,r.width,r.height]})()`); clicks.found = r; await on("pick", [r[0] + 330, r[1], 60, r[3]]); await shot("picked");
    await press(/^\|\|?\|?(Заменить|Replace|Обновить|Update)$/, 1, "ok"); await sleep(6000); await shot("done"); }
  if (scene === "pic") { await drop("GL703GE.318"); await shot("open"); await tool(/^\|\|(Структура UEFI|UEFI Structure)/); await sleep(7000); await press(/^(Поиск в дереве|Find in Tree|Search)/i, 1, "search"); await shot("bar");
    await on("contents", await box(/^(Содержание|Contents?)$/)); const f = await field(); clicks.field = [f[0] + 60, f[1] + f[3] / 2]; await shot("mode");
    await cdp("Input.insertText", { text: "42 4D ?? ?? ?? 00 00 00 00 00" }); await sleep(300); await shot("typed"); await enter(); await sleep(20000); await shot("found");
    // The first result inside two compressed sections: the maker's logo.
    clicks.row = await js(`(()=>{const b=[...document.querySelectorAll('*')].filter(e=>e.children.length<2&&e.textContent.trim().endsWith('LZMA')&&e.getBoundingClientRect().x>50&&e.getBoundingClientRect().width).map(e=>e.getBoundingClientRect())[0];return [b.right+4,b.y,20,b.height]})()`);
    await on("result", clicks.row); await sleep(1800); await shot("node"); clicks.nested = await box(/(вложенность сжатых секций|nested|deep|levels?)/i);
    const b = await js(`(()=>{const e=[...document.querySelectorAll('button')].find(e=>{const r=e.getBoundingClientRect();return r.width&&r.x>380&&r.x<430&&r.y>520&&r.y<560});const r=e?.getBoundingClientRect();return r&&[r.x,r.y,r.width,r.height]})()`); await on("expand", b); await sleep(900); await shot("card");
    clicks.image = await js(`(()=>{const b=[...document.images].map(e=>e.getBoundingClientRect()).filter(b=>b.width>100).pop();return [b.x,b.y,b.width,b.height]})()`); }
  console.log(JSON.stringify(clicks));
};
