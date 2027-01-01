// The front page's looping animation: five features, one or two callouts each, no captions and no title cards (the user, 2027-01-01).
async function scenes(){const cm=`hero/cmp/${L}/`,le=`hero/lenovo/${L}/`,uc=`microcode/${L}/`,me=`hero/me/${L}/`,pi=`hero/pic/${L}/`;
const C=await J(cm),N=await J(le),U=await J(uc),M=await J(me),P=await J(pi);
const all=[.96,640,360],out=(b,e=3)=>[b[0]-e,b[1]-e,b[2]+2*e,b[3]+2*e],by=b=>[Math.min(1230,b[0]+b[2]+12),b[1]+b[3]+12],t=(ru,en)=>R?ru:en;
// Measured in the frames: the minimap, the difference, the values of a Lenovo block.
const MAP=[1164,74,113,643],DIFF=[184,384,48,20],DATA=[14,513,504,N.keyV[1]+20-513],Y0=M['File System State'][1]-3,E=M['EOM on First Boot'],ME=[13,Y0,414,E[1]+E[3]+1-Y0];
// A panel is 518 wide: at this zoom the label stands beside it, over the bytes.
const side=y=>[1.55,400,y];
const Z=[
{d:13.6,f:[[0,cm+'c0'],[9.1,cm+'n1']],k:[[0,...all]],p:[[0,700,470],[1.2,1110,430],[5.6,1110,430],[6.6,...C.next]],c:[9],h:[[9.6,13.6,...DIFF],[9.6,13.6,DIFF[0]+580,...DIFF.slice(1)]],
n:[[.6,5.4,MAP,t(['Миникарта','Различия видны сразу по\u00a0всему\u00a0дампу'],['Minimap','Differences across the whole dump at a\u00a0glance']),[-420,-60]],
[5.9,13.6,[C.next[0]-15,C.next[1]-14,30,28],t(['Переход к различиям','Одной кнопкой, сразу в\u00a0двух\u00a0панелях'],['Jump to the differences','One button moves both panes']),[-330,170]]]},
{d:7,f:[[0,le+'dmi'],[.9,le+'keyV']],k:[[0,...all],[.4,...all],[1.5,...side(545)]],p:[[0,600,420]],c:[],
n:[[1.6,7,DATA,t(['Данные платы','Серийный номер, UUID и\u00a0ключ\u00a0Windows'],['Board data','Serial number, UUID and\u00a0Windows\u00a0key']),[612,0]]]},
{d:14.4,f:[[0,uc+'removed-after'],[2,uc+'bform'],[2.9,uc+'bquery'],[7.9,uc+'bpicked'],[8.5,uc+'added-after']],k:[[0,...all],[.3,...all],[1.3,...side(260)],[1.9,...side(260)],[3,1.4,640,330],[8.4,1.4,640,330],[9.4,...side(260)]],p:[[0,600,420],[1.7,...U.bopen],[3.4,760,430],[8.3,...U.bok],[9.6,700,560]],c:[1.8,8.4],
n:[[3.2,8.2,out(U.bfound),t(['Добавление микрокода','Поиск в каталоге по маркировке процессора'],['Adding a microcode','Found in the catalogue by the processor’s S-Spec']),[0,190]],[9.4,14.4,[U.tnew[0]-3,U.tnew[1]-24,U.tnew[2]+6,U.tnew[3]+26],t(['Микрокод в таблице FIT','Таблица исправлена автоматически'],['Microcode in the FIT table','The table is corrected automatically']),[660,0]]]},
{d:7.2,f:[[0,me+'me']],k:[[0,...all],[.4,...all],[1.5,...side(400)]],p:[[0,600,420]],c:[],
n:[[1.6,7.2,ME,t(['Проверка ME-региона','Работал ли ME и закроется ли режим производства'],['Checking the ME region','Has the ME run, and will Manufacturing Mode close?']),[680,0]]]},
{d:12.4,f:[[0,pi+'found'],[6.9,pi+'card']],k:[[0,...all],[.4,...all],[1.5,...side(500)],[6.9,...side(500)],[8,1.1,700,321]],p:[[0,600,420]],c:[],
n:[[1.6,6.6,P.nest,t(['Поиск в сжатых секциях','Обычный hex-редактор этого не\u00a0найдёт'],['Search inside compressed sections','An ordinary hex editor cannot find\u00a0this']),[612,-40]],[8,12.4,out(P.image,4),t(['Найденный логотип','Распакован автоматически'],['Logo found','Decompressed automatically']),[425,0]]]}];
Z.callouts=1;Z.end={d:4,t:R?['ByteRipper','Редактор дампов BIOS и EC\n\nWindows, macOS и браузер']:['ByteRipper','BIOS and EC dump editor\n\nWindows, macOS and the browser']};return Z}
