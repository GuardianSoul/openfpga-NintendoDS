import io,contextlib,collections as C,sys
src=open('ev.py').read().split("G=[j for")[0]; sys.argv=['ev.py','log','g2dwhy.txt','26']
with contextlib.redirect_stdout(io.StringIO()): exec(src)
F=C.defaultdict(dict)
for j in J: F[j[0]][j[1]]=j
def replay(lim,f_dur=lambda j:j[3]):
    tot=0;wf=C.Counter();mx=0;mf=None
    for f in range(30,230):
        prev=-10**9; D=[f_dur(F[f][l]) if l in F[f] else None for l in range(192)]
        for l in range(192):
            if D[l] is None:
                ns=[D[k] for k in (l-1,l+1) if 0<=k<192 and D[k]]; D[l]=sum(ns)/len(ns)
        l=0
        while l<192:
            own=l*4260; st=max(own+3269,prev+52); e=st+D[l]
            if e-own>mx: mx=e-own; mf=(f,l)
            if e-own>=lim: tot+=1; wf[f]+=1; l+=1   # the next line is not rendered
            prev=e; l+=1
    return tot,len(wf),round(mx),mf
L=11737
print('as built',replay(L),'measured 63 in',len({x[0] for x in late}))
for k in (1,2,3): print('queue +%d line'%k,replay(L+4260*k))
for w in (1.1,1.2,1.3): print('waits x%.1f:'%w,'now',replay(L,lambda j:j[3]+(w-1)*j[5]['stall']),'queue1',replay(L+4260,lambda j:j[3]+(w-1)*j[5]['stall']),'queue2',replay(L+8520,lambda j:j[3]+(w-1)*j[5]['stall']))
for c in (5,10,15,20,30,40): 
    g=lambda j:j[3]-c*max(0,j[5]['stall'])/max(1,j[6][1])
    print('%d fewer blocks a line'%c,replay(L,g),'with stall x1.3',replay(L,lambda j:g(j)+.3*j[5]['stall']))
print('--- persistent again: blocks a line as in the still frames 32-35 of the same run')
ref={l:sum(F[f][l][6][1] for f in (32,33,34,35))/4 for l in range(192)}
def g(j,extra=0): 
    b=j[6][1]; return j[3]-max(0,b-ref[j[1]]-extra)*max(0,j[5]['stall']-j[5]['cap'])/max(1,b)
for w in (1,1.1,1.2,1.3,1.5):
    print('waits x%.1f'%w,'now',replay(L,lambda j:j[3]+(w-1)*j[5]['stall'])[:3],'persistent',replay(L,lambda j:g(j)*1+(w-1)*j[5]['stall']*min(1,ref[j[1]]/max(1,j[6][1])))[:3],'persistent+queue1',replay(L+4260,lambda j:g(j)+(w-1)*j[5]['stall']*min(1,ref[j[1]]/max(1,j[6][1])))[:3])
m=[(sum(F[f][l][6][1] for l in F[f] if l<40)/len([l for l in F[f] if l<40]),f) for f in range(50,230)]
print('blocks/line 0-39 over frames 50-229: min',min(m),'max',max(m))
m=[(sum(F[f][l][6][1] for l in F[f] if l>=70)/len([l for l in F[f] if l>=70]),f) for f in range(50,230)]
print('70-191: min',min(m),'max',max(m)); print('ref lines 0-39 %.1f'%(sum(ref[l] for l in range(40))/40))
