// The film on a BIOS in two chips: one chip alone, the two joined, an edit in the whole image, a file for each chip.
async function scenes(){const m=`segments/${L}/`,C=await J(m),r=(a,b,x)=>[a,b,...x],near=[2,640,360],left=[1.3,400,280],form=[1.4,640,330],all=[1,640,360],item=b=>[b[0]+40,b[1]+b[3]/2],map=[1164,96,113,620];
const out=b=>[b[0]-8,b[1]-4,b[2]+16,b[3]+8];
return [
{d:10.4,t:R?['BIOS на двух чипах','Два файла с программатора: 8 и 16 МБ']:['BIOS on two chips','Two files from the programmer, 8 and 16 MB'],
f:[[0,m+'one'],[4,m+'onetree']],k:[[0,...left],[9,...left]],p:[[0,700,420]],c:[],
h:[[.8,3.6,8,46,222,22],[5,10.4,9,131,421,46]],
s:[[0,R?'Первый чип, 8 МБ: файл, который сохранил программатор':'The first chip, 8 MB: the file the programmer saved'],[4,R?'Дескриптор и ME-регион. Региона BIOS здесь нет':'The descriptor and the ME region. There is no BIOS region here']]},
{d:19.4,t:R?['Объединение в один образ','Второй файл дописывается в конец первого']:['Joining them into one image','The second file goes after the first'],
f:[[0,m+'shut'],[2.2,m+'file'],[5.2,m+'joined'],[11,m+'seg'],[13.6,m+'form']],
k:[[0,...left],[5.1,...left],[6.2,...all],[10.8,...all],[11.6,...left],[13.5,...left],[14.6,...near]],
p:[[0,500,420],[2,...C.menu],[5,...item(C.fileitem)],[6.6,800,560],[10.8,...C.menu],[13.4,...item(C.segitem)],[15,960,560]],c:[2.1,5.1,10.9,13.5],
h:[r(2.8,4.6,out(C.fileitem)),[6.6,8.4,9,698,421,18],[8.6,10.6,...map],r(11.8,13.2,out(C.segitem)),[14.9,19.4,398,C.form[1]+49,484,56]],
s:[[0,R?'Меню «Файл», команда «Дописать файл в конец»':'The File menu, the Append File command'],[5.2,R?'Один образ: 24 МБ':'One image of 24 MB'],[8.4,R?'У каждого чипа свой цвет в дампе и на миникарте':'Each chip has its colour in the dump and on the minimap'],[10.9,R?'Меню «Сегменты»: список частей':'The Segments menu: the list of parts'],[13.6,R?'Каждая часть помнит свой файл':'Each part remembers its file']]},
{d:25,t:R?['Правка целого образа','Структура UEFI и таблица FIT']:['Editing the whole image','UEFI structure and the FIT table'],
f:[[0,m+'closed'],[2,m+'toolmenu0'],[4,m+'tree'],[8,m+'toolmenu'],[10,m+'fit'],[13.4,m+'context'],[15.2,m+'picked'],[18.2,m+'updated'],[22.2,m+'after']],
k:[[0,...left],[15.1,...left],[16.2,...form],[18.1,...form],[19.2,...near],[22.1,...near],[23.2,...all]],
p:[[0,500,420],[1.8,...C.tools2],[3.8,...C.uefiItem],[5.2,560,480],[7.8,...C.tools3],[9.8,...C.fitItem],[13.2,...C.rowc],[15,...C.replace],[18,...C.ok],[19.4,960,540],[22,...C.okd]],c:[1.9,3.9,7.9,9.9,13.3,15.1,18.1,22.1],
h:[[4.8,7.4,9,131,421,68],[10.8,13,9,C.row[1]-23,421,46],r(16.4,17.8,C.found),r(19.4,21.8,C.updated),[23.3,25,...map]],
s:[[0,R?'Инструменты видят оба чипа как одну прошивку':'The tools see both chips as one firmware'],[4,R?'Теперь на месте и регион BIOS':'Now the BIOS region is there too'],[10,R?'Таблица FIT: для 806D1 есть более новая ревизия':'The FIT table: 806D1 has a newer revision'],[13.2,R?'Обновляем микрокод':'Updating the microcode'],[18.2,R?'Микрокод заменён и в резервной копии Top Swap':'Replaced, in the Top Swap backup as well'],[22.2,R?'Изменённые места на миникарте красные':'The changed places are red on the minimap']]},
{d:17,t:R?['Файл для каждого чипа','Сохранение ровно по границе']:['A file for each chip','Saved exactly at the boundary'],
f:[[0,m+'seg2'],[2.2,m+'form2'],[8.6,m+'saving'],[13,m+'saved']],
k:[[0,...left],[2.1,...left],[3.2,...near],[12.9,...near],[14,...all]],
p:[[0,120,240],[2,...item(C.seg2item)],[3.6,960,560],[8.4,...C.save],[12.8,...C.saveOk]],c:[2.1,8.5,12.9],
h:[[3.6,7.6,398,C.changed[1]-4,484,28],r(9.2,12.3,C.saving)],
s:[[0,R?'Снова список сегментов':'The list of segments again'],[2.2,R?'Изменён только второй чип. Первый прошивать не нужно':'Only the second chip has changed. The first needs no flashing'],[8.2,R?'Сохраняем всё отдельными файлами: 8 и 16 МБ':'Saving everything as separate files, 8 and 16 MB'],[13,R?'Готово: у каждого чипа свой файл':'Done: each chip has its own file']]}]}
