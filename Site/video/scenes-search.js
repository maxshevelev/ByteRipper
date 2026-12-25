// The film on search, from the plainest to the strongest: text in the dump, Smart Search, hex and GUIDs, the results list; the tree by names, by contents through compressed and encoded nodes; recent queries, the pattern library and its shared folder.
async function scenes(){const D=`search/dump/${L}/`,T=`search/tree/${L}/`,X=`search/lenv/${L}/`,B=`search/library/${L}/`,CD=await J(D),CT=await J(T),CX=await J(X),CB=await J(B);
const all=[.98,640,360], // the whole page: at 1 it is 12 px taller than the window and loses the toolbar's top
bar=[1.7,420,120],tree=[1.3,330,330],mid=[1.12,560,330];
const mid1=b=>[b[0]+b[2]/2,b[1]+b[3]/2],on=(b,g=0)=>[b[0]-g,b[1]-g,b[2]+2*g,b[3]+2*g];
const rows=r=>[r[0][0],r[0][1],r[0][2],r.at(-1)[1]+r.at(-1)[3]-r[0][1]];
// A found match or a selection, as demo/marks.mjs read it off the frame: one outline for each row it takes, in the hex and in the text; hx and tx keep one side.
const hs=(t0,t1,bs,g=2)=>bs.map(b=>[t0,t1,...on(b,g)]),hx=(bs,x)=>bs.filter(b=>b[0]<x),tx=(bs,x)=>bs.filter(b=>b[0]>=x);
const enc=CD.enc2,row=b=>[b[0]-30,b[1],540,b[3]],folder=[CB.folder[0]-3,CB.folder[1]-2,326,CB.folder[3]+4],mB=mid1(CB.menuB);
const Z=[
{voice:1,d:3,t:R?['Умный поиск','Поиск в ByteRipper']:['Smart search','Search in ByteRipper'],f:[[0,D+'opened']],k:[[0,...all]],p:[[0,700,420]],c:[],h:[],s:[[0,'']]}, // the opening of the film with its voice-over
{d:15,t:R?['Текст в дампе','Простой поиск']:['Text in the dump','A plain search'],
f:[[0,D+'opened'],[1.8,D+'bar'],[3.4,D+'t1-typed'],[5.4,D+'t1-found']],
k:[[0,...all],[6.6,...all],[7.6,1.7,400,420],[9.8,1.7,400,420],[10.6,1.3,1050,380],[15,1.3,1050,380]],
p:[[0,700,420],[1.4,...mid1(CD.findB)],[3,300,70],[6.6,560,440],[11,1150,380]],c:[1.6,3.1],
h:[[.6,1.8,...on(CD.findB,1)],[5.6,6.6,...on(CD.count1,2)],...hs(7.8,9.8,CD.m1),[11.2,15,1164,355,106,15]],
s:[[0,R?'Кнопка «Найти» открывает строку поиска':'The Find button opens the find bar'],[3.2,R?'Ищем «Lenovo»: 4 совпадения':'Searching for “Lenovo”: 4 matches'],[10.2,R?'Совпадения отмечены в дампе и на миникарте':'The matches are marked in the dump and on the minimap']]},
{d:32,t:R?['Кодировку выбирать не нужно','Умный поиск']:['No encoding to choose','Smart search'],
f:[[0,D+'t1-found'],[3.7,D+'enc-open'],[5.2,D+'t1-found'],[5.9,D+'t2-typed'],[8.4,D+'t2-found'],[22.9,D+'t2-smartoff']],
k:[[0,...all],[1.2,1.8,820,110],[5.2,1.8,820,110],[5.9,...bar],[8,...bar],[9,1.8,820,110],[14,1.8,820,110],[15,1.7,560,425],[21,1.7,560,425],[22,1.8,820,110],[32,1.8,820,110]],
p:[[0,560,440],[1.6,...mid1(CD.smart2)],[2.9,...mid1(CD.enc1)],[5.0,240,70],[9.2,enc[0]+enc[2]/2+16,98],[15.4,640,470],[22.3,...mid1(CD.smart2)],[27,...mid1(CD.caseB)]],c:[3.6,5.8,22.7], // the encoding list opens and closes with nothing chosen

h:[[1.8,3.2,...on(CD.smart2,2)],[6.0,8.2,...CD.tx2],[9.4,14.2,...on(enc,1)],...hs(15.4,21,tx(CD.m2,480)),[22.2,26.2,...on(CD.smart2,2)],[27.2,32,...on(CD.caseB,2)]],
s:[[0,R?'Кнопка «Умный поиск» включена по умолчанию: кодировку программа подбирает сама':'The Smart Search button is on by default: the program finds the encoding itself'],[4.8,R?'Имена переменных NVRAM записаны в UTF-16. Вводим «SecureBoot» как есть':'NVRAM variable names are stored in UTF-16. We type “SecureBoot” as it is'],[8.8,R?'Найдено: программа перебрала кодировки и нашла его в UTF-16 LE':'Found: the program tried the encodings and found it in UTF-16 LE'],[14.6,R?'Это видно и в текстовой колонке: между буквами — нулевые байты':'The text column shows it too: a zero byte between the letters'],[21.8,R?'Нажатие выключает умный поиск: остаётся только выбранная кодировка':'A click turns Smart Search off: then the search uses the chosen encoding only'],[26.8,R?'Кнопка «С учётом регистра» выключена: заглавные и строчные буквы не различаются':'Case Sensitive is off: upper and lower case are treated alike']]},
{d:19,t:R?['Hex и GUID','Байты, маски и GUID из спецификации']:['Hex and GUIDs','Bytes, masks and a GUID from the specification'],
f:[[0,D+'t2-found'],[1.4,D+'t3-typed'],[4,D+'t3-found'],[11.4,D+'t4-typed'],[13.4,D+'t4-found']],
k:[[0,...all],[1.2,...bar],[3.8,...bar],[4.8,1.3,440,240],[10.6,1.3,440,240],[11.4,...bar],[13.2,...bar],[14.2,1.8,300,400],[19,1.8,300,400]],
p:[[0,640,470],[1,420,70],[5,520,440],[11,240,70],[14.4,230,440]],c:[1.2,11.2],
h:[[1.6,4.2,...CD.tx3],...hs(5.2,10.6,CD.m3),[11.6,13.2,...CD.tx4],...hs(13.8,19,CD.m4)],
s:[[0,R?'GUID вставляем так, как он записан в спецификации':'We paste the GUID as the specification writes it'],[4.6,R?'Программа ищет его байты в том порядке, в каком они лежат в образе':'The program looks for its bytes in the order the image stores them'],[11.2,R?'?? — любой байт: по шаблону 24 ?? 4D 49 нашлась сигнатура $DMI':'?? is any byte: 24 ?? 4D 49 finds the $DMI signature']]},
{d:13,t:R?['Все совпадения списком','Переход кликом']:['Every match in a list','One click to go there'],
f:[[0,D+'t3-found'],[3,D+'t5-list'],[7.8,D+'t5-row2']],
k:[[0,...all],[13,...all]],
p:[[0,520,440],[2.6,...mid1(CD.list)],[7.4,320,623],[9.4,640,400]],c:[2.8,7.6],
h:[[.8,2.8,...on(CD.list,2)],[3.6,6.8,1,551,1158,100],...hs(8.6,13,CD.m5)],
s:[[0,R?'Кнопка «Результаты поиска» открывает список совпадений':'The Search Results button opens the list of matches'],[7,R?'Клик по строке переводит дамп к этому месту':'A click on a row takes the dump there']]},
{d:18,t:R?['Поиск в дереве','Узел по имени или GUID']:['Searching the tree','A node by its name or GUID'],
f:[[0,T+'tree'],[2.6,T+'tbar'],[5.2,T+'n-typed'],[7,T+'n-found'],[11.8,T+'n-found2']],
k:[[0,...tree],[18,...tree]],
p:[[0,300,420],[2.2,...mid1(CT.magB)],[4.6,250,156],[11.2,557,156],[12.8,320,340]],c:[2.4,4.8,11.4],
h:[[.8,2.4,...on(CT.magB,1)],[3.6,6.6,...on(CT.tfield,1)],[7.4,10.8,...CT.nrow1],[10.8,11.6,...on(CT.next,1)],[12.4,18,...CT.nrow2]],
s:[[0,R?'В «Структуре UEFI» лупа открывает поиск в дереве':'In UEFI Structure, the magnifier opens the tree search'],[4.2,R?'Ищем «SetupUtility»: первым нашёлся SetupUtilityApp':'Searching for “SetupUtility”: SetupUtilityApp comes first'],[10.8,R?'Стрелка — следующее совпадение: модуль SetupUtility. Он в сжатой секции, ветви раскрылись сами':'The arrow goes to the next match, the SetupUtility module. It is in a compressed section; the branches open by themselves']]},
{d:27,t:R?['Внутри сжатых модулей','Чего не видит поиск в дампе']:['Inside compressed modules','What a search of the dump cannot see'],
f:[[0,T+'n-found2'],[1.4,T+'b-dump'],[6.6,T+'c-mode'],[9.2,T+'c-typed'],[11.4,T+'c-found'],[17.4,T+'c-row1'],[20.2,T+'c-part']],
k:[[0,...all],[6,...all],[7,...tree],[17.8,...tree],[19.2,...mid],[27,...mid]],
p:[[0,320,340],[1,735,66],[6.2,...mid1(CT.contB)],[9,200,168],[11,560,168],[17,150,361],[19.8,150,361],[21.4,1000,430]],c:[1.2,6.4,9.2,11.2,17.2,19.6,19.9],
h:[[2,6,...on(CT.nf,2)],[7,9,...on(CT.contB,1)],[10.2,11.4,...on(CT.all,2)],[12,16.8,...rows(CT.crows)],[20.8,22.8,...on(CT.lzma,2)],...hs(23,27,tx(CT.mc,910))],
s:[[0,R?'Ищем в дампе «Boot Menu»: не найдено ни в одной кодировке':'Searching the dump for “Boot Menu”: not found in any encoding'],[6.4,R?'Режим «Содержание» ищет в том, что хранят узлы дерева':'Contents mode searches what the tree’s nodes hold'],[11.6,R?'«Найти все»: два совпадения с меткой LZMA — текст найден в распакованных данных':'Find All: two matches with the LZMA badge, found in decompressed data'],[19.6,R?'Двойной клик открывает распакованные данные узла в панели фрагмента, совпадение выделено':'A double click opens the node’s decompressed data in a fragment panel, the match selected']]},
{d:28,t:R?['Внутри закодированных данных','Серийный номер в блоке LENV']:['Inside encoded data','The serial number in a LENV block'],
f:[[0,X+'x-dump'],[6,X+'x-found'],[12.2,X+'x-row1'],[20.4,X+'x-part']],
k:[[0,...all],[20.4,...all],[21.6,1.5,800,370],[28,1.5,800,370]],
p:[[0,640,400],[.8,735,66],[5.4,560,168],[11.8,150,531],[13.6,900,440],[19.4,...mid1(CX.xrows2[0])],[22.4,600,560]],c:[1,5.6,12,19.6,19.9],
h:[[1,5.4,...on(CX.nf,2)],[6.8,11.6,...rows(CX.xrows)],...hs(13,19,hx(CX.mx,1100)),...hs(21.8,28,tx(CX.mxp,900))],
s:[[0,R?'Поиск в дампе не находит серийный номер PF0DEMO1: блок LENV закодирован':'A search of the dump does not find the serial number PF0DEMO1: the LENV block is encoded'],[5.8,R?'Поиск по содержимому находит его с меткой XOR 78':'The contents search finds it, with the XOR 78 badge'],[12.4,R?'В дампе выделены те же байты — в закодированном виде':'The same bytes are selected in the dump, in their encoded form'],[20.2,R?'Двойной клик открывает декодированные данные в панели фрагмента: серийный номер читается как текст':'A double click opens the decoded data in a fragment panel: the serial number reads as plain text']]},
{d:13,t:R?['История поиска','Недавние запросы']:['Search history','Recent queries'],
f:[[0,B+'h-before'],[1.8,B+'h-menu'],[5.6,B+'h-pick'],[7.6,B+'h-found']],
k:[[0,...all],[1.6,...all],[2.6,1.5,450,170],[7.6,1.5,450,170],[8.4,1.8,820,110],[13,1.8,820,110]],
p:[[0,520,420],[1.4,...mB],[5.2,320,177],[8.6,905,98]],c:[1.6,7.4],
h:[[.4,1.6,...on(CB.menuB,3)],[2.6,5.4,...on(CB.recent,2)],[5.6,7.4,...CB.h2],[8.6,13,...on(CB.enc3,1)]],
s:[[0,R?'Меню лупы: недавние запросы вместе с их кодировками':'The magnifier’s menu: recent queries, each with its encoding'],[6,R?'Выбранный запрос сразу выполняется снова':'A query picked from it runs again at once']]},
{d:20.6,t:R?['Библиотека шаблонов','Шаблоны под своими именами']:['The pattern library','Patterns under names of your own'],
f:[[0,B+'h-found'],[1.6,B+'s-menu'],[3.8,B+'s-dialog'],[5.6,B+'s-named'],[8.2,B+'s-added'],[10.2,B+'s-inmenu'],[16.2,B+'m-menu'],[18,B+'m-settings']],
k:[[0,...all],[1.4,1.5,450,170],[3.4,1.5,450,170],[4.2,1.5,640,380],[9.8,1.5,640,380],[10.4,1.5,450,220],[17.8,1.5,450,220],[18.4,1.3,640,320],[20.6,1.3,640,320]],
p:[[0,905,98],[1.2,...mB],[3.4,320,238],[5,640,376],[7.6,...mid1(CB.addB)],[10,...mB],[17.6,320,356],[19,700,301]],c:[1.4,3.6,5.2,8,10.2,17.8],
h:[[1.8,3.6,...CB.save],[5.8,6.8,...on(CB.sname,1)],[6.8,8.2,...on(CB.addB,2)],[10.6,15.4,...CB.dmiOpt],[16.2,17.8,...CB.manage],[18.6,20.6,...row(CB.dmiRow)]],
s:[[0,R?'«Сохранить шаблон поиска»: даём шаблону имя':'Save Search Pattern: we give the pattern a name'],[10.2,R?'Шаблон появился в меню поиска под своим именем':'The pattern is in the search menu under its name'],[15.6,R?'«Управление шаблонами поиска…» открывает список в настройках':'Manage Search Patterns… opens the list in the settings']]},
{d:24,t:R?['Общая библиотека','Одни шаблоны на всех ваших компьютерах']:['A shared library','The same patterns on all your computers'],
f:[[0,B+'m-settings'],[5.6,B+'f-ask'],[8,B+'f-ask2'],[9.4,B+'f-merged'],[15.6,B+'f-menu'],[18.8,B+'f-found']],
k:[[0,1.3,640,320],[15.2,1.3,640,320],[15.8,1.5,450,220],[18.6,1.5,450,220],[19.4,...all],[24,...all]],
p:[[0,700,301],[2,...mid1(CB.moveB)],[7.6,828,421],[11,700,330],[15.2,...mB],[18.4,320,321],[20,700,420]],c:[5.2,9.2,15.4,18.6],
h:[[.6,5.2,...on(CB.moveB,1)],[8,9.2,...on(CB.merge,1)],[9.8,11.8,...folder],[12,15.2,...row(CB.rows)],[16,18.6,...CB.fvh]],
s:[[0,R?'«Переместить…»: библиотека будет храниться в выбранной папке':'Move…: the library is kept in a folder you choose'],[2.6,R?'Выбираем папку, которую синхронизирует OneDrive, Dropbox, Google Drive или iCloud Drive':'We choose a folder that OneDrive, Dropbox, Google Drive or iCloud Drive syncs'],[5.8,R?'В папке уже есть шаблоны второго компьютера: объединяем':'The folder already holds the other computer’s patterns: we merge'],[9.8,R?'В списке — свои шаблоны и шаблоны второго компьютера':'The list holds our patterns and the other computer’s'],[15.8,R?'Шаблоны синхронизируются сами: шаблон со второго компьютера сразу работает в поиске':'Patterns sync by themselves: one from the other computer works in the search at once']]}].map(z=>({...z,d:z.d+2.2})); // 2.2 s of rest on the last frame of every scene, before the next title
Z.end={d:8,t:R?['ByteRipper','Поиск текста, hex и GUID — в дампе и внутри\nсжатых и закодированных узлов.\nИстория и общая библиотека шаблонов.\n\nWindows, macOS и браузер\nmaxshevelev.github.io/ByteRipper']:['ByteRipper','Text, hex and GUID search, in the dump and inside\ncompressed and encoded nodes.\nHistory and a shared pattern library.\n\nWindows, macOS and browser\nmaxshevelev.github.io/ByteRipper']};return Z}
