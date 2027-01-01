// node build.mjs: makes the pages of every language from site.html into page/. English is the front page, the others have folders of their own.
// In site.html an element with data-LANG is kept in that language's page only, and {{name}} is filled in here.
import fs from "node:fs"; import path from "node:path"; import { execFileSync } from "node:child_process"; import { CARDS } from "./cards.mjs";
const root = import.meta.dirname, SITE = "https://maxshevelev.github.io/ByteRipper/", MAIN = "en";
const url = (l, slug) => SITE + (l === MAIN ? "" : l + "/") + (slug ? slug + "/" : "");
// The words of one language that are not in site.html. `takes`: the browser languages this page is the best answer to.
const L = {
  en: { name: "English version", locale: "en_US", author: "Maxim Shevelev", takes: ["en"], title: "ByteRipper – BIOS and EC dump editor", description: "Free BIOS and EC dump editor for repair shops and anyone learning how firmware works: UEFI structure, Intel ME region, FIT table, serial numbers and Windows key, dump comparison. For Windows, macOS and the browser.",
   
    over: "Start over", play: "Play", pause: "Pause", close: "Close", watch: "Watch", voiced: "with voice-over", mute: "no sound", soon: "Video coming soon", copy: "Copy link", copied: "Link copied", own: ["Don’t see your task?", "Tell us what you do with dumps, and it may become the next feature.", "Tell us on GitHub"],
    film: "Comparing two dumps, board data, adding a microcode, ME region check, search inside compressed sections" },
  ru: { name: "Русская версия", locale: "ru_RU", author: "Максим Шевелев", takes: ["ru", "uk", "be", "kk"], title: "ByteRipper – редактор дампов BIOS и EC", description: "Бесплатный редактор дампов BIOS и EC для ремонтных мастерских и для тех, кто изучает устройство прошивки: структура UEFI, регион Intel ME, таблица FIT, серийные номера и ключ Windows, сравнение дампов. Windows, macOS и браузер.",
   
    over: "Начать сначала", play: "Воспроизвести", pause: "Пауза", close: "Закрыть", watch: "Смотреть", voiced: "с озвучкой", mute: "без звука", soon: "Ролик готовится", copy: "Скопировать ссылку", copied: "Ссылка скопирована", own: ["Нет вашей задачи?", "Расскажите, что вы делаете с дампами: это может стать следующей фичей.", "Написать на GitHub"],
    film: "Сравнение двух дампов, данные платы, добавление микрокода, проверка ME-региона, поиск в сжатых секциях" },
};
// The tasks and the questions: Russian, then English; a task with a film has its name and its length in both.
const T=[
['Что внутри дампа','Регионы, тома и модули в виде дерева, сжатые и закодированные данные, панели фрагментов.','What is inside a dump','Regions, volumes and modules as a tree, compressed and encoded data, fragment panels.',['inside','3 мин 42 с','3 min 42 s']],
['Найти DMI-области и перенести в другой дамп','Серийный номер и ключ Windows в дампах семи производителей. Копирование любой области в соседнюю панель.','Find DMI areas and copy them to another dump','The serial number and the Windows key in dumps from seven manufacturers. Any area can be copied to the other pane.',['dmi','1 мин 42 с','1 min 55 s']],
['Файлы, панели и вкладки одной мышью','Открыть два дампа рядом, заменить файл, перенести панель в другую вкладку или вкладку в отдельное окно.','Files, panes and tabs with just the mouse','Open two dumps side by side, replace a file, move a pane to another tab or a tab to its own window.',['drag','2 мин 12 с','2 min 32 s']],
['Что проверить в ME-регионе','Версия, состояние файловой системы, EOM, Boot Guard, RPMC и конфигурация.','What to check in the ME region','The version, file system state, EOM, Boot Guard, RPMC and the configuration.',['me','2 мин 12 с','2 min 12 s']],
['Очистить ME-регион и открыть дескриптор','Подготовить дамп к замене чипсета: Clear ME и Unlock FD.','Clean the ME region and unlock the descriptor','Prepare a dump for a chipset replacement: Clear ME and Unlock FD.',['meclean','3 мин 20 с','3 min 45 s']],
['BIOS на двух чипах','Объединить два дампа, исправить образ и сохранить файл для каждого чипа.','BIOS on two chips','Join two dumps, edit the image and save a file for each chip.',['segments','2 мин 35 с','2 min 35 s']],
['Обновить, добавить или удалить микрокод','Таблица FIT и каталог микрокодов Intel.','Update, add or remove microcode','The FIT table and a catalogue of Intel microcodes.',['microcode','2 мин 53 с','2 min 53 s']],
['Умный поиск','Текст в любой кодировке, hex и GUID: в дампе и внутри сжатых модулей. История и общая библиотека шаблонов.','Smart search','Text in any encoding, hex and GUIDs, in the dump and inside compressed modules. History and a shared pattern library.',['search','3 мин 59 с','3 min 59 s']],
['Изменить запись в сжатой секции','Заменить драйвер или логотип внутри секции и записать результат в дамп.','Change an entry in a compressed section','Replace a driver or a logo inside it and write the result back to the dump.',['section','2 мин 12 с','2 min 12 s']],
['Журнал событий EC','Почему плата выключалась: записи контроллера в дампе, снятом с самого EC.','The EC event log','Why the board switched off: the controller’s own records, in a dump read from the EC itself.',['eclog','2 мин 18 с','2 min 18 s']],
['Разобрать дамп вместе с ИИ','К программе можно подключить ИИ-агента через MCP. Он находит повреждения в дампе и предлагает ремонт.','Work through a dump with AI','An AI agent can be connected to the program through MCP. It finds damage in a dump and proposes a repair.',['agent','4 мин 17 с','4 min 17 s']]];
const Q=[
['Чем программа отличается от версии в браузере?','Структуру прошивки, ME-регион и таблицу FIT показывают все версии. В программах для Windows и macOS есть ещё вкладки, проекты и подключение ИИ-агента. В браузере изменения записывают прямо в файл Chrome и Edge, а в Firefox и Safari скачивается изменённая копия.','How does the app differ from the browser version?','All versions show the firmware structure, the ME region and the FIT table. The Windows and macOS apps add tabs, projects and a connection for an AI agent. In the browser, Chrome and Edge save changes straight to the file, while Firefox and Safari download an edited copy.'],
['Дампы куда-нибудь отправляются?','Нет. Программа разбирает файл на вашем компьютере. Если вы сами подключите ИИ-агента, прочитанные им данные получит модель, на которой он работает.','Are dumps sent anywhere?','No. The program reads the file on your computer. If you connect an AI agent yourself, what it reads from the dump goes to the model behind it.'],
['Что программа передаёт автору?','Анонимную статистику: какими командами и инструментами пользуются, действующие настройки, размер файла с точностью до класса, версии программы и системы, страну и сведения об ошибках. Имена и содержимое файлов, адреса в дампе и введённый текст не передаются. Статистику можно отключить в настройках.','What does the program send its author?','Anonymous statistics: which commands and tools are used, the settings in force, the size class of files, the program and system versions, the country and error reports. File names and contents, addresses in the dump and typed text are never sent. You can switch it off in Settings.'],
['Почему Windows показывает предупреждение?','Сборка для Windows пока не подписана, поэтому SmartScreen предупреждает при первом запуске. Выберите «Подробнее», затем «Выполнить в любом случае».','Why does Windows show a warning?','The Windows build is not code-signed yet, so SmartScreen warns on the first launch. Choose More info, then Run anyway.'],
['Можно ли испортить исходный файл?','Изменения попадают в файл только после сохранения, а до этого отмечены красным и отменяются по шагам.','Can I damage the original file?','Changes reach the file only when you save. Until then they are shown in red and can be undone step by step.']];
const langs = Object.keys(L), src = fs.readFileSync(path.join(root, "site.html"), "utf8");
// What a search engine and a messenger read in the head of a page: its address in every language, its card and its data.
const head = (l, slug, t, image, graph) => [`<link rel="canonical" href="${url(l, slug)}">`, ...langs.map((x) => `<link rel="alternate" hreflang="${x}" href="${url(x, slug)}">`), `<link rel="alternate" hreflang="x-default" href="${url(MAIN, slug)}">`,
  ...Object.entries({ type: slug ? "article" : "website", site_name: "ByteRipper", title: t.title, description: t.description, url: url(l, slug), image: SITE + image, "image:width": 1920, "image:height": 1080, locale: L[l].locale }).map(([k, v]) => `<meta property="og:${k}" content="${esc(v)}">`),
  ...langs.filter((x) => x !== l).map((x) => `<meta property="og:locale:alternate" content="${L[x].locale}">`),
  '<meta name="twitter:card" content="summary_large_image">', '<meta name="robots" content="max-image-preview:large,max-video-preview:-1">',
  `<script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", "@graph": graph })}</script>`].join("\n");
const esc = (v) => String(v).replace(/&/g, "&amp;").replace(/"/g, "&quot;");
const app = (l) => ({ "@type": "SoftwareApplication", "@id": SITE + "#app", name: "ByteRipper", description: L[l].description, url: url(l), image: SITE + "icon.png", screenshot: `${SITE}poster-inside-${l}.jpg`, isAccessibleForFree: true, license: "https://github.com/maxshevelev/ByteRipper/blob/main/LICENSE", offers: { "@type": "Offer", price: 0, priceCurrency: "USD" }, applicationCategory: "UtilitiesApplication", operatingSystem: "Windows, macOS 14+, Web",
  downloadUrl: ["https://github.com/maxshevelev/ByteRipperWeb/releases/latest", "https://github.com/maxshevelev/ByteRipper/releases/latest"], author: { "@type": "Person", name: L[l].author, url: "https://github.com/maxshevelev" } });
// A speaker, with sound waves or crossed out: beside each task's button, with the words, it says whether its film has sound.
const SPEAKER = (on) => `<svg viewBox="0 0 24 24" aria-hidden="true"><path d="M4 9h4l5-4v14l-5-4H4z" fill="currentColor"/>${on ? '<path d="M16 8.5a5 5 0 0 1 0 7M18.5 6a8.5 8.5 0 0 1 0 12"/>' : '<path d="M16.5 9.5l5 5M21.5 9.5l-5 5"/>'}</svg>`;
// A task's film plays with its voice-over when page/FILM-voice-LANG.mp4 is there, its length read off the file; else the silent film and the length written above.
const voiced = (f, l) => fs.existsSync(path.join(root, "page", `${f}-voice-${l}.mp4`)), seconds = (file) => +execFileSync("ffprobe", ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", file]).toString();
const length = (f, l) => { const s = Math.round(seconds(path.join(root, "page", `${f}-voice-${l}.mp4`))); return l === "ru" ? `${Math.floor(s / 60)} мин ${s % 60} с` : `${Math.floor(s / 60)} min ${s % 60} s`; };
// A task's button with its film's length and sound, in the card and in the popup the card's title opens, and that popup's contents.
const share = (t) => `<button class="cp" data-link title="${t.copy}" aria-label="${t.copy}"><svg viewBox="0 0 24 24" aria-hidden="true"><circle cx="18" cy="5" r="2.6"/><circle cx="6" cy="12" r="2.6"/><circle cx="18" cy="19" r="2.6"/><path d="M8.3 10.7l7.4-4.4M8.3 13.3l7.4 4.4"/></svg><span role="status"></span></button>`;
const watch = (x, l, e, t, more = "") => { const v = voiced(x[4][0], l); return `<div class="go"><button data-film="${x[4][0]}"${v ? " data-voice" : ""}>${t.watch}, ${v ? length(x[4][0], l) : x[4][e ? 2 : 1]}</button><span class="snd">${SPEAKER(v)}${v ? t.voiced : t.mute}</span>${more}</div>`; };
// A card's name is also its address: the page with #NAME opens with that card's popup.
const slug = (x) => x[4][0];
const popup = (x, l, e, t, up) => { const k = slug(x), [text, pics, note] = CARDS[k][l];
  return `<template><h2 id="ct">${x[e]}</h2>${x[4] ? watch(x, l, e, t, share(t)) : `<div class="go"><span class="snd">${t.soon}</span>${share(t)}</div>`}<div class="stage"><div></div></div>${text.map((p) => `<p>${p}</p>`).join("")}${pics.map((c, i) => `<figure><img src="${up}pic-${k}-${i + 1}-${l}.jpg" width="1280" height="704" alt="${esc(c)}"><figcaption>${c}</figcaption></figure>`).join("")}${note ? `<small>${note}</small>` : ""}</template>`; };
for (const l of langs) {
  const t = L[l], e = l === "en" ? 2 : 0, up = l === MAIN ? "" : "../", to = langs.find((x) => x !== l);
  const fill = {
    lang: l, up, title: t.title, description: t.description,
    links: head(l, "", t, `poster-inside-${l}.jpg`, [
      { "@type": "WebSite", "@id": SITE + "#site", name: "ByteRipper", url: SITE, inLanguage: langs }, app(l)]),
    // The front page sends a visitor to the page of the language chosen before, or else of the browser's first language that has one.
    choose: l !== MAIN ? "" : `<script>{const T=${JSON.stringify(Object.fromEntries(langs.flatMap((x) => L[x].takes.map((b) => [b, x]))))},A=${JSON.stringify(langs)};let k;try{k=localStorage.getItem('lang')}catch{}
if(!A.includes(k))k=(navigator.languages||[navigator.language||'']).map(x=>T[x.slice(0,2).toLowerCase()]).find(Boolean);if(k&&k!=='${MAIN}'){let h='';try{h=document.referrer?new URL(document.referrer).host:'direct'}catch{}const q=new URLSearchParams(location.search);if(h&&h!==location.host)q.set('from',h);location.replace(k+'/'+(q.size?'?'+q:'')+location.hash)}}</script>\n`,
    switch: `<a id="lang" lang="${to}" hreflang="${to}" href="${to === MAIN ? "../" : up + to + "/"}" aria-label="${L[to].name}">${to.toUpperCase()}</a>`,
    tasks: T.map((x) => `<li id="${slug(x)}"${x[4] ? ' class="on"' : ""}><h3><button data-card>${x[e]}</button></h3><p>${x[e + 1]}</p>${x[4] ? watch(x, l, e, t) : `<small>${t.soon}</small>`}${popup(x, l, e, t, up)}</li>`).join("\n") + `\n<li><h3>${t.own[0]}</h3><p>${t.own[1]}</p><a href="https://github.com/maxshevelev/ByteRipperWeb/issues">${t.own[2]}</a></li>`,
    questions: Q.map((q) => `<div><dt>${q[e]}</dt><dd>${q[e + 1]}</dd></div>`).join("\n"),
  };
  const make = (text, f, w) => { const html = text.replace(/<(span|p) data-(\w\w)>([\s\S]*?)<\/\1>/g, (_, tag, x, inner) => (x !== l ? "" : tag === "p" ? `<p>${inner}</p>` : inner))
      .replace(/\{\{(t\.)?(\w+)\}\}/g, (m, own, k) => { const v = own ? w[k] : f[k]; if (v === undefined) throw Error("no " + m); return v; }).replace(/\n{2,}/g, "\n");
    if (/data-(ru|en)>/.test(html)) throw Error("a text of another language is left in " + l); return html; };
  const write = (dir, html) => { fs.mkdirSync(path.join(root, "page", dir), { recursive: true }); fs.writeFileSync(path.join(root, "page", dir, "index.html"), html); };
  write(l === MAIN ? "" : l, make(src, fill, t));
}
// The list of the pages for search engines; every entry names the page in the other languages too.
const entry = (slug) => langs.map((l) => `<url><loc>${url(l, slug)}</loc>${langs.map((x) => `<xhtml:link rel="alternate" hreflang="${x}" href="${url(x, slug)}"/>`).join("")}<xhtml:link rel="alternate" hreflang="x-default" href="${url(MAIN, slug)}"/></url>`).join("\n");
fs.writeFileSync(path.join(root, "page", "sitemap.xml"), `<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" xmlns:xhtml="http://www.w3.org/1999/xhtml">\n${entry("")}\n</urlset>\n`);
// The statistics: the script of this folder, and PostHog's SDK as the web edition installs it, served from this site.
// PostHog answers "Ok" to a wrong key and drops the events, so a cut key has to fail here.
if (!/TOKEN = "phc_\w{44}"/.test(fs.readFileSync(path.join(root, "stat.js"), "utf8"))) throw new Error("stat.js: the PostHog key is not whole");
for (const f of ["stat.js", "film.js"]) fs.copyFileSync(path.join(root, f), path.join(root, "page", f));
fs.copyFileSync(path.join(root, "../../ByteRipperWeb/node_modules/posthog-js/dist/array.no-external.js"), path.join(root, "page", "posthog.js"));
