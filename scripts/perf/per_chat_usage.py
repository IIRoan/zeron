"""Per-origin CPU/RSS+swap over a window, plus PSI totals. Read-only."""
import os,sys,time,collections
W=float(sys.argv[1]) if len(sys.argv)>1 else 30
hz=os.sysconf('SC_CLK_TCK')
def table():
    t={}
    for p in os.listdir('/proc'):
        if not p.isdigit(): continue
        try:
            s=open(f'/proc/{p}/stat').read(); r=s[s.rfind(')')+2:].split()
            t[int(p)]=(int(r[1]),int(r[19]),s[s.find('(')+1:s.rfind(')')],int(r[11])+int(r[12]),int(r[13])+int(r[14]))
        except Exception: pass
    return t
envc={}
def mark(p,st):
    k=(p,st)
    if k not in envc:
        try:
            e=open(f'/proc/{p}/environ','rb').read().split(b'\0'); envc[k]=next((x[13:].decode() for x in e if x.startswith(b'ZERON_ORIGIN=')),None)
        except Exception: envc[k]=None
    return envc[k]
def origin(p,t):
    for _ in range(64):
        if p not in t: return 'other'
        m=mark(p,t[p][1])
        if m: return m
        if 'zeron-engine' in t[p][2]: return 'ENGINE'
        if t[p][2]=='zeron': return f'WINDOW:{p}'
        if t[p][0]<=1: return 'other'
        p=t[p][0]
    return 'other'
def psi(path='/proc/pressure'):
    o={}
    for r in ('cpu','memory','io'):
        try:
            for l in open(f'{path}/{r}' if path=='/proc/pressure' else f'{path}/{r}.pressure'):
                f=l.split(); o[r,f[0]]=int(f[-1].split('=')[1])
        except Exception: pass
    return o
cg='/sys/fs/cgroup/user.slice/user-1000.slice/user@1000.service/app.slice/zeron-host.service'
vm=lambda:{l.split()[0]:int(l.split()[1]) for l in open('/proc/vmstat')}
# keep reaped children CPU visible: sample often
prev=table(); seen=collections.defaultdict(float); p0,c0,v0=psi(),psi(cg),vm(); t0=time.time(); names=collections.defaultdict(lambda:collections.defaultdict(float))
last={ (p,r[1]):r[3] for p,r in prev.items()}
while time.time()-t0<W:
    time.sleep(1); t=table()
    for p,r in t.items():
        k=(p,r[1]); d=r[3]-last.get(k,0 if k not in last else last[k]); last[k]=r[3]
        if d>0:
            o=origin(p,t); seen[o]+=d/hz; names[o][r[2]]+=d/hz
el=time.time()-t0; p1,c1,v1=psi(),psi(cg),vm()
mem=collections.defaultdict(lambda:[0,0,0]); t=table()
for p in t:
    o=origin(p,t)
    try:
        s=open(f'/proc/{p}/status').read()
        g=lambda n:next((int(l.split()[1]) for l in s.splitlines() if l.startswith(n)),0)
        mem[o][0]+=g('VmRSS:'); mem[o][1]+=g('VmSwap:'); mem[o][2]+=1
    except Exception: pass
print(f'window {el:.0f}s, load {open("/proc/loadavg").read().strip()}')
print('PSI system  '+'  '.join(f'{a[0]}.{a[1]}={100*(p1[a]-p0[a])/1e6/el:.1f}%' for a in p1))
print('PSI engine cg '+'  '.join(f'{a[0]}.{a[1]}={100*(c1[a]-c0[a])/1e6/el:.1f}%' for a in c1))
print('vmstat/s  '+'  '.join(f'{k}={(v1[k]-v0[k])/el:.0f}' for k in ('pswpin','pswpout','pgmajfault','workingset_refault_anon','workingset_refault_file')))
print(f'{"origin":48}{"cpu%":>8}{"rssMB":>8}{"swapMB":>8}{"procs":>6}  top')
for o in sorted(set(seen)|{k for k in mem if mem[k][0]+mem[k][1]>200e3},key=lambda o:-seen[o])[:28]:
    top=', '.join(f'{n}:{100*c/el:.0f}' for n,c in sorted(names[o].items(),key=lambda x:-x[1])[:4])
    print(f'{o[:47]:48}{100*seen[o]/el:8.1f}{mem[o][0]/1024:8.0f}{mem[o][1]/1024:8.0f}{mem[o][2]:6}  {top}')
