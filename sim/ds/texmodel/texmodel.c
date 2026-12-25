// texmodel TRACE SL  then sets of  tKiB tWAYS tBLK  pKiB pWAYS pBLK  NF LAT SVC16 SVC32 HASH AHEAD ...
// Texture and palette waits a frame on a whole-frame +textrace of the 3D unit, for ranking designs (docs/results/raster-texture-20261222).
// The first set is the traced version itself: its own waits (SL clocks from request to use) are taken out of the trace's clocks.
// For the others a request goes out AHEAD clocks before its word is used, the pipeline stops as a whole on a missing word, and both
// caches share one bus (SVC clocks a block of 16 / 32 bytes, first word LAT clocks after the grant, NF blocks in flight a cache).
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
typedef unsigned u; typedef struct {char k;u a;long b,e;} R; static R*q; static long nq; static long fs[64]; static char*fl; static int nf;
typedef struct { int sets,W,sb,B; u tag[1<<14][4]; char v[1<<14][4],use[1<<14][4]; long rdy[1<<14][4]; long f[64]; long m; } C; static C c[2]; static int SL,SLK; static long*st;
static void run(int*p,int inv,double*S,double*mt,double*mp,double*wm){ int NF=p[6],LAT=p[7],H=p[10]; u lf=0xACE1; memset(c,0,sizeof c); for(int i=0;i<2;i++){ c[i].B=p[3*i+2]; c[i].W=p[3*i+1]; c[i].sets=p[3*i]*1024/c[i].B/c[i].W; while((1<<c[i].sb)<c[i].B)c[i].sb++; }
 int cnt=0; *S=*mt=*mp=0; *wm=0;
 for(int fr=0;fr<nf;fr++){ long acc=0,all=0,j=fs[fr],bus=0; for(int i=0;i<2;i++){ c[i].m=0; memset(c[i].f,0,sizeof c[i].f); memset(c[i].rdy,0,sizeof c[i].rdy);} 
  for(long i=fs[fr];i<fs[fr+1];i++){ if(q[i].k=='W'){ memset(c[0].v,0,sizeof c[0].v); memset(c[1].v,0,sizeof c[1].v); st[i]=0; if(inv)q[i].e=i>fs[fr]?q[i-1].e:0; continue; }
   C*x=&c[q[i].k=='P']; long e,t; if(inv){ e=q[i].b-acc; while(j<i&&q[j].e+SL<=e){ acc+=st[j]; e=q[i].b-acc; j++; } if(i>fs[fr]&&e<q[i-1].e) e=q[i-1].e; q[i].e=e; t=q[i].b; } else { e=q[i].e; while(j<i&&q[j].e+SLK<=e) acc+=st[j++]; t=e+acc; }
   u y=q[i].a>>x->sb; u s=H?(y^(y/x->sets)^(y/x->sets/x->sets))%x->sets:y%x->sets; int w; long r; for(w=0;w<x->W;w++) if(x->v[s][w]&&x->tag[s][w]==y) break;
   if(w<x->W){ r=x->rdy[s][w]; x->use[s][w]=1; int al=1; for(int k=0;k<x->W;k++) al&=x->use[s][k]; if(al){memset(x->use[s],0,4);x->use[s][w]=1;} }
   else { lf=(lf>>1)^((-(lf&1))&0xB400u); w=-1; for(int k=0;k<x->W;k++) if(!x->v[s][k]){w=k;break;} if(w<0) for(int k=0;k<x->W;k++) if(!x->use[s][k]){w=k;break;} if(w<0) w=lf%x->W;
    x->v[s][w]=1; x->use[s][w]=0; x->tag[s][w]=y; long go=t+1; if(x->f[x->m%NF]>go) go=x->f[x->m%NF]; long g=go>bus?go:bus; bus=g+(x->B==16?p[8]:p[9]); r=g+LAT; x->f[x->m%NF]=r; x->rdy[s][w]=r; x->m++; }
   long want=e+(inv?SL:SLK)+all; st[i]=r>want?r-want:0; all+=st[i]; }
  if(!fl[fr]) continue; cnt++; *S+=all; *mt+=c[0].m; *mp+=c[1].m; if(all>*wm)*wm=all; } *S/=cnt; *mt/=cnt; *mp/=cnt; }
int main(int a,char**v){ FILE*f=fopen(v[1],"r"); SL=atoi(v[2]); q=malloc(sizeof(R)*4000000); fl=calloc(64,1); char l[64]; int on=-1; long tr[64]={0};
 while(fgets(l,64,f)){ if(l[0]=='F'){ on++; fs[on]=nq; continue;} if(on<0) continue; q[nq].k=l[0]; if(l[0]!='W') sscanf(l+2,"%x %ld",&q[nq].a,&q[nq].b); else q[nq].b=0; if(l[0]=='T')tr[on]++; nq++; } nf=on+1; fs[nf]=nq; st=calloc(nq+1,8);
 long mx=0; for(int i=0;i<nf;i++) if(tr[i]>mx) mx=tr[i]; for(int i=0;i<nf;i++) fl[i]=tr[i]>mx*0.95; 
 for(int k=3,n=0;k+11<a;k+=12,n++){ int p[12]; for(int i=0;i<12;i++) p[i]=atoi(v[k+i]); SLK=p[11]; double S,mt,mp,wm; run(p,n==0,&S,&mt,&mp,&wm);
  printf("%s%s tex %3d KiB %dw %2dB pal %2d KiB %dw %2dB h%d ahead %d svc %d/%d: stall %4.0fK (worst frame %4.0fK) misses %5.1fK / %4.1fK\n",n?"":"*",strstr(v[1],"3040")?"v3040":"v1880",p[0],p[1],p[2],p[3],p[4],p[5],p[10],p[11],p[8],p[9],S/1e3,wm/1e3,mt/1e3,mp/1e3); } }
