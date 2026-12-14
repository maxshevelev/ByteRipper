# rec.py OUT.json MODE : a real interactive session of the agent in a pseudo-terminal, its bytes with their times
import os,pty,sys,time,select,json,struct,fcntl,termios,base64
S=os.environ['BENCH']; out=sys.argv[1]; lang=sys.argv[2]; probe=len(sys.argv)>3
C,R=80,30; pid,fd=pty.fork()
if pid==0:
    os.chdir(S+'/bench'); e={k:v for k,v in os.environ.items() if not k.startswith(('CLAUDE','AGTERM','AGT_'))}; e.update(TERM='xterm-256color',COLORTERM='truecolor',IS_DEMO='1',LANG='en_US.UTF-8',CLAUDE_CODE_DISABLE_TERMINAL_TITLE='1')
    os.execvpe('claude',['claude','--mcp-config',S+f'/mcp-{lang}.json','--strict-mcp-config','--setting-sources=','--allowedTools','mcp__byteripper','--tools',''],e)
fcntl.ioctl(fd,termios.TIOCSWINSZ,struct.pack('HHHH',R,C,0,0)); t0=time.time(); ev=[]; marks={}
def pump(sec,quiet=None):
    end=time.time()+sec; last=time.time()
    while time.time()<end:
        r,_,_=select.select([fd],[],[],.1)
        if r:
            try: d=os.read(fd,65536)
            except OSError: return 'closed'
            ev.append([round(time.time()-t0,3),base64.b64encode(d).decode()]); last=time.time()
        elif quiet and time.time()-last>quiet: return 'quiet'
    return 'time'
def mark(n): marks[n]=round(time.time()-t0,3); open(S+'/mark','w').write(n); print(n,marks[n],flush=True)
def say(t):
    for ch in t: os.write(fd,ch.encode()); pump(.012)
    pump(1.2); os.write(fd,b'\r')
def size(r):
    fcntl.ioctl(fd,termios.TIOCSWINSZ,struct.pack('HHHH',r,C,0,0)); ev.append([round(time.time()-t0,3),'',r]); os.kill(pid,28)
def wheel(b,n,gap):
    for _ in range(n): os.write(fd,f'\x1b[<{b};30;12M'.encode()); pump(gap)
def save(): json.dump({'cols':C,'rows':R,'marks':marks,'events':ev},open(out,'w'))
pump(6)
if b'trust' in b''.join(base64.b64decode(x[1]) for x in ev): os.write(fd,b'\x1b[B'); pump(.8); os.write(fd,b'\r')
pump(9); mark('start'); save()
if not probe:
    q=[open(f'{S}/q{i}{"" if lang=="ru" else "-en"}.txt').read().strip() for i in (1,2)]
    mark('type1'); say(q[0]); mark('sent1'); pump(20); print(pump(400,7)); mark('done1'); size(260); pump(4); mark('tall1'); pump(1); size(R); pump(3); mark('back1'); save()
    mark('type2'); say(q[1]); mark('sent2'); pump(12); print(pump(300,7)); mark('done2'); size(260); pump(4); mark('tall2'); pump(1); size(R); pump(3); mark('back2')
save(); os.kill(pid,15)
