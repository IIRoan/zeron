"""Chat A grows past what fits; do the engine and chat B stall? 450 MB budget stands in for RAM."""
import os,re,subprocess
root='/sys/fs/cgroup'+open('/proc/self/cgroup').read().strip().split('::')[1]
L=os.path.dirname(os.path.abspath(__file__))+'/load'
def w(p,v): open(p,'w').write(str(v))
def mk(p,**k):
    p=f'{root}/{p}'; os.makedirs(p,exist_ok=True)
    for f,v in k.items(): w(f'{p}/{f.replace("__",".")}',v)
    return p
c=mk('ctl'); w(c+'/cgroup.procs',os.getpid()); w(root+'/cgroup.subtree_control','+memory'); T=5
flat=mk('flat'); M=1<<20; e=mk('engine',memory__low=130*M); mk('chats',memory__low=80*M); w(root+'/chats/cgroup.subtree_control','+memory'); a=mk('chats/a'); b=mk('chats/b',memory__low=80*M)
def run(cg,*x): return subprocess.Popen(['taskset','-c','14-17',L,*map(str,x)],stdout=subprocess.PIPE,text=True,preexec_fn=lambda:w(cg+'/cgroup.procs',os.getpid()))
def maj(cg): return int(re.search(r'pgmajfault (\d+)',open(cg+'/memory.stat').read())[1])
for r in range(2):
    for n,ge,ga,gb in (('fits (no chat A)',flat,None,flat),('today: one group',flat,flat,flat),('per chat, engine + B protected',e,a,b)):
        ps={'engine':run(ge,'lat',T,110),'chat B':run(gb,'lat',T,60)}
        if ga: ps['chat A']=run(ga,'mem',T,520)
        f0=maj(ge); out={k:p.communicate()[0].strip() for k,p in ps.items()}
        print(f'{n:32} engine {out["engine"]:58} B {out["chat B"]:58} A {out.get("chat A","-")}  faults {maj(ge)-f0}')
