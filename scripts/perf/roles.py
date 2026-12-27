"""Three chats build at once (16, 4 and 1 processes) on 4 cores. Agents, the window, and a quick command must stay fast; builds share evenly."""
import os,re,statistics as st,subprocess,collections
root='/sys/fs/cgroup'+open('/proc/self/cgroup').read().strip().split('::')[1]; L=os.path.dirname(os.path.abspath(__file__))+'/load'
def w(p,v): open(p,'w').write(str(v))
def mk(p,sub=0):
    p=f'{root}/{p}'; os.makedirs(p,exist_ok=True)
    if sub: w(p+'/cgroup.subtree_control','+cpu')
    return p
c=mk('ctl'); w(c+'/cgroup.procs',os.getpid()); w(root+'/cgroup.subtree_control','+cpu')
win=mk('window'); svc=mk('svc',1); flat=mk('svc/flat'); en=mk('svc/engine'); w(en+'/cpu.weight',1000); g=mk('svc/agents',1); w(g+'/cpu.weight',1000); a1,a2=mk('svc/agents/a'),mk('svc/agents/idle'); wk=mk('svc/work',1); w(wk+'/cpu.idle',1)
A,B,C=(mk('svc/work/'+x) for x in 'abc'); out=mk('outside',1); w(out+'/cpu.idle',1); X,Y,Z=(mk('outside/'+x) for x in 'abc'); T=2.2
# T3 Code's layout (agentScope.ts, 2026-12-26): server at the default weight, all agents together at 10, one scope per chat holding the agent AND its builds
srv=mk('t3server'); t3=mk('t3agents',1); w(t3+'/cpu.weight',10); ta,tb,tc,ti=(mk('t3agents/'+x) for x in ('a','b','c','idle'))
def run(cg,*x): return subprocess.Popen(['taskset','-c','14-17',L,*map(str,x)],stdout=subprocess.PIPE,text=True,preexec_fn=lambda:w(cg+'/cgroup.procs',os.getpid()))
R=collections.defaultdict(lambda:collections.defaultdict(list))
def go(n,engine,agent,other,quick,a,b,c_):
    P={'window':run(win,'lat',T),'engine':run(engine,'lat',T),'agent':run(agent,'lat',T),'other':run(other,'lat',T),'quick':run(quick,'spin',T,1)}
    if a: P.update(A=run(a,'spin',T,16),B=run(b,'spin',T,4),C=run(c_,'spin',T,1))
    for k,p in P.items():
        o=p.communicate()[0]; R[n][k].append(float(re.search(r'p95 ([\d.]+)',o)[1]) if 'p95' in o else float(o.split()[0]))
for _ in range(3):
    go('nothing building',en,a1,a2,a1,None,None,None)
    go('today: all in one group',flat,flat,flat,flat,flat,flat,flat)
    go('T3 Code layout',srv,ta,ti,ta,ta,tb,tc)
    go('agents over work, same service',en,a1,a2,a1,A,B,C)
    go('agents over work, own service',en,a1,a2,a1,X,Y,Z)
print('p95 delay in ms; "agent" is in the chat with the 16-process build, "other" in a chat that builds nothing')
print(f'{"":32}{"window":>8}{"engine":>8}{"agent":>8}{"other":>8}{"quick cmd/s":>12} |{"build x16":>10}{"build x4":>9}{"build x1":>9}  total')
for n,o in R.items(): m=lambda k:st.median(o[k]) if o[k] else 0; print(f'{n:32}{m("window"):8.2f}{m("engine"):8.2f}{m("agent"):8.2f}{m("other"):8.2f}{m("quick"):12.0f} |{m("A"):10.0f}{m("B"):9.0f}{m("C"):9.0f}  {m("A")+m("B")+m("C")+m("quick"):.0f}   agent {[round(x,1) for x in o["agent"]]}')
