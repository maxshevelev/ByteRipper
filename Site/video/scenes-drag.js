// The film on dragging: files into the window, the third over the second, a clean BIOS into a new tab, a pane to the other tab, a tab into a window.
// Every scene is a desktop: the app's window at z.a, a folder beside it, what is carried hangs on the pointer.
async function scenes(){const m=`drag/${L}/`,C=await J(m),N=R?['До настройки','После настройки','После сброса','Чистый BIOS']:['Before changes','After changes','After reset','Clean BIOS'];
const A=[278,92,984],B=[46,4,1188],all=[1,640,360],F=[22,120],on=(a,x,y)=>[a[0]+x*a[2]/1280,a[1]+y*a[2]/1280],box=(a,x,y,w,h)=>[...on(a,x,y),w*a[2]/1280,h*a[2]/1280];
const PG=75,PT=111; // where a tab's page begins: under the title and the toolbar, and under the strip when there is one
const file=i=>[F[0]+70,F[1]+34+44*i+22],row=i=>[F[0]+10,F[1]+34+44*i+2,216,40];
const folder=(...sel)=>`<div class="fd"><b>${R?'Дампы':'Dumps'}</b>${N.map((n,i)=>`<div class="fl${sel.includes(i)?' on':''}">${n}.bin</div>`).join('')}</div>`,held=(...i)=>i.map(i=>`<div class="pl">${N[i]}.bin</div>`).join('');
const pane=(a,y,right)=>box(a,right?583:2,y+2,576,24),mini=(a,y)=>box(a,1164,y+30,112,752-y-34),shown=(from,to,...s)=>[from,to,folder(...s),...F];
const Z=[
{d:14,a:A,t:R?['Файлы, панели и вкладки','Всё одной мышью']:['Files, panes and tabs','All with just the mouse'],
f:[[0,m+'empty']],k:[[0,...all]],p:[[0,700,470],[2.2,...file(0)],[4.4,...file(1)],[9.6,...on(A,640,300)]],c:[],g:[shown(0,14)],h:[[.6,4,...row(0)],[3.4,7,...row(1)]],s:[[0,'']]},
{d:23.5,a:A,t:R?['Два файла сразу','Они открываются рядом']:['Two files at once','They open side by side'],
f:[[0,m+'empty'],[2.9,m+'over2'],[4.1,m+'two'],[12.1,m+'diff1'],[17.7,m+'diff']],k:[[0,...all],[12.5,...all],[13.5,1.6,600,420],[16.2,1.6,600,420],[17.2,...all],[18,...all],[19,1.7,900,470],[23.5,1.7,900,470]],
p:[[0,420,420],[.8,...file(0)],[1.5,F[0]+110,file(1)[1]],[3.8,...on(A,640,420),2],[11.6,...on(A,1095,54)],[13.6,900,560],[17.3,...on(A,1095,54)],[19,760,560]],c:[.9,1.55,3.95,12,17.6],
g:[shown(0,.9),shown(.9,1.5,0),shown(1.5,4,0,1),shown(4,23.5),[1.7,3.95,held(0,1)]],h:[[4.5,6,...pane(A,PG)],[4.5,6,...pane(A,PG,1)],[6.8,10.4,...box(A,120,728,170,22)],[10.9,12,...box(A,1078,38,34,32)],[13.4,16.6,...box(A,90,417,72,20)],[13.4,16.6,...box(A,669,417,72,20)],[18.8,23.2,...box(A,1068,465,94,36)]],s:[[0,'']]},
{d:25.5,a:A,t:R?['Третий дамп','Файл на место другого']:['The third dump','A file in place of another'],
f:[[0,m+'diff'],[5.2,m+'over-replace'],[9.4,m+'over-start'],[11,m+'over-end'],[12.6,m+'over-replace'],[14.4,m+'replaced'],[17.4,m+'reset']],k:[[0,...all],[8.2,...all],[9.3,1.3,820,400],[14.2,1.3,820,400],[15.2,...all],[17.6,...all],[18.6,1.7,900,340],[25.5,1.7,900,340]],
p:[[0,420,420],[3.2,...file(2)],[5.6,...on(A,860,PG+430),1.9],[9.4,...on(A,700,PG+130)],[11,...on(A,700,PG+620)],[12.6,...on(A,860,PG+430)],[16,...on(A,760,300)]],c:[3.3,14.25],
g:[shown(0,3.3),shown(3.3,14.3,2),shown(14.3,25.5),[3.6,14.25,held(2)]],h:[[15,16.8,...pane(A,PG,1)],[19,25,...box(A,940,R?281:226,76,20)],[19,25,...box(A,836,R?345:290,224,20)]],s:[[0,'']]},
{d:15,a:A,t:R?['Новая вкладка','Файл на верхнюю полосу окна']:['A new tab','A file on the strip at the top'],
f:[[0,m+'rest'],[3.1,m+'over-tab'],[5.8,m+'tab2'],[10.6,m+'tab1']],k:[[0,...all],[6.2,...all],[7.3,1.5,640,300],[15,1.5,640,300]],
p:[[0,...on(A,760,300)],[1.2,...file(3)],[3.5,...on(A,760,PG+26),2],[10.4,...on(A,110,93)],[12,...on(A,520,330)]],c:[1.3,5.65,10.5],
g:[shown(0,1.3),shown(1.3,5.7,3),shown(5.7,15),[1.6,5.65,held(3)]],h:[[3.5,5.6,...box(A,10,PG+10,1140,32)],[6.3,8.4,...box(A,230,77,216,33)],[8.8,10.4,...box(A,10,77,216,33)],[11.4,13.4,...pane(A,PT)],[11.4,13.4,...pane(A,PT,1)]],s:[[0,'']]},
{d:30,a:B,t:R?['Панель в другую вкладку','Дамп платы рядом с чистым BIOS']:['A pane to the other tab','The board’s dump beside the clean BIOS'],
f:[[0,m+'tab1'],[6.9,m+'lift'],[8.4,m+'spring'],[9.9,m+'sprung'],[12.4,m+'over-half'],[14.2,m+'moved'],[15.2,m+'compared'],[21.4,m+'over-swap'],[24.2,m+'swapped']],k:[[0,...all],[30,...all]],
p:[[0,...on(B,640,420)],[6,...on(B,90,PT+14)],[7.3,...on(B,230,PT+150)],[8.5,...on(B,330,93)],[12.6,...on(B,900,PT+400),1.3],[16,...on(B,700,500)],[19.6,...on(B,90,PT+14)],[21.9,...on(B,820,PT+400),1.6],[25.2,...on(B,640,560)]],c:[6.3,14.1,19.9,24.1],
g:[[6.7,14.1,held(0)],[20.2,24.1,held(3)]],h:[[.8,4.8,...box(B,10,77,216,33)],[2.2,4.8,...box(B,230,77,216,33)],[5.9,6.8,...pane(B,PT)],[14.8,18.8,...pane(B,PT)],[14.8,18.8,...pane(B,PT,1)],[25.2,29,...pane(B,PT)],[25.2,29,...pane(B,PT,1)]],s:[[0,'']]},
{d:13,a:[20,24,800],t:R?['Вкладка в своём окне','Например, на втором мониторе']:['A tab in its own window','On a second monitor, for example'],
f:[[0,m+'swapped'],[3.6,m+'out1']],k:[[0,...all]],p:[[0,420,300],[1,...on([20,24,800],330,93)],[3.4,760,330,1.9],[6,1000,560]],c:[1.2,3.5],
g:[[1.5,3.5,`<div class="pl">${C.tabs2[1][0].split(' ↔ ').reverse().join(' ↔ ')}</div>`],[3.5,13,`<img src="../shots/${m}out2.png">`,470,240,790]],h:[[.9,1.5,...box([20,24,800],230,77,216,33)],[4.4,8,...box([470,240,790],2,77,1156,24)]],s:[[0,'']]},
];
Z.counter=R?'Открыто меню: 0':'Menus opened: 0';
Z.end={d:6,t:['ByteRipper',R?'Windows, macOS и браузер\nВкладки есть в версиях для Windows и macOS\nmaxshevelev.github.io/ByteRipper':'Windows, macOS and the browser\nTabs are available in the Windows and macOS versions\nmaxshevelev.github.io/ByteRipper']};
return Z}
