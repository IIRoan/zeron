"""Nine jobs of 180 MB in 600 MB, agents protected. Usage, in a delegated unit: pause.py kill|swap|pause [seconds]"""
import os,subprocess,sys,time
root='/sys/fs/cgroup'+open('/proc/self/cgroup').read().strip().split('::')[1]; D=os.path.dirname(os.path.abspath(__file__)); M=1<<20; LIMIT=float(sys.argv[2]) if len(sys.argv)>2 else 45
def w(p,v):
    f=os.open(p,os.O_WRONLY)
    try: os.write(f,str(v).encode())
    finally: os.close(f)
def rd(p): return open(p).read()
def mk(p,sub=0):
    p=f'{root}/{p}'; os.makedirs(p,exist_ok=True)
    if sub: w(p+'/cgroup.subtree_control','+cpu +memory')
    return p
w(mk('ctl')+'/cgroup.procs',os.getpid()); w(root+'/cgroup.subtree_control','+cpu +memory')
def some(p): return int(rd(p+'/memory.pressure').split('total=')[1].split()[0])
def scene(name,high,mx,swap,pause):
    W=mk(name,1); w(W+'/cpu.idle',1); w(root+'/ctl/memory.low',90*M); w(W+'/memory.high',high); w(W+'/memory.max',mx); w(W+'/memory.swap.max',swap); jobs=[]; t0=time.time()
    ag=subprocess.Popen(['taskset','-c','14-17',D+'/load','lat','12','60'],stdout=subprocess.PIPE,text=True,preexec_fn=lambda:w(root+'/ctl/cgroup.procs',os.getpid()))
    for i in range(9):
        c=mk(f'{name}/j{i}'); jobs.append([c,subprocess.Popen(['taskset','-c','14-17',D+'/job','180','2'],preexec_fn=lambda:w(c+'/cgroup.procs',os.getpid())),None,0]); time.sleep(.05)
    pauses=0; last=some(W); calm=time.time()
    while any(j[2] is None for j in jobs) and time.time()-t0<LIMIT:
        time.sleep(.05)
        for j in jobs:
            if j[2] is None and j[1].poll() is not None: j[2]=(j[1].returncode,time.time()-t0)
        if not pause: continue
        now=some(W); busy=(now-last)/5e4; last=now; cur=int(rd(W+'/memory.current')); lim=high
        live=[j for j in jobs if j[2] is None and not j[3]]; held=[j for j in jobs if j[2] is None and j[3]]
        if (cur>lim*.9 or busy>.1) and len(live)>1:
            j=live[-1]; w(j[0]+'/cgroup.freeze',1); j[3]=1; pauses+=1; calm=time.time()   # newest yields, oldest finishes
            try: w(j[0]+'/memory.reclaim',f'{int(rd(j[0]+"/memory.current"))}')           # its pages go to swap, once
            except OSError: pass
        elif held and time.time()-calm>.3 and (not live or cur+180*M<lim*.9): j=held[0]; w(j[0]+'/cgroup.freeze',0); j[3]=0; calm=time.time()
    ok=sum(j[2] is not None and j[2][0]==0 for j in jobs); end=max([j[2][1] for j in jobs if j[2]] or [0])
    print(f'{name:28} finished {ok}/9  killed {sum(j[2] is not None and j[2][0]!=0 for j in jobs)}  all done after {end:4.1f} s  pauses {pauses:2}  swapped in {int(rd(W+"/memory.stat").split("pswpin ")[1].split()[0])/256 if "pswpin " in rd(W+"/memory.stat") else 0:.0f} MB   agent {ag.communicate()[0].strip()}'); sys.stdout.flush()
    for j in jobs: j[1].poll() is None and j[1].kill()
{'kill':lambda:scene('today-hard-limits',450*M,600*M,75*M,False),'swap':lambda:scene('no-limits-just-swap',600*M,'max','max',False),'pause':lambda:scene('pause-newest',600*M,'max','max',True)}[sys.argv[1]]()
