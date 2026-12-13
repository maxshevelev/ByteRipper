// The frames of "Serial number, UUID and Windows key from a dump".
const T = {
  ru: { find: /^Найти\|/, done: /^\|\|Готово$|Готово/, tools: /^Инструменты/, uefi: /^\|\|Структура UEFI/, dmi: /^Показать зону DMI/, rec: "Записи действующего блока", key: "Ключ Windows" },
  en: { find: /^Find\|/, done: /\|Done$/, tools: /^Tools/, uefi: /^\|\|UEFI Structure/, dmi: /^Show DMI Area/i, rec: "Entries in use", key: "Windows key" },
};
export default async ({ cdp, shot, press, js, sleep, lang, clicks }) => {
  const t = T[lang];
  const key = async (key, vk, text) => { for (const type of ["keyDown", "keyUp"]) await cdp("Input.dispatchKeyEvent", { type, key, code: key, windowsVirtualKeyCode: vk, ...(type === "keyDown" && text ? { text } : {}) }); };
  await press(t.find, 1, "find"); await shot("2a-find");
  await cdp("Input.insertText", { text: "PF0DEMO1" }); await sleep(300); await shot("2b-typed");
  await key("Enter", 13, "\r"); await sleep(1600); await shot("2c-notfound"); await sleep(2500);
  await press(t.done, 1, "done"); await shot("3a-closed");
  await press(t.tools, 1, "tools"); await shot("3b-menu");
  await press(t.uefi, 1, "uefi"); await sleep(5000); await shot("3c-uefi");
  await press(t.dmi, 1, "dmi"); await sleep(1800); await shot("4a-dmi");
  clicks.records = await js(`(()=>{const h=[...document.querySelectorAll('*')].filter(e=>e.children.length<3&&e.textContent.trim()===${JSON.stringify(t.rec)}).pop(); if(!h) return null; h.scrollIntoView({block:'start'}); const b=h.getBoundingClientRect(); return [b.x,b.y,b.width,b.height]})()`);
  await sleep(600); await shot("4b-records"); console.log("records", clicks.records);
};
