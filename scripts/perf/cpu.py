"""Alternating rounds: flat vs per-chat groups. Medians over rounds."""
import os,re,statistics as st,subprocess,collections
root='/sys/fs/cgroup'+open('/proc/self/cgroup').read().strip().split('::')[1]
L=os.path.dirname(os.path.abspath(__file__))+'/load'
def w(p,v): open(p,'w').write(str(v))
def mk(p,**k):
    p=f'{root}/{p}'; os.makedirs(p,exist_ok=True)
    for f,v in k.items(): w(f'{p}/{f.replace("__",".")}',v)
    return p
c=mk('ctl'); w(c+'/cgroup.procs',os.getpid()); w(root+'/cgroup.subtree_control','+cpu')
flat=mk('flat'); e=mk('engine',cpu__weight=1000); mk('chats'); w(root+'/chats/cgroup.subtree_control','+cpu')
a=mk('chats/a'); b=mk('chats/b'); T=2.2
def run(cg,*x): return subprocess.Popen(['taskset','-c','14-17',L,*map(str,x)],stdout=subprocess.PIPE,text=True,preexec_fn=lambda:w(cg+'/cgroup.procs',os.getpid()))
def setw(wa,wb,idle=0): w(a+'/cpu.idle',0); w(a+'/cpu.weight',wa); w(b+'/cpu.weight',wb); idle and w(a+'/cpu.idle',1)
S=[('idle machine',None,flat,None,flat),
   ('today: one group',None,flat,flat,flat),
   ('per chat, equal',(100,100),e,a,b),
   ('per chat, B on screen 100:25',(25,100),e,a,b),
   ('per chat, A background (idle)',(100,100,1),e,a,b)]
R=collections.defaultdict(lambda:collections.defaultdict(list))
for _ in range(4):
    for n,ws,ge,ga,gb in S:
        if ws: setw(*ws)
        ps={'eng':run(ge,'lat',T),'B':run(gb,'spin',T,1)}
        if ga: ps['A']=run(ga,'spin',T,16)
        for k,p in ps.items():
            o=p.communicate()[0]
            if k=='eng': 
                for q in ('p50','p95','p99'): R[n][q].append(float(re.search(q+r' ([\d.]+)',o)[1]))
            else: R[n][k].append(float(o.split()[0]))
print(f'{"":32}{"engine p50":>11}{"p95":>7}{"p99":>7}   {"B work/s":>9}{"A work/s":>9}   B rounds')
for n in R:
    m=lambda k:st.median(R[n][k]) if R[n][k] else 0
    print(f'{n:32}{m("p50"):11.2f}{m("p95"):7.2f}{m("p99"):7.2f}   {m("B"):9.0f}{m("A"):9.0f}   {[int(x) for x in R[n]["B"]]}')
