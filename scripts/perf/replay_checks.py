"""Replay a week of real zeron-check jobs through a memory-aware queue. Peaks and durations are the measured ones."""
import re,heapq,collections,sys
def dur(s): return sum(float(n)*{'ms':.001,'s':1,'min':60,'h':3600,'d':86400}[u] for n,u in re.findall(r'([\d.]+)(ms|min|h|s|d)\b',s))
def size(s): m=re.match(r'([\d.]+)([BKMGT])',s); return float(m[1])*{'B':0,'K':1/1048576,'M':1/1024,'G':1,'T':1024}[m[2]]
J=[];oom=set()
for l in open(sys.argv[1]):
    u=re.search(r'zeron-check-([0-9a-f]+)',l)[1]
    if "result 'oom-kill'" in l: oom.add(u)
    if 'Consumed' in l:
        t=float(l.split()[0]); w=re.search(r'over (.*?) wall',l); m=re.search(r'([\d.]+[BKMGT]) memory peak',l); s=re.search(r'([\d.]+[BKMGT]) memory swap peak',l); w=dur(w[1]) if w else 0
        J.append((t-w,w,(size(m[1]) if m else 0)+(size(s[1]) if s else 0),u))
J.sort(); q=lambda a,p: sorted(a)[min(len(a)-1,int(len(a)*p))] if a else 0
# what really ran at once
ev=sorted([(s,m) for s,w,m,_ in J]+[(s+w,-m) for s,w,m,_ in J]); g=pk=0; over=collections.Counter(); last=ev[0][0]
for t,m in ev:
    for b in (12,16,20): over[b]+= (t-last) if g>b else 0
    last=t; g+=m; pk=max(pk,g)
print(f'{len(J)} jobs. As it happened: worst sum of peaks {pk:.0f} GB; minutes above 12/16/20 GB: '+'/'.join(f'{over[b]/60:.0f}' for b in (12,16,20)))
k=[j for j in J if j[3] in oom]; print(f'memory-killed jobs with stats {len(k)}: their peak GB p10/p50/p90 {q([j[2] for j in k],.1):.1f}/{q([j[2] for j in k],.5):.1f}/{q([j[2] for j in k],.9):.1f}')
def sim(budget,est):
    run=[];used=0;wait=[];waits=[];i=0;now=0;pending=collections.deque()
    pk=0;real=0
    def start(t,j,e):
        nonlocal used,real,pk
        used+=e; real+=j[2]; pk=max(pk,real); heapq.heappush(run,(t+j[1],id(j),j,e)); waits.append((t-j[0],j))
    while i<len(J) or pending:
        tn=J[i][0] if i<len(J) else 1e18; te=run[0][0] if run else 1e18
        if te<=tn:
            t,_,j,e=heapq.heappop(run); used-=e; real-=j[2]
        else: t=tn; pending.append(J[i]); i+=1
        # first come first served, but a small job may pass a big one that doesn't fit yet
        for j in list(pending):
            e=est(j)
            if used+e<=budget or not run: pending.remove(j); start(t,j,e)
    w=[x for x,_ in waits]; d=[x for x in w if x>.5]
    return f'waited {len(d):4} ({100*len(d)/len(w):.1f}%)  >30 s {sum(x>30 for x in w):4}  >2 min {sum(x>120 for x in w):4}  longest {max(w)/60:5.1f} min  total {sum(w)/3600:5.1f} h  worst real sum {pk:.0f} GB'
for b in (12,16,20):
    print(f'budget {b} GB | reserve 8 GB each (today\'s limit): {sim(b,lambda j:8)}')
    print(f'             | reserve its real peak:             {sim(b,lambda j:j[2])}')
    print(f'             | estimate 50% too high + 0.3:       {sim(b,lambda j:min(b,j[2]*1.5+.3))}')
