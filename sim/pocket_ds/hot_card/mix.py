"""mix.py: builds c0, own, mut and c1 (build.sh) over 60 random mixes at possible raster rates, with service CPU and ROM cache reads"""
import os,sys,random; sys.argv=['x']; exec(open('sim/pocket_ds/hot_card/sweep.py').read())
random.seed(21); N=60
R=lambda *a: random.choice(a)
mix=[dict(seed=i+1,lines=45,ringat=R(8,11,14),ring=R(0,1538,2000,3000),vw=R(0,1,2),cap=R(0,1),capn=R(3,4,8),post=R(0,0,0,9,14),scat=R(0,1),blk=R(0,1,12,20,40),p0=R(0,32,64),p6=R(0,32)) for i in range(N)]
for tag in (os.environ.get('T') or 'c0 own mut c1').split():
    for ns in (1000,1190):
        for nm,job,x in (('card words',0,{}),('card words + SERV + ROM hits',0,dict(serv=35,card=80)),('save alone',1,{}),('save + SERV',1,dict(serv=35)),('save + ROM hits',1,dict(card=80)),('save + both',1,dict(serv=35,card=80))):
            raw=list(ex.map(lambda a:run(tag,dict(job=job,ns=ns,**a,**x)),mix)); rs=[r[0] for r in raw if r[0]]; e=len(raw)-len(rs)
            k='lost' if job==0 else 'bad'
            print(f'{tag:3} {ns/1000:.2f} us {nm:29} wrong in {sum(r[k]>0 for r in rs):2} of {N}, '+(f'fullest {max(r["max"] for r in rs):.0f}/64' if job==0 else f'least ahead {min(r["least"] for r in rs):.0f}')+
              f'; longest wait {max(r["wait"] for r in rs)} us; cache read longest {max(r["cw"] for r in rs):.0f} clk_bus; bottom late {sum(r["late"] for r in rs):.0f}; capture late {sum(r["clate"] for r in rs):.0f}/{sum(r["clines"] for r in rs):.0f}; no answer {e}'+(' '+raw[[i for i,r in enumerate(raw) if not r[0]][0]][1][-200:] if e else ''),flush=True)
