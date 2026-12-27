"""Prototype: whatever an agent starts that turns out heavy moves to that chat's work group, with everything under it. No wrapper, no cooperation."""
import os,subprocess,sys,time,signal
root='/sys/fs/cgroup'+open('/proc/self/cgroup').read().strip().split('::')[1]; HZ=100
def w(p,v):
    f=os.open(p,os.O_WRONLY)
    try: os.write(f,str(v).encode())
    finally: os.close(f)
def mk(p): p=f'{root}/{p}'; os.makedirs(p,exist_ok=True); return p
def pids(c): return [int(x) for x in open(c+'/cgroup.procs').read().split()]
def stat(p):
    s=open(f'/proc/{p}/stat').read(); r=s[s.rfind(')')+2:].split(); return int(r[1]),sum(map(int,r[11:15])),s[s.find('(')+1:s.rfind(')')]
w(mk('ctl')+'/cgroup.procs',os.getpid()); w(root+'/cgroup.subtree_control','+cpu'); mk('agents'); mk('work'); w(root+'/work/cpu.idle',1); A,W=mk('agents/a'),mk('work/a')
AG='''
import subprocess,time
q=[]
for i in range(60):
    if i==5: heavy=subprocess.Popen(["bash","-c","for i in 1 2 3 4; do (x=0; while [ $x -lt 900000 ]; do x=$((x+1)); done) & done; wait; echo built; exit 7"],stdout=subprocess.PIPE)
    if i==8: subprocess.Popen(["bash","-c","setsid bash -c 'x=0; while [ $x -lt 1500000 ]; do x=$((x+1)); done' & disown"])
    t=time.time(); subprocess.run(["bash","-c","ls / >/dev/null"],check=True); q.append(time.time()-t); time.sleep(.08)
print("heavy said",heavy.communicate()[0].decode().strip(),"exit",heavy.returncode,"| 60 quick commands, slowest %.0f ms"%(1000*max(q)))
'''
agent=subprocess.Popen(['python3','-c',AG],stdout=subprocess.PIPE,text=True,preexec_fn=lambda:w(A+'/cgroup.procs',os.getpid())); last={}; moved=[]; cost=0; ticks=0; seen=set()
while agent.poll() is None:
    time.sleep(.25); t=time.perf_counter(); T={}
    for p in pids(A):
        try: T[p]=stat(p)
        except OSError: pass
    def command(p):   # the agent's own child this process belongs to (or itself, if it was cut loose)
        while T[p][0] in T and T[p][0]!=agent.pid: p=T[p][0]
        return p
    use={}
    for p,(pp,c,n) in T.items():
        if p!=agent.pid: k=command(p); use[k]=use.get(k,0)+c-last.get(p,0 if p in seen else 0)
    last={p:v[1] for p,v in T.items()}; seen|=set(T)
    for k,c in use.items():
        if c/HZ>.25*.5:                      # over half a core since the last look
            for _ in range(5):               # again until none is left: a fork may slip in
                tree=[p for p in T if p!=agent.pid and command(p)==k]
                for p in tree:
                    try: w(W+'/cgroup.procs',p); moved.append((T[p][2],round(time.time()%100,1)))
                    except OSError: pass
                T={}
                for p in pids(A):
                    try: T[p]=stat(p)
                    except OSError: pass
                if not any(p!=agent.pid and command(p)==k for p in T): break
    cost+=time.perf_counter()-t; ticks+=1
print(agent.stdout.read().strip()); print(f'moved {len(moved)} processes; agent still in its group: yes; left behind in agent group: {len(pids(A))}; sweep cost {1000*cost/ticks:.2f} ms per look ({ticks} looks)')
