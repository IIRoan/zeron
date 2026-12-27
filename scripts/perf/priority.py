"""Which priority should work have? Three builds of ten processes and one single-threaded check in `work`, an agent beside them in the
same service, a window and optionally other programs outside it. Run: systemd-run --user --scope -p Delegate=yes python3 priority.py <first core> <outside spinners> <rounds> <layouts>"""
import collections,os,re,statistics as st,subprocess,sys,time
root='/sys/fs/cgroup'+open('/proc/self/cgroup').read().strip().split('::')[1]; D=os.path.dirname(os.path.abspath(__file__)); L=os.environ.get('LOAD',D+'/load')
first,outside,rounds=map(int,sys.argv[1:4]); N=6; os.sched_setaffinity(0,range(first,first+N)); R=collections.defaultdict(list); S=8
def w(p,v): open(p,'w').write(str(v))
def mk(p):
    p=f'{root}/{p}'; os.makedirs(p,exist_ok=True); return p
w(mk('ctl')+'/cgroup.procs',os.getpid()); w(root+'/cgroup.subtree_control','+cpu')
# name: work's cpu.idle, work's weight, weight of engine and agents, weight of the service
LAY={'today':None,'idle':(1,0,1000,100),'w100':(0,100,10000,100),'w10':(0,10,10000,100),'w1':(0,1,10000,100),'w100x10':(0,100,1000,100),'idle-svc':(1,0,1000,10000),'capped':(1,0,1000,100)}
k=0
def go(name):
    global k; k+=1; lay=LAY[name]; svc=mk(f'svc{k}'); w(svc+'/cgroup.subtree_control','+cpu'); run=[]
    def start(g,*a,**kw): run.append(subprocess.Popen([L,*map(str,a)],stdout=subprocess.PIPE,text=True,preexec_fn=lambda:w(g+'/cgroup.procs',os.getpid()))); return run[-1]
    if lay: ag=mk(f'svc{k}/agents'); wk=mk(f'svc{k}/work'); w(wk+'/cgroup.subtree_control','+cpu'); w(ag+'/cpu.weight',lay[2]); w(svc+'/cpu.weight',lay[3]); w(wk+'/cpu.idle',1) if lay[0] else w(wk+'/cpu.weight',lay[1]); jobs=[mk(f'svc{k}/work/{i}') for i in range(4)]; [w(j+'/cpu.max',f'{int((N-1)/3*1e5)} 100000') for j in jobs[:3] if name=='capped']
    else: ag=mk(f'svc{k}/one'); jobs=[ag]*4
    use=lambda g: int(re.search(r'usage_usec (\d+)',open(g+'/cpu.stat').read())[1])/1e6
    for i in range(3): start(jobs[i],'spin',S+2,10)
    single=start(jobs[3],'spin',S+2,1)
    if outside: start(mk(f'out{k}'),'spin',S+2,outside)
    win=start(mk(f'win{k}'),'lat',S,20); agent=start(ag,'lat',S,20); t=lambda p: sum(map(int,open(f'/proc/{p}/stat').read().rsplit(')',1)[1].split()[11:13]))/100
    kid=int(subprocess.run(['pgrep','-P',str(single.pid)],text=True,capture_output=True).stdout.split()[0]); time.sleep(1); a=use(svc),t(kid); time.sleep(S-2); b=use(svc),t(kid)
    p=lambda x: float(re.search(r'p95 ([\d.]+)',x.communicate()[0])[1]); R[name].append((p(agent),p(win),(b[1]-a[1])/(S-2),(b[0]-a[0])/(S-2))); [x.wait() for x in run]
for r in range(rounds):
    order=sys.argv[4].split(','); [go(m) for m in (order if r%2==0 else order[::-1])]
print(f'{outside} outside programs, {rounds} rounds, {N} cores, medians. load {os.getloadavg()[0]:.0f}'); print('%-9s %14s %14s %20s %16s'%('layout','agent p95 ms','window p95 ms','single check cores','all work cores'))
for m,v in R.items(): print('%-9s %14.1f %14.1f %20.2f %16.2f'%(m,*[st.median(x[i] for x in v) for i in range(4)]))
