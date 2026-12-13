// The microcode film: no room, the first one removed, A0652 added, 906ED updated, the changes on the minimap, undo.
async function scenes(){const m=`microcode/${L}/`,C=await J(m),r=(a,b,x)=>[a,b,...x],near=[2,640,360],left=[1.3,400,250],form=[1.4,640,330],all=[1,640,360],rows=[2.2,291,270];
// A microcode takes two rows of the table: the recorded box is the lower one. Items and buttons are pointed at in their middle.
const pair=b=>[b[0]-3,b[1]-24,b[2]+6,b[3]+26],mid=b=>[b[0]+b[2]*.74,b[1]+b[3]*.6],out=b=>[b[0]-3,b[1]-3,b[2]+6,b[3]+6],under=b=>[b[0]+300,b[1]+b[3]+16];
const Z=[
{d:27,t:R?['Добавление микрокода','Процессор с маркировкой SRJ8F']:['Adding a microcode','For the processor marked SRJ8F'],
f:[[0,m+'fit'],[5.6,m+'aform'],[8.4,m+'checked'],[12.4,m+'unchecked'],[14,m+'aquery'],[18.4,m+'apicked'],[20.2,m+'fail'],[26.4,m+'fail-after']],
k:[[0,...left],[5.5,...left],[6.7,...form],[20.1,...form],[21.3,...near],[27,...near]],
p:[[0,620,480],[1.6,470,250],[5.4,...C.aopen],[8.2,...C.check],[10,620,362],[12.3,...C.uncheck],[13.8,...C.afield],[15.6,...under(C.afound)],[18.2,...C.apick],[20,...C.aok],[21.6,690,372],[26.2,...C.failOk]],c:[5.5,8.3,12.35,13.9,18.3,20.1,26.3],
h:[[1.2,4.8,6,149,427,193],[9,12,255,259,770,86],r(14.9,18,out(C.afound)),r(21.4,26,out(C.fail))],
s:[[0,R?'Таблица FIT: микрокоды, которые есть в прошивке':'The FIT table: the microcodes in this firmware'],[5.5,R?'Каталог микрокодов Intel':'The catalogue of Intel microcodes'],[8.3,R?'Фильтр «Только CPUID из этого образа»':'The filter “Only CPUIDs in this image”'],[12.3,R?'Поиск по CPUID, модели или S-SPEC':'Search by CPUID, model or S-SPEC'],[14.8,R?'SRJ8F: подходит микрокод A0652, Comet Lake H':'SRJ8F: the microcode is A0652, Comet Lake H'],[20.2,R?'Отказ: не хватает 0x15C00 байт. Дамп не изменён':'Refused: 0x15C00 bytes short. The dump is unchanged']]},
{d:21.6,t:R?['Освобождаем место','Для каких процессоров первый микрокод']:['Making room','Which processors the first microcode is for'],
f:[[0,m+'closed'],[3.4,m+'cpuid'],[8.6,m+'closed'],[10.4,m+'context1'],[11.6,m+'context1h'],[13.2,m+'removed'],[18.2,m+'removed-after']],
k:[[0,...left],[3.3,...left],[4.2,1.3,400,340],[8.4,1.3,400,340],[9.3,...left],[13.1,...left],[14.3,...near],[18.1,...near],[19.3,...left],[21.6,...left]],
p:[[0,560,480],[1.4,450,190],[3.2,...C.cpuid],[5,700,300],[8.4,700,300],[10.2,...C.row1],[11.7,...mid(C.remove)],[14.6,690,384],[18,...C.removedOk],[19.6,450,220]],c:[3.3,10.3,13.1,18.1],
h:[r(.8,3,pair(C.t906EA)),[4,8.4,153,168,528,420],r(11.6,13.1,C.remove),r(14.4,17.8,out(C.removed)),[19.4,21.6,6,149,427,146]],
s:[[0,R?'Первый микрокод: CPUID 906EA':'The first microcode: CPUID 906EA'],[3.3,R?'Процессоры с CPUID 906EA. Если на плате другой, микрокод лишний':'Processors with CPUID 906EA. With any other, this microcode is not needed'],[10.2,R?'Удаляем первый микрокод':'Removing the first microcode'],[13.2,R?'Микрокод удалён, три следующих сдвинуты вверх':'Removed, and the three after it moved up'],[18.2,R?'Место освободилось, таблица FIT исправлена':'There is room now, and the FIT table is corrected']]},
{d:21.2,t:R?['Повторяем добавление','Тот же поиск: SRJ8F']:['Adding it again','The same search: SRJ8F'],
f:[[0,m+'removed-after'],[2.4,m+'bform'],[4.4,m+'bquery'],[7.6,m+'bpicked'],[9.4,m+'added'],[17,m+'added-after']],
k:[[0,...left],[2.3,...left],[3.4,...form],[9.3,...form],[10.5,...near],[16.9,...near],[18.1,...rows],[21.2,...rows]],
p:[[0,560,480],[2.2,...C.bopen],[4.2,...C.bfield],[5.8,...under(C.bfound)],[7.4,...C.bpick],[9.2,...C.bok],[10.8,690,384],[16.8,...C.addedOk],[18.4,450,340]],c:[2.3,4.3,7.5,9.3,16.9],
h:[r(5,7.2,out(C.bfound)),r(10.6,16.4,out(C.added)),r(18.2,21.2,pair(C.tnew))],
s:[[0,R?'Снова «Добавить микрокод»':'Add Microcode once more'],[4.4,R?'A0652 для SRJ8F':'A0652 for SRJ8F'],[9.4,R?'Теперь места хватает: микрокод добавлен':'Now there is room: the microcode is added'],[13,R?'Диапазоны под защитой Boot Guard и вендора не затронуты':'Boot Guard and vendor protected ranges are untouched'],[17,R?'Строка A0652 в таблице FIT':'The A0652 row in the FIT table']]},
{d:22,t:R?['Обновление микрокода','Новая ревизия на месте старой']:['Updating a microcode','A newer revision in place of the old one'],
f:[[0,m+'added-after'],[4.4,m+'context2'],[5.7,m+'context2h'],[7.4,m+'cform'],[9.2,m+'cquery'],[12.6,m+'cpicked'],[14.4,m+'updated'],[18.6,m+'updated-after']],
k:[[0,...left],[.6,...left],[1.4,...rows],[3.4,...rows],[4.2,...left],[7.3,...left],[8.5,...form],[14.3,...form],[15.5,...near],[18.5,...near],[19.7,...rows],[22,...rows]],
p:[[0,560,480],[1.4,450,290],[4.2,...C.row2],[5.8,...mid(C.copen)],[9,...C.cfield],[10.6,...under(C.cfound)],[12.4,...C.cpick],[14.2,...C.cok],[15.8,690,384],[18.4,...C.updatedOk],[20,450,290]],c:[4.3,7.3,9.1,12.5,14.3,18.5],
h:[r(1,3.8,pair(C.told)),r(5.7,7.3,C.copen),r(9.8,12.2,out(C.cfound)),r(15.6,18.2,out(C.updated)),r(19.8,22,pair(C.tupd))],
s:[[0,R?'Оранжевая стрелка: есть более новая ревизия':'An orange arrow: a newer revision exists'],[4.3,R?'Заменяем микрокод 906ED':'Replacing the 906ED microcode'],[9.2,R?'Ревизия 104 вместо FA':'Revision 104 in place of FA'],[14.4,R?'Микрокод заменён':'The microcode is replaced'],[18.6,R?'Отметка вместо стрелки: в каталоге нет более новой':'A tick in place of the arrow: the newest in the catalogue']]},
{d:19.6,t:R?['Что изменилось в дампе','Все изменения видны на миникарте']:['What changed in the dump','Every change shows on the minimap'],
f:[[0,m+'updated-after'],...seq(m+'d',14,6.4,.17),[8.9,m+'band'],[13.6,m+'local']],
k:[[0,...all],[1.6,2.2,1100,600],[4.8,2.2,1100,600],[6,...all],[13.8,...all],[14.9,1.45,840,360],[19.6,1.45,840,360]],
p:[[0,900,500],[2.4,1140,640],[5.9,C.drag[0],C.drag[1]],[8.78,C.drag[0],C.drag[2],2.4],[10,1110,420],[13.4,...C.local],[15.4,1130,470]],c:[6.2,13.5],
h:[[1.8,4.8,...BAND],[9.6,12.6,...HEX],[15,19.6,...MAP]],
s:[[0,R?'Миникарта, режим «Обзор»: изменённый участок красный':'Minimap, Overview: the changed stretch is red'],[5.4,R?'Ведите курсор по миникарте с нажатой кнопкой мыши':'Drag on the minimap to get to the changed bytes'],[9.2,R?'До сохранения изменённые байты отображаются красным':'Changed bytes stay red until the file is saved'],[13.4,R?'Режим «Вблизи»: виден каждый изменённый байт':'Minimap, Local: every changed byte']]},
{d:26,t:R?['Отмена изменений','Каждая операция – один шаг']:['Undoing the changes','One step for each operation'],
f:[[0,m+'over'],[2.6,m+'menu1'],[4.4,m+'menu1h'],[6.6,m+'undo1'],[10,m+'menu2'],[11.4,m+'menu2h'],[13.2,m+'undo2'],[16,m+'menu3'],[17.4,m+'menu3h'],[19.2,m+'undo3']],
k:[[0,...left],[20.4,...left],[21.6,...all],[26,...all]],
p:[[0,400,400],[2.4,...C.menu],[3.4,...C.edit],[4.5,...mid(C.undo1)],[7.6,450,290],[9.8,...C.menu],[10.8,...C.edit],[11.6,...mid(C.undo2)],[14.2,450,340],[15.8,...C.menu],[16.8,...C.edit],[17.6,...mid(C.undo3)],[20,450,200],[22.4,1130,560]],c:[2.5,3.45,6.5,9.9,10.85,13.1,15.9,16.85,19.1],
h:[r(4.4,6.5,C.undo1),r(7,9.4,pair(C.told)),r(11.4,13.1,C.undo2),r(17.4,19.1,C.undo3),r(19.6,21,pair(C.t906EA)),[21.8,26,...MAP]],
s:[[0,R?'Меню «Правка», команда «Отменить»':'The Edit menu, the Undo command'],[6.6,R?'Обновление отменено: снова ревизия FA':'The update is undone: revision FA again'],[9.8,R?'Отменяем добавление':'Undoing the addition'],[15.8,R?'Отменяем удаление первого микрокода':'Undoing the removal of the first microcode'],[19.4,R?'Первый микрокод снова в таблице':'The first microcode is back in the table'],[21.6,R?'Исходный дамп: красного на миникарте нет':'The original dump: no red on the minimap']]}].map(z=>({...z,d:z.d+2.2})); // 2.2 s of rest before the next title
Z.end={d:8,t:R?['ByteRipper','Добавить, обновить или удалить микрокод:\nтаблица FIT обновляется автоматически,\nкаждый шаг можно отменить.\n\nWindows, macOS и браузер\nmaxshevelev.github.io/ByteRipper']:['ByteRipper','Add, update or remove a microcode:\nthe FIT table is updated automatically,\nand every step can be undone.\n\nWindows, macOS and browser\nmaxshevelev.github.io/ByteRipper']};return Z}
// Measured in the frames: the red band of the overview, the bytes, the whole minimap.
const BAND=[1178,658,97,18],HEX=[527,92,538,604],MAP=[1167,93,106,627];
