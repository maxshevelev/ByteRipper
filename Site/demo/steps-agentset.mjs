// The frames of Settings ▸ Agent for the film on the AI agent (FILM=agent/settings, NODROP=1). The browser's edition has no such tab, so the page is
// given the desktop shell's answers: a service that is on and waits, and the relay at the place the Windows installer puts it, which names nobody.
export default async ({ cdp, shot, press, sleep, js, drop, clicks, lang }) => {
  await cdp("Emulation.setDeviceMetricsOverride", { width: 1280, height: 720, deviceScaleFactor: 3, mobile: false });
  const P = "C:\\Program Files\\ByteRipper\\";
  const info = { endpoint: "\\\\.\\pipe\\ByteRipper-agent", command: P + "ByteRipper.exe", script: P + "resources\\app.asar.unpacked\\relay.cjs", environment: { ELECTRON_RUN_AS_NODE: "1" }, platform: "win32", memory: 17179869184 };
  await cdp("Page.enable"); await cdp("Page.addScriptToEvaluateOnNewDocument", { source: `{let n=0;const no=()=>()=>{};const own=new Set(['own','project','workspace','handed','files','codeAnalysis','askHostPort','firstOfLaunch','canInstallUpdate','then']);window.byteripperDesktop=new Proxy({development:true,agent:{setEnabled:async()=>({ok:true,endpoint:"x"}),info:async()=>(${JSON.stringify(info)}),file:async()=>{throw Error("none")},mint:()=>++n,onConnection:no,onData:no,onClose:no,send(){},end(){}}},{get:(o,k)=>k in o?o[k]:typeof k==='symbol'||own.has(k)?undefined:()=>()=>{}})}` });
  await cdp("Page.reload"); await sleep(3500);
  await drop("Acer_board.bin"); await drop("Acer_V1.20_clean.bin", 1000, 400); await sleep(1500); await shot("both");
  for (const type of ["keyDown", "keyUp"]) await cdp("Input.dispatchKeyEvent", { type, key: ",", code: "Comma", windowsVirtualKeyCode: 188, modifiers: 2 }); await sleep(1200);
  if (!(await js("!!document.querySelector('dialog[open],[role=dialog]')"))) { for (const type of ["keyDown", "keyUp"]) await cdp("Input.dispatchKeyEvent", { type, key: ",", code: "Comma", windowsVirtualKeyCode: 188, modifiers: 4 }); await sleep(1200); }
  const box = (sel) => js(`(()=>{const e=${sel};if(!e)return null;const b=e.getBoundingClientRect();return [b.x,b.y,b.width,b.height]})()`);
  await shot("general"); clicks.tab = await box(`[...document.querySelectorAll('[role=tab]')].find(e=>/^(Агент|Agent)$/.test(e.textContent.trim()))`);
  await press(/^\|\|(Агент|Agent)$/, 1); await sleep(600);
  if (!(await js("document.querySelector('.settings-agent input')?.checked"))) { clicks.allow = await box("document.querySelector('.settings-agent .settings-check')"); await js("document.querySelector('.settings-agent input').click()"); await sleep(900); }
  await shot("agent"); clicks.dialog = await box("document.querySelector('dialog[open],[role=dialog]')"); clicks.allow = await box("document.querySelector('.settings-agent .settings-check')");
  await js("document.querySelector('#settings-agent-client').scrollIntoView({block:'start'})"); await js("(()=>{let e=document.querySelector('.settings-agent');while(e&&e.scrollHeight<=e.clientHeight+2)e=e.parentElement;if(e)e.scrollTop=1e5;return 1})()"); await sleep(600);
  await shot("config"); clicks.client = await box("document.querySelector('#settings-agent-client')"); clicks.text = await box(`[...document.querySelectorAll('.settings-agent pre,.settings-agent code,.settings-agent textarea,.settings-agent [aria-label]')].at(-1)`);
  console.log("TEXT", (await js("document.querySelector('.settings-agent').innerText")).slice(-700), JSON.stringify(clicks));
};
