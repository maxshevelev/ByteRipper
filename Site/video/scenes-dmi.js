// The film on the board's data: one button finds it in any maker's dump, and an area is copied into the same place of another dump.
async function scenes(){const M=['asus','acer','hp','huawei','panasonic','apple'],C={};for(const m of ['lenovo',...M])C[m]=await J(`dmi/${m}/${L}/`);const t=`dmi/transfer/${L}/`,T=await J(t),ln=`dmi/lenovo/${L}/`,E=C.lenovo;
const all=[1,640,360],top=[1.35,474,200],out=(b,e=3)=>[b[0]-e,b[1]-e,b[2]+2*e,b[3]+2*e],mid=b=>[b[0]+b[2]/2,b[1]+b[3]/2],on=b=>[b[0]+b[2]*.7,b[1]+b[3]*.6],val=b=>[14,b[1]-3,504,b[3]+6],detail=b=>[2,320,b[1]-50];
const LH=[3,46,640,22],RH=[643,46,634,22],left=[523,T.row??372,338,322],right=[946,T.row??372,331,322];
const Z=[
{d:17,t:R?['Найти DMI-области','и перенести в другой дамп']:['Find DMI areas','and copy them to another dump'],
f:[[0,ln+'open'],[5.5,ln+'menu'],[7.2,ln+'tree'],[10.6,ln+'dmi'],[11.9,ln+'snV'],[14.4,ln+'keyV']],k:[[0,...all],[4.6,...all],[5.4,...top],[11,...top],[12.3,...detail(E.snV)],[17,...detail(E.keyV)]],
p:[[0,640,400],[5.3,...E.tools],[7,...on(E.uefi)],[8.6,470,160],[10.4,...mid(E.badge)],[12.2,505,E.snV[1]+40]],c:[5.4,7.1,10.5],
h:[[5.8,7.2,...out(E.uefi)],[8,10.5,...out(E.badge)],[12.4,14.3,...val(E.snV)],[14.7,17,...val(E.keyV)]],s:[[0,'']]},
{d:10.8,t:R?['Шесть других производителей','Одна и та же кнопка']:['Six more manufacturers','The same button'],
f:M.map((m,i)=>[i*1.8,`dmi/${m}/${L}/sn`]),k:[[0,1.9,337,250]],p:[[0,620,330]],c:[],
h:M.flatMap((m,i)=>[[i*1.8+.15,i*1.8+1.75,...out(C[m].badge)],[i*1.8+.15,i*1.8+1.75,...out(C[m].sn,1)]]),s:[[0,'']]},
{d:26.5,t:R?['Данные платы в чистый BIOS','Копирование в соседнюю панель']:['The board’s data into a clean BIOS','Copy to Other Pane'],
f:[[0,t+'pair'],[6.4,t+'menu'],[8,t+'tree'],[10,t+'dmi'],[12,t+'ctx'],[13.6,t+'zone'],[14,t+'selected'],[16.6,t+'app'],[17.8,t+'edit'],[19.4,t+'copy'],[20,t+'copied']],
k:[[0,...all],[5.4,...all],[6.3,...top],[9.9,...top],[11.2,...all],[11.6,...all],[12.6,1.5,700,470],[15.4,1.5,700,470],[16.5,1.5,400,240],[19.8,1.5,400,240],[21.2,1.5,870,480],[26.5,1.5,870,480]],
p:[[0,640,420],[6.2,...T.tools],[7.8,...on(T.uefi)],[9.8,...mid(T.badge)],[11.9,...T.bytes],[13.5,...on(T.zone)],[16.4,...mid(T.main)],[17.7,...on(T.edit)],[19.3,...on(T.copy)],[21.4,900,330]],c:[6.3,7.9,9.9,12,13.9,16.5,19.9],
h:[[.8,3,...LH],[3.2,5.4,...RH],[8.3,9.9,...out(T.badge)],[13.1,14,...out(T.zone)],[14.3,16.2,...left],[18.5,19.9,...out(T.copy)],[21.4,25.8,...right]],s:[[0,'']]},
{d:26.5,t:R?['Любая другая область','И отмена одним шагом']:['Any other area','Undone in one step'],
f:[[0,t+'copied'],[1,t+'app'],[1.9,t+'blockitem'],[3,t+'block0'],[4.2,t+'block1'],[5.4,t+'block2'],[7,t+'blocksel'],[9.4,t+'copy2'],[10.6,t+'blockcopied'],[13.4,t+'other'],[14.8,t+'undo'],[16.4,t+'undone']],
k:[[0,...all],[.9,1.5,400,240],[2.8,1.5,400,240],[3.8,1.6,640,360],[6.8,1.6,640,360],[7.8,...all],[8.4,...all],[9.3,1.5,400,240],[10.4,1.5,400,240],[11.6,1.5,870,480],[13.6,1.5,870,480],[14.6,1.5,400,240],[16.2,1.5,400,240],[17.4,1.5,870,480],[20.4,1.5,870,480],[21.4,...all],[26.5,...all]],
p:[[0,500,330],[.8,...mid(T.main)],[1.8,...on(T.edit3)],[2.8,...on(T.block)],[4.1,...mid(T.fields[0])],[5.2,...mid(T.fields[2])],[6.8,...mid(T.ok)],[8.6,...mid(T.main)],[9.3,...on(T.copy2)],[11.4,900,330],[13.3,...T.other],[14.2,...mid(T.main)],[15.4,...on(T.undo)],[17.4,900,330]],c:[.9,2.9,4.15,5.3,6.9,8.7,10.5,13.35,14.3,16.3],
h:[[2,2.9,...out(T.block)],[3.3,4.2,...out(T.fields[0])],[5.4,6.7,...out(T.fields[2])],[7.9,9,...left],[9.5,10.5,...out(T.copy2)],[11.8,13.1,...right],[15,16.3,...out(T.undo)],[21.6,26,448,372,68,322],[21.6,26,868,372,70,322]],s:[[0,'']]},
];
Z.end={d:6,t:['ByteRipper',R?'Lenovo, ASUS, Acer, HP, Huawei, Panasonic, Apple\nWindows, macOS и браузер · maxshevelev.github.io/ByteRipper\nВсе номера и ключи в ролике вымышлены':'Lenovo, ASUS, Acer, HP, Huawei, Panasonic, Apple\nWindows, macOS and the browser · maxshevelev.github.io/ByteRipper\nAll numbers and keys in the film are fictional']};
return Z}
