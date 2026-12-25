// The film on what is inside a dump: the tree, its zones in the bytes and on the minimap, a compressed and an encoded node opened as panels, the dock.
async function scenes(){const m=`inside/${L}/`,C=await J(m),left=[1.35,400,250],tree=[1.9,330,250],all=[1,640,360],map=[1.3,1000,436],mid=[1.12,500,320],dock=[1.7,360,620],row=b=>[b[0],b[1],b[2],b[3]],at1=b=>[b[0]+130,b[1]+11];
// An outline round a menu item, inside the menu's own borders.
const on=(b,g=0)=>[b[0]+g,b[1]+g,b[2]-2*g,b[3]-2*g],mid1=b=>[b[0]+b[2]/2,b[1]+b[3]/2];
const pill=x=>[x,702];
// The frames of the drag stand where the eased pointer is.
const drag=(t,d,back)=>Array.from({length:16},(_,i)=>{const n=i+1,v=n/16;let a=0,b=1;for(let j=0;j<24;j++){const c=(a+b)/2;ez(c)<v?a=c:b=c}return [t+a*d,m+(back?(n<16?'drag'+(16-n):'sw2'):'drag'+n),1]});
const Z=[
{d:17.5,t:R?['Что внутри дампа','Дерево, зоны и панели фрагментов']:['What is inside a dump','The tree, its zones and fragment panels'],
f:[[0,m+'open'],[3.4,m+'toolmenu'],[5.3,m+'toolmenu2'],[6.6,m+'tree'],[11.4,m+'bios']],
k:[[0,...all],[2.4,...all],[3.5,...left],[7,...left],[8.1,...tree],[17.5,...tree]],
p:[[0,700,420],[3.2,...C.tools],[5.4,...mid1(C.uefi)],[7.8,200,142],[9.4,200,164],[10.8,...at1(C.bios)],[13,60,230],[15,345,300]],c:[3.3,6.5,11.2],
h:[[4,6.5,...on(C.uefi)],[7.6,10.4,9,131,421,66],[12.4,14.4,9,153,260,285],[14.6,17.4,270,108,160,322]],
s:[[0,R?'Открыт дамп BIOS на 16 МБ':'A 16 MB BIOS dump is open'],[3,R?'Меню «Инструменты», команда «Структура UEFI»':'The Tools menu, UEFI Structure'],[7,R?'Регионы образа: дескриптор, ME, BIOS':'The regions of the image: descriptor, ME, BIOS'],[11,R?'Раскрываем BIOS-регион: в нём тома и области данных':'Opening the BIOS region: volumes and data areas inside'],[14.6,R?'Для каждого узла указаны тип и подтип':'Each node shows its type and subtype']]},
{d:27,t:R?['Узел в дампе','Зоны в байтах и скобки на миникарте']:['A node in the dump','Zones in the bytes, brackets on the minimap'],
f:[[0,m+'bios'],[2,m+'vol'],[17.4,m+'vol2']],
k:[[0,...left],[2.4,...left],[3.8,1.5,760,400],[9,1.5,760,400],[10.2,...map],[14.6,...map],[15.8,...left],[17.8,...left],[19,...map],[27,...map]],
p:[[0,500,420],[1.8,...at1(C.vol)],[4.4,700,310],[7,700,520],[10.6,1140,360],[12.4,1140,480],[17.2,...at1(C.vol2)],[19.6,1140,620],[21.4,1140,650]],c:[1.9,17.3],
h:[[4,6.4,520,267,546,132],[6.6,9.2,520,383,546,304],[10.6,14.4,1165,342,113,152],[19.4,27,1165,628,113,51]],
s:[[0,R?'Выбираем том':'Selecting a volume'],[2.6,R?'Дамп переходит к его началу':'The dump goes to where it starts'],[4.2,R?'Жёлтая зона: заголовок':'The yellow zone: the header'],[6.6,R?'Бирюзовая зона: тело':'The teal zone: the body'],[10,R?'Скобка на миникарте: положение и размер тома':'The bracket on the minimap: where the volume lies and how big it is'],[15,R?'Выбираем другой том':'Selecting another volume'],[18.6,R?'Скобка ниже и короче: том ближе к концу дампа и меньше':'Lower and shorter: this volume is nearer the end, and smaller']]},
{d:33,t:R?['От байтов к узлу','В каком узле лежит найденное место']:['From bytes to a node','Which node holds the place you found'],
f:[[0,m+'c-typed'],[2.6,m+'c-found'],[9,m+'c-shown'],[17.4,m+'c-found2'],[21,m+'c-menu'],[23.4,m+'c-item'],[26.2,m+'c-shown2']],
k:[[0,1.3,760,250],[7,1.3,760,250],[8.2,...left],[10.6,...left],[11.8,1.7,360,290],[16.2,1.7,360,290],[17.4,1.3,760,400],[25.8,1.3,760,400],[27,1.2,470,410],[33,1.2,470,410]],
p:[[0,860,220],[1.6,640,80],[4.6,980,440],[8.4,...C.reveal],[12.2,300,375],[16,640,80],[18.6,1040,436],[20.6,...C.byte],[23.2,...mid1(C.showin)],[27.8,C.node2[0]+230,C.node2[1]+30]],c:[8.8,20.8,26],
h:[[.6,2.4,...(R?[492.0, 45.0, 435.0, 43.0]:[478.0, 45.0, 459.0, 43.0])],[3.6,7,524,408,541,36],[7.6,8.8,406,77,28,28],[11.6,16.2,...C.node1.slice(0,4)],[18.2,20.2,953,406.5,78.5,23],[21.8,26,...on(C.showin)],[27.6,33,C.node2[0],C.node2[1]-22,C.node2[2],44]],
s:[[0,R?'Ищем в дампе текст «Lenovo Certificate»':'Searching the dump for “Lenovo Certificate”'],[2.8,R?'Текст найден. К какому узлу он относится?':'Found. Which node does it belong to?'],[7,R?'Кнопка «Показать в дереве узел под курсором»':'The button “Show the node under the caret in the tree”'],[9.4,R?'Дерево раскрылось: это PK, ключ платформы Secure Boot':'The tree opens: this is PK, the Secure Boot platform key'],[16.4,R?'Другое место: текст видео-BIOS Intel':'Another place: text of the Intel video BIOS'],[20.2,R?'Та же команда есть в контекстном меню байта':'The same is in the context menu of a byte'],[26.4,R?'Найден файл IntelGopVbt: настройки видео Intel':'It is the IntelGopVbt file: Intel video settings']]},
{d:21,t:R?['Сжатые данные','Что лежит внутри секции LZMA']:['Compressed data','What an LZMA section holds'],
f:[[0,m+'sec0'],[5.6,m+'sec'],[12,m+'ctx'],[14.4,m+'ctxh'],[15.8,m+'part']],
k:[[0,...left],[1.2,...tree],[15.4,...tree],[16.8,...mid],[21,...mid]],
p:[[0,500,420],[2,98,290],[5.2,68,274],[7.4,30,300],[11.6,...at1(C.sec)],[14.5,...mid1(C.open1)],[17.4,276,106]],c:[5.4,11.8,15.7],
h:[[2,4.8,72,C.sec[1],24,C.sec[3]],[7,11,4,C.sec[1]-1,14,3*C.sec[3]+2],[13,15.7,...on(C.open1)],[17.2,20.8,246,79,54,22]],
s:[[0,R?'Значок у секции: её содержимое сжато':'The icon on the section: its contents are compressed'],[5.2,R?'Раскрываем: секция распакована прямо в дереве':'Opening it: the section is decompressed right in the tree'],[7.2,R?'Полоска слева: в файле эти узлы хранятся сжатыми':'The bar on the left: the file holds these nodes compressed'],[11.4,R?'Открываем распакованное тело отдельной панелью':'Opening the decompressed body in a panel of its own'],[16.4,R?'Метка LZMA: панель показывает распакованные данные':'The LZMA badge: the panel shows decompressed data']]},
{d:18,t:R?['Панель фрагмента','Свои байты и свои инструменты']:['A fragment panel','Its own bytes and its own tools'],
f:[[0,m+'part'],[4.4,m+'pvol'],[9.2,m+'pfile'],[14.6,m+'dock1']],
k:[[0,...mid],[3,...mid],[4.2,1.6,400,330],[8,1.6,400,330],[9.4,...mid],[13.6,...mid],[15.6,...dock],[18,...dock]],
p:[[0,700,420],[1.6,170,118],[4.2,...at1(C.pvol)],[6,260,330],[9,...at1(C.pfile)],[10.8,720,480],[14.2,...C.fold],[16,120,702]],c:[4.3,9.1,14.5],
h:[[1.4,3.8,18,107,396,24],[5.4,8.6,25,214,392,250],[10.4,13.4,506,344,546,304],[15.8,17.9,6,691,272,23]],
s:[[0,R?'В панели та же «Структура UEFI», но для фрагмента':'The panel has UEFI Structure too, for the fragment'],[4.2,R?'В томе десятки модулей: они были сжаты':'Dozens of modules in the volume: they were compressed'],[9,R?'Зоны и адреса считаются от начала фрагмента':'Zones and addresses count from the fragment’s start'],[13.6,R?'Сворачиваем панель: она остаётся в доке':'Minimizing the panel: it stays in the dock']]},
{d:41,t:R?['Закодированные данные','Блок LENV с данными платы Lenovo']:['Encoded data','The LENV block with a Lenovo board’s data'],
f:[[0,m+'dock1'],[2.2,m+'dmi'],[5,m+'lenv'],[13,m+'ctx2'],[15.3,m+'ctx2h'],[16.8,m+'part2'],[22,m+'l-serial'],[28.6,m+'l-mtm'],[35.2,m+'l-key']],
k:[[0,...left],[4.8,...left],[6,...tree],[8.6,...tree],[9.8,1.5,760,400],[12,1.5,760,400],[13,...left],[16.6,...left],[17.8,...mid],[22.6,...mid],[23.8,1.8,800,360],[27,1.8,800,360],[28.1,...mid],[29.2,...mid],[30.4,1.8,800,520],[33.6,1.8,800,520],[34.7,...mid],[35.8,...mid],[37,1.8,800,500],[41,1.8,800,500]],
p:[[0,500,420],[2,...C.badge],[4.8,...at1(C.lenv)],[6.6,98,266],[9.8,1000,480],[12.8,...at1(C.lenv)],[15.4,...mid1(C.open2)],[18.2,168,106],[19.8,1060,330],[21.8,...at1(C.rserial)],[24.2,1066,372],[28.4,...at1(C.rmtm)],[30.8,1066,548],[35,...at1(C.rkey)],[37.4,1066,612]],c:[2.1,4.9,12.9,16.7,21.9,28.5,35.1],
h:[[6.4,8.8,72,C.lenv[1],24,C.lenv[3]],[9.6,12,522,366,548,324],[14,16.7,...on(C.open2)],[18,19.6,139,79,66,22],[19.8,21.4,908,124,144,560],[24,27.2,950,346,76,28],[30.6,33.8,958,522,94,28],[37.2,41,908,554,144,76]],
s:[[0,R?'Кнопка Lenovo DMI находит хранилище данных платы':'The Lenovo DMI button finds the store of the board’s data'],[4.8,R?'Замок: блок хранится закодированным':'The padlock: the block is stored encoded'],[9.4,R?'В файле его текст не прочитать':'Its text cannot be read in the file'],[12.8,R?'Открываем декодированный блок':'Opening the block decoded'],[17.4,R?'Метка XOR 78: чем блок был закодирован':'The XOR 78 badge: how the block was encoded'],[19.7,R?'Теперь текст читается':'Now the text can be read'],[21.7,R?'Выбираем запись: в дампе подсвечен серийный номер платы':'Select an entry: the board’s serial number lights up in the dump'],[28.3,R?'Тип и модель машины':'The machine type and model'],[34.9,R?'Ключ Windows: значение видно прямо в дампе':'The Windows key: its value is readable right in the dump']]},
{d:24,t:R?['Панели в доке','Переключение и возврат к дампу']:['Panels in the dock','Switching, and back to the dump'],
f:[[0,m+'sw2'],[3.4,m+'sw1'],[6.6,m+'sw2'],...drag(10,1.8),...drag(15.4,1,1),[19.6,m+'end']],
k:[[0,...dock],[8,...dock],[9.2,...all],[24,...all]],
p:[[0,360,560],[1.4,380,702],[3.2,...pill(110)],[6.4,...pill(340)],[9.6,760,90],[11.8,760,390,1.8],[16.4,760,90,1],[19.2,700,57],[21.8,200,702]],c:[3.3,6.5,9.9,19.5],
h:[[1,3,6,691,470,23],[12.6,15.2,9,60,1262,320],[17.6,19.2,4,48,1272,20],[21.8,23.8,6,691,470,23]],
s:[[0,R?'Обе панели открыты, их ярлыки – в доке':'Both panels are open, with their pills in the dock'],[3.2,R?'Клик по ярлыку в доке переключает панели':'A click on a pill switches panels'],[9,R?'Тянем панель за заголовок и смотрим, что под ней':'Pulling the panel by its header to look beneath it'],[15.2,R?'Отпускаем: панель возвращается на место':'Let go, and the panel comes back'],[17.4,R?'Клик за пределами панели сворачивает её':'A click outside the panel minimizes it'],[20.8,R?'Исходный дамп на экране, панели остались в доке':'The dump is back, the panels stay in the dock']]}].map(z=>({...z,d:z.d+2.2})); // 2.2 s of rest on the last frame of every scene, before the next title
Z.end={d:8,t:R?['ByteRipper','Дерево UEFI ведёт к нужным байтам, даже если\nони сжаты или закодированы.\n\nWindows, macOS и браузер\nmaxshevelev.github.io/ByteRipper']:['ByteRipper','The UEFI tree leads to the bytes you need, even when\nthey are compressed or encoded.\n\nWindows, macOS and browser\nmaxshevelev.github.io/ByteRipper']};return Z}
