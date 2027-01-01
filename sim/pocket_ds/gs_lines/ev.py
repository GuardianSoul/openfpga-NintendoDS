# ev.py LOG G2DWHY FROMFRAME: dropped 2D lines a frame, the press before each, the job's clocks and what it waited for
import sys,re,collections as C
log,why,F0=sys.argv[1],sys.argv[2],int(sys.argv[3])
N='stall cap cpu dma cap_bus tex own_a video wchain ringw ringr rom own_d objtail bgtail objfills objrestart'.split()
keys=[];late=[];l3=C.Counter();vf=0
K={0x10:'RIGHT',0x20:'LEFT',1:'A',2:'B',0:'-'}
for l in open(log,errors='replace'):
    if m:=re.match(r'KEYS frame (\d+): (\w+)',l):
        if int(m[2],16): keys.append((int(m[1]),K.get(int(m[2],16),m[2])))
    elif m:=re.match(r'LATE 2D frame (\d+) vcount (\d+) job line (\d+) engines busy bg (.) obj (.)',l): late.append(tuple(map(int,m.groups())))
    elif m:=re.match(r'LATE 3D (\w+) frame (\d+)',l): l3[m[1]]+=1
print('presses',keys); print('2D lines dropped',len(late),'3D late',dict(l3))
for f,n in sorted(C.Counter(x[0] for x in late).items()):
    b=[k for k in keys if k[0]<=f]; print('  frame',f,'dropped',n,'lines',[x[1] for x in late if x[0]==f][:30],'after',(b[-1][1],f-b[-1][0]) if b else None)
fr=0;hb={};J=[];B=[0]*7
for l in open(why):
    p=l.strip().split(',')
    try:
        if p[0]=='HB':
            if p[2]=='0': fr+=1
            hb[int(p[2])]=int(p[1])
        elif p[0]=='G2DB': B=[int(x) for x in p[1:]]
        elif p[0]=='G2DJ' and int(p[2])<192:
            v=[int(x) for x in p[1:]]; J.append((fr,v[1],v[2],v[4],v[0]-hb.get(v[1],v[0]),dict(zip(N,v[6:])),B))
    except (ValueError,IndexError): pass
G=[j for j in J if j[0]>=F0]; print('jobs',len(G),'frames',F0,'to',fr,'late marks',sum(j[2] for j in G))
if not G: sys.exit()
print('latest ends (after own line start; dropped from 11737):',sorted(((j[4],j[1],j[0],j[3]) for j in G),reverse=True)[:8])
for a,b in ((0,23),(24,69),(70,191)):
    g=[j for j in G if a<=j[1]<=b]; n=len(g); bl=sum(j[6][1] for j in g); q=sum(j[6][2] for j in g)
    print(f'lines {a}-{b}: clocks mean {sum(j[3] for j in g)/n:.0f} worst {max(j[3] for j in g)}, blocks a line {bl/n:.1f} worst {max(j[6][1] for j in g)}, clocks a queued block {sum(j[6][3] for j in g)/max(q,1):.1f}, stalls:',{k:round(sum(j[5][k] for j in g)/n) for k in N[:13] if sum(j[5][k] for j in g)/n>=5})
pf=C.defaultdict(list)
for j in G: pf[j[0]].append(j)
w=sorted(((max(j[4] for j in v),f,max(j[3] for j in v)) for f,v in pf.items()),reverse=True)[:12]; print('frames closest to a drop (latest end, frame, longest job):',w)
if any(j[2] for j in G): print('late jobs:'); [print('  ',j[:5],{k:v for k,v in j[5].items() if v>99},'blocks',j[6]) for j in G if j[2]][:40]
