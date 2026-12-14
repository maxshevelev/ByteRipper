import json,os,sys
L=sys.argv[1]; R=L=='ru'; f=f's-{L}-3'; a=f'a-{L}-3'; m=f'm-{L}-3'
d=json.load(open(f+'.json')); M=d['marks']; t0=os.path.getmtime(f+'.json')-M['back2']; log=[(x[0],x[2]/1000-t0) for x in json.load(open(a+'/log.json'))]
def lg(t): return f"{a}/{([k for k,x in log if x<=t] or ['001'])[-1]}.png"
F=[]; tb=m+'/both-tb.png'
def add(n,at,mode,**k): F.append({'n':n,'at':round(at,2),'mode':mode,**k})
def lapse(pre,a0,a1,N):
    for i in range(N): t=a0+(a1-a0)*i/(N-1); add(f'{pre}{i+1}',t,'desk',row=5,log=lg(t))
add('both',M['start'],'main',page=m+'/both.png',tb=tb); add('desk0',M['type1'],'desk',row=8,log=lg(M['type1']))
for i in range(40): add(f'ta{i+1}',M['type1']+(M['sent1']-.4-M['type1'])*(i+1)/40,'type',row=7)
lapse('wa',M['sent1']+.6,max(x for k,x in log if x<M['done1'])+1.5,60)
T=M['tall1']
if R:
    add('rep1',T,'rep',rowOf='В дампе платы стёрт',marks={'bad':['В дампе платы стёрт','сплошные FF'],'lz':['сплошные FF','загрузится']})
    add('rep2',T,'rep',rowOf='Что в порядке',marks={'me':['Дескриптор и ME','каждой платы'],'own':['- Данные платы','не пустая']})
    add('rep3',T,'rep',rowOf='Как исправить',marks={'mix':['В дампе BIOS','зависят от версии'],'five':['│ *Область','│ Карта']})
    add('rep3s',T,'rep',rowOf='Получится V1.20',above=14,marks={'stay':['Получится V1.20']})
    add('rep4',T,'rep',rowOf='До прошивки',marks={'again':['1. Считайте','месте'],'ask':['Перенести эти пять','Файл я не']})
else:
    add('rep1',T,'rep',rowOf='The fault is in',marks={'bad':['The fault is in','Acer_board.bin'],'lz':['It sits inside','read\\.$']})
    add('rep2',T,'rep',rowOf='What looks fine',marks={'me':['- ME code','point to damage'],'own':["- The board's own",'Windows key area']})
    add('rep3a',T,'rep',rowOf="Don't copy only",marks={'mix':["Don't copy only","still wouldn't"]})
    add('rep3',T,'rep',rowOf='Both files carry',marks={'five':['│ *Area','│ Flash map']})
    add('rep3s',T,'rep',rowOf="together. The board's",above=16,marks={'stay':["together. The board's",'stay as they are']})
    add('rep4',T,'rep',rowOf='Before flashing',marks={'again':['1. Read the chip','a new read'],'ask':['Want me to copy','undone']})
for n,p in (('bad0','b-%s/bad'),('bad1','x-%s-3/bad'),('dmi1','x-%s-3/dmi')): add(n,T,'main',page=p%L+'.png',tb=tb)
for i in range(16): add(f'tb{i+1}',M['type2']+(M['sent2']-.4-M['type2'])*(i+1)/16,'type',row=7)
lapse('wb',M['sent2']+.6,M['done2']-.2,30); add('copy',M['done2'],'desk',row=5,log=f"x-{L}-3/copy{3 if R else 5}.png")
T=M['tall2']
if R:
    add('rep5',T,'rep',rowOf='Все пять областей перенесены',marks={'done':['Все пять областей','распаковывается'],'ver':['│ Таблица','│ BIOS'],'dxe':['│ Том DXE']})
    add('rep6',T,'rep',rowOf='Проверка$',marks={'only':['- Отличия от','UUID на месте'],'sums':['- Контрольные суммы','не нужно'],'save':['1. Сохраните'],'real':['Образ теперь','запуск покажет']})
else:
    add('rep5',T,'rep',rowOf='The image is repaired',marks={'done':['The image is repaired','Acer_board.bin now'],'ver':['│ BIOS version'],'dxe':['│ DXE volume']})
    add('rep6',T,'rep',rowOf='Checks after the copy',marks={'only':['- Board data','still differs'],'sums':['- Structure','clean file has too'],'save':['1. Use Save As','Save would'],'real':['These checks show','show whether']})
json.dump({'session':f+'.json','out':os.path.join(os.environ['SITE'],'shots/agent',L),'frames':F},open(f'spec-{L}.json','w')); print(L,len(F))
