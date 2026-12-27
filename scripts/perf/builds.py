"""Paired: 3 builds of a small crate on 8 cores (12-19), modes alternating. cap=2 jobs each (today's fixed cap, scaled 4/22 -> 8 cores), fair=quota, free=no limit"""
import os,subprocess,sys,time,shutil,collections,statistics as st,re
root='/sys/fs/cgroup'+open('/proc/self/cgroup').read().strip().split('::')[1]; D=os.path.dirname(os.path.abspath(__file__)); n=int(sys.argv[1])
def w(p,v): open(p,'w').write(str(v))
def mk(p): p=f'{root}/{p}'; os.makedirs(p,exist_ok=True); return p
os.sched_setaffinity(0,range(int(sys.argv[3]),int(sys.argv[3])+4)); w(mk('ctl')+'/cgroup.procs',os.getpid()); w(root+'/cgroup.subtree_control','+cpu +memory'); ag=mk('agents'); w(ag+'/cpu.weight',1000); R=collections.defaultdict(list); k=0
def go(mode):
    global k; k+=1; wk=mk(f'w{k}'); w(wk+'/cgroup.subtree_control','+cpu +memory'); mode!='cap' and w(wk+'/cpu.idle',1); j=lambda p:(lambda:w(p+'/cgroup.procs',os.getpid()))
    e=dict(os.environ,RUSTC_WRAPPER='',CARGO_NET_OFFLINE='true'); T=f'/var/tmp/zbench-{os.getpid()}-{k}-'
    if mode=='cap': e['CARGO_BUILD_JOBS']='1'
    ps=[];t0=time.time(); home=ag if mode!='cap' else mk(f'w{k}/agent')
    for i in range(n):
        c=mk(f'w{k}/{i}')
        if mode=='fair': w(c+'/cpu.max',f'{max(2,-(-4//n))*100000} 100000')
        ps.append(subprocess.Popen(['cargo','build','--offline','--locked','-p','zeron-markdown','--target-dir',T+str(i)],cwd=D+'/../..',env=e,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,preexec_fn=j(c)))
    l=subprocess.Popen([D+'/load','lat','6','60'],stdout=subprocess.PIPE,text=True,preexec_fn=j(home)); rc=[p.wait() for p in ps]; el=time.time()-t0
    R[mode].append((el,int(open(wk+'/memory.peak').read())/2**30,float(re.search(r'p95 ([\d.]+)',l.communicate()[0])[1]),rc))
    for i in range(n): shutil.rmtree(T+str(i),ignore_errors=True)
for m in sys.argv[2].split(','): go(m)
for m,v in R.items(): print(f'{n} builds {m:5}', '  '.join(f'{e:5.1f} s, {p:.1f} GB, agent p95 {a:.1f} ms, exit {set(r)}' for e,p,a,r in v))
