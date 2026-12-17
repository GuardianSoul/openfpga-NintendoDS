#include "Vtb_unified_fu.h"
#include "verilated.h"
#include <cstdint>
#include <cstdio>
#include <stdexcept>
#include <array>
static uint32_t seed=0x781332a5;
static uint32_t rnd(){seed^=seed<<13;seed^=seed>>17;seed^=seed<<5;return seed;}
static uint32_t ratio_oracle(uint32_t n,uint32_t d,uint32_t iv,uint32_t ov,bool red,bool tex){
 if(red){iv&=~4095U;ov&=~4095U;}uint32_t dv=ov-iv;bool neg=(dv^n)>>31;uint32_t m=neg?-n:n;
 uint64_t p=uint64_t(int64_t(int32_t(dv))*int64_t(int32_t(m)));uint32_t q=d?uint32_t(p/d):~0U;
 uint32_t r=iv+(neg?-q:q);return tex?uint32_t(int32_t(int16_t(r))):r;
}
int main(int argc,char**argv){
 VerilatedContext ctx;ctx.threads(1);ctx.commandArgs(argc,argv);Vtb_unified_fu d{&ctx};uint64_t clocks=0,ratioChecks=0,beJobs=0,feJobs=0;unsigned rin=0,rout=0,rjobs=0;bool active=false;
 std::array<uint32_t,9>iv{},ov{},want{};bool background=true;uint64_t edgeCoverage=0;
 d.rst=1;d.clk=0;d.clk_2x=0;d.stress=0;d.fault=argc>1?unsigned(std::stoul(argv[1])):0;d.fe_valid=d.be_valid=d.ratio_start=d.ratio_valid=0;d.fe_result_ready=d.be_result_ready=d.ratio_out_ready=1;
 d.vp_x=5;d.vp_y=7;d.vp_width=255;d.vp_height=191;d.wsize=16;d.wbuffer=0;
 auto pump=[&](){
  if(d.rst||!background)return;
  d.be_valid=0;d.be_result_ready=(rnd()%5)!=0;
  if(d.be_ready){d.be_valid=1;d.be_job=(beJobs++%3)?2:15;for(int k=0;k<9;k++){d.be_raw0[k]=rnd();d.be_raw1[k]=rnd();d.be_raw2[k]=rnd();}d.be_raw0[3]=uint32_t(beJobs%6?4096:0);}
  d.ratio_start=0;d.ratio_valid=0;d.ratio_out_ready=rjobs%3==0?1:((rnd()%7)>1);
  if(!d.ratio_busy){
   if(active){if(rin!=9||rout!=9)throw std::runtime_error("ratio loss");active=false;}
   const uint32_t edge[]={0,1,4095,4096,0x7fffffff,0x80000000,0xffffffff};
   unsigned job=rjobs++;d.num=job<49?edge[job%7]:job%2?1:rnd();d.den=job<49?edge[job/7]:job%2?4095:rnd();
   if(job==0){d.num=1;d.den=4095;}
   for(unsigned k=0;k<9;k++){iv[k]=rnd();ov[k]=rnd();want[k]=ratio_oracle(d.num,d.den,iv[k],ov[k],k==4,k>=7);}
   rin=rout=0;active=true;d.ratio_start=1;
  }else{
   d.ratio_valid=rin<9&&(rjobs%3==0||rnd()%5);d.outside_word=rin<9?iv[rin]:0;d.inside_word=rin<9?ov[rin]:0;d.red=rin==4;d.tex=rin>=7;
  }
 };
 auto tick=[&](bool resetMid=false){
  d.clk=0;d.clk_2x=0;d.eval();pump();d.eval();
  if(!d.rst&&background){if(d.ratio_valid&&d.ratio_ready)++rin;if(d.ratio_out_valid&&d.ratio_out_ready){if(rout>=9||d.ratio_out_word!=want[rout])throw std::runtime_error("independent ratio oracle");++rout;++ratioChecks;}}
  d.clk=1;d.clk_2x=1;d.eval();d.clk_2x=0;d.eval();
  if(resetMid)d.rst=1;
  d.clk=0;d.clk_2x=1;d.eval();d.clk_2x=0;d.eval();++clocks;
 };
 auto reset=[&](bool mid){
  if(d.stress){d.stress_fe_op=3;d.stress_be_op=3;}
  d.fe_valid=d.be_valid=d.ratio_start=d.ratio_valid=0;
  if(mid)tick(true);else d.rst=1;
  for(int i=0;i<4;i++)tick();d.rst=0;rin=rout=0;active=false;d.ratio_start=d.ratio_valid=d.be_valid=0;
  for(int i=0;i<4;i++)tick();
 };
 auto transact=[&](unsigned op){
  d.fe_job=op;d.fe_valid=1;d.fe_result_ready=0;d.eval();if(!d.fe_ready)throw std::runtime_error("FE not ready");tick();d.fe_valid=0;unsigned wait=0;
  while(!d.fe_done){if(++wait>5000)throw std::runtime_error("FE timeout");tick();}
  for(unsigned i=0,n=rnd()%5;i<n;i++)tick();d.fe_result_ready=1;tick();++feJobs;
 };
 auto init=[&](){for(unsigned mode=0;mode<4;mode++)for(unsigned k=0;k<16;k++){d.matrix_mode=mode;d.matrix_word=k;d.matrix_data=k%5==0?4096:0;transact(3);}};
 try{
  reset(false);init();
  for(unsigned job=0;job<300;job++){
   if(job==80||job==180){reset(job==180);init();printf("UFU_RESET_PASS assertion_phase=%s clock=%llu\n",job==180?"M":"E",(unsigned long long)clocks);}
   d.matrix_mode=job%4;d.stack_slot=(job/4)%32;d.texmode=job%4;d.normal=rnd()&0x3fffffff;
   d.wbuffer=job%2;d.wsize=(job%7)*4;
   for(int k=0;k<9;k++){d.fe_raw0[k]=rnd();d.fe_raw1[k]=rnd();d.fe_raw2[k]=rnd();}
   if(job%3==0){for(int k=0;k<3;k++)d.fe_raw0[k]=uint32_t(int32_t(int16_t(d.fe_raw0[k])));d.fe_raw0[3]=4096;}
   if(job%11==0){transact(4);d.matrix_word=job%16;d.matrix_data=rnd();transact(3);transact(5);}
   if(job%7==0){for(int k=0;k<16;k++)d.matrix_operand[k]=job%14?rnd():uint32_t(k%5==0?4096:0);transact(14);transact(8);}
   if(job%9==0){d.matrix_word=job%16;transact(11);}
   transact(job%13==0?9:job%11==0?13:job%5==0?2:job%3==0?7:job%2?15:0);
  }
  background=false;d.be_valid=d.ratio_start=d.ratio_valid=0;
  // Real FU datapath stress in addition to actual three-client controllers.
  d.stress=1;reset(false);background=false;
  for(unsigned n=0;n<10000;n++){
   if(n==3000||n==6500){reset(n==6500);background=false;printf("UFU_STRESS_RESET phase=%s\n",n==6500?"M":"E");}
   const uint32_t ea[]={0,1,0x7fffffff,0x80000000,0xffffffff,0xffff0000,0x00010000,0x80008000};
   const uint16_t eb[]={0,1,0x7fff,0x8000,0xffff,0x1000,0x8001,0x1234};
   for(int k=0;k<7;k++)d.stress_a[k]=n<512?ea[(n+k)%8]:rnd();
   for(int k=0;k<4;k++)d.stress_b[k]=n<512?uint32_t(eb[(n/8+2*k)%8])|(uint32_t(eb[(n/8+2*k+1)%8])<<16):rnd();
   d.stress_fe_op=n%97<12?3:rnd()%5;d.stress_be_op=n%83<12?3:rnd()%5;
   d.stress_clip_a=n<512?ea[n%8]:rnd();d.stress_clip_b=n<512?ea[(n/8)%8]:rnd();d.stress_clip_advance=(n%31<8)?0:1;if(n<512&&d.stress_clip_advance)edgeCoverage|=uint64_t(1)<<(n%64);
   tick();
  }
  if(!d.three_active)throw std::runtime_error("actual three clients never issued together");
  if(edgeCoverage!=~uint64_t(0))throw std::runtime_error("missing full64 edge pairs");
  d.final();printf("UFU_EDGE_PASS unsigned_clip_pairs=64\n");printf("UFU_PASS SYS=%llu actualChecks=%llu continuousChecks=%llu peak9=%llu all3=%llu FEjobs=%llu BEjobs=%llu ratioChecks=%llu ratioJobs=%u E=%llu M=%llu\n",(unsigned long long)clocks,(unsigned long long)d.checked,(unsigned long long)d.stress_checked,(unsigned long long)d.peak_checked,(unsigned long long)d.three_active,(unsigned long long)feJobs,(unsigned long long)beJobs,(unsigned long long)ratioChecks,rjobs,(unsigned long long)d.phase_E,(unsigned long long)d.phase_M);return 0;
 }catch(const std::exception&e){fprintf(stderr,"FAIL %s SYS=%llu\n",e.what(),(unsigned long long)clocks);d.final();return 2;}
}
