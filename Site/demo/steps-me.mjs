// The frames of the film on the ME region: SCENE=serial (a serial board's dump), before (an image that has not been booted) and after (the same board, read after its first boot).
export default async ({ cdp, shot, press, sleep, js, click, drop, clicks }) => {
  const scene = process.env.SCENE ?? "before", TOOLS = /^(Инструменты|Tools)\|/, to = (x, y) => cdp("Input.dispatchMouseEvent", { type: "mouseMoved", x, y, button: "none", buttons: 0 });
  const B = `const b=e.getBoundingClientRect();return [b.x,b.y,b.width,b.height]`;
  const item = async (name, re, frame) => { const b = await js(`(()=>{const e=[...document.querySelectorAll('[role^=menuitem],[role=option]')].filter(e=>e.getBoundingClientRect().width&&${re}.test(e.innerText.trim())).at(-1);${B}})()`); clicks[name] = b; await to(b[0] + b[2] * 0.7, b[1] + b[3] / 2); await sleep(500); if (frame) await shot(frame); await click(b[0] + b[2] * 0.7, b[1] + b[3] / 2); await sleep(700); };
  const tabs = () => js(`[...document.querySelectorAll('.me-tab')].map(e=>{${B}})`), tab = async (n) => { clicks.tabs = await tabs(); const t = clicks.tabs[n]; await click(t[0] + t[2] / 2, t[1] + t[3] / 2); await sleep(1500); await to(1200, 705); await sleep(400); };
  await drop(scene === "serial" ? "ASUS_G614J_32MB.bin" : `NM-E231_${scene}.bin`); await shot("one"); await press(TOOLS, 1, "tools"); await sleep(400); await item("toolsitem", /^ME Analyzer/, "menu"); await sleep(12000); await to(1200, 705); await sleep(300);
  clicks.tabs = await tabs(); await shot("sum");
  // A row of the summary or of the configuration: the name, the value and, where there are two, both values.
  const rows = () => js(`(()=>{const o=[];const v=document.querySelector('.me-content').getBoundingClientRect();for(const d of document.querySelectorAll('.tool-detail-row')){const r=d.getBoundingClientRect();if(!r.width||r.y<v.y||r.bottom>v.bottom)continue;const g=document.createRange();const q=e=>{g.selectNodeContents(e);const b=g.getBoundingClientRect();return [b.x,b.y,b.width,b.height]};o.push({n:d.querySelector('dt').innerText.trim(),r:[r.x,r.y,r.width,r.height],t:q(d.querySelector('dt')),v:[...d.querySelectorAll('dd,dd *')].filter(e=>!e.children.length||e.tagName==='DD').map(e=>[e.innerText,...q(e)])})}return o})()`);
  clicks.sum = await rows(); clicks.view = await js(`(()=>{const e=document.querySelector('.me-summary');${B}})()`);
  await tab(1); await shot("conf"); clicks.conf = await rows(); clicks.head = await js(`(()=>{const h=document.querySelector('.me-configuration-heading');return [...h.querySelectorAll('*')].filter(e=>!e.children.length&&e.textContent.trim()).map(e=>{${B.replace("return [", "return [e.textContent,")}})})()`);
  if (scene === "serial") {
    const n = await js(`document.querySelectorAll('.tool-detail-row-help').length`); console.log("HELP", await js(`(()=>{const e=document.querySelector('.tool-detail-row-help');return e.title})()`), n);
    clicks.info = await js(`(()=>{const e=document.querySelector('.tool-detail-row-help');${B}})()`); await click(clicks.info[0] + clicks.info[2] / 2, clicks.info[1] + clicks.info[3] / 2); await sleep(900); await shot("info");
    clicks.pop = await js(`(()=>{const l=[...document.querySelectorAll('div,section,aside')].filter(e=>{const b=e.getBoundingClientRect();return /^EomNvar|^Eom/i.test(e.innerText.trim())&&b.width>80&&b.width<700&&b.height>30&&b.height<400&&b.x>100});const e=l[0];if(!e)return null;${B.replace("return [", "return [e.innerText,")}})()`); console.log("POP", clicks.pop);
    await cdp("Input.dispatchKeyEvent", { type: "keyDown", key: "Escape", code: "Escape", windowsVirtualKeyCode: 27 }); await cdp("Input.dispatchKeyEvent", { type: "keyUp", key: "Escape", code: "Escape", windowsVirtualKeyCode: 27 }); await sleep(600);
    await js(`document.querySelector('.me-configuration').scrollTop=330`); await sleep(600); await to(1200, 705); await sleep(300); await shot("low"); clicks.low = await rows();
  }
  for (const k of ["sum", "conf", "low"]) if (clicks[k]) console.log(k, clicks[k].map((r) => r.n.replace(/\s+/g, " ") + " = " + r.v.map((v) => v[0]).join(" | ")).join("\n   ")); console.log(clicks.tabs, clicks.head, clicks.view);
};
