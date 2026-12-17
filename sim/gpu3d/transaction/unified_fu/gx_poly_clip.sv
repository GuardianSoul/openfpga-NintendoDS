// Full six-half-plane polygon clip controller over one read/one write raw288 RAM.
// A registered RAM read is charged. The shared exact ratio service does arithmetic.
module gx_poly_clip #(parameter bit EXTERNAL_FU=0, parameter bit MUT_SEGMENT=0, parameter bit EXTERNAL_DIV=0)(
 input logic clk,rst,input logic start,input logic [3:0] count,
 input logic reuse_two,attribs,input logic [31:0] poly_attr,
 input logic [5:0] source_base,temp_base,
 output logic busy,done,overflow,output logic [3:0] result_count,
 output logic [5:0] result_base,
 output logic [5:0] raddr,input logic [287:0] rq,output logic rq_used,
 output logic we,output logic [5:0] waddr,output logic [287:0] wd,
 output logic div_start,output logic[63:0]div_num,output logic[31:0]div_den,
 output logic fu_advance,output logic[31:0]fu_a,fu_b,input logic[63:0]fu_product,
 input logic div_busy,input logic[31:0]div_q
);
 typedef enum logic [3:0] {IDLE,COPYREAD,COPYCAP,READCUR,CAPCUR,READNEIGH,CAPNEIGH,SEGNUM,SEGDEN,SEGSTART,SEGFEED,SEGWRITE,ADVANCE,HALFEND,FINISH} st_t;
 st_t st;
 logic [2:0] half;
 logic [1:0] component;
 logic negative,flip,cs,att,neighbor_next;
 logic [3:0] nin,nout,index,copy_index;
 logic [5:0] src,tmp;
 logic [31:0] attr;
 logic [287:0] current,neighbor,segment;
 logic [3:0] sent,received;
 logic ratio_start,ratio_busy,ratio_ready,ratio_out;
 logic [31:0] ratio_num,ratio_den,ratio_in0,ratio_in1,ratio_word;
 logic [31:0] n,t,d;
 wire [5:0] inbase=flip?tmp:src,outbase=flip?src:tmp;
 assign component=half<2?2:half<4?1:0;
 assign negative=half[0];
 function automatic logic outside(input logic [287:0] v);
  logic signed[31:0] a,w;
  begin a=$signed(v[32*component+:32]);w=$signed(v[96+:32]);outside=negative?a<-$signed(w):a>w;end
 endfunction
 function automatic [31:0] getword(input logic [287:0] v,input logic [3:0] j);
  begin if(j<7)getword=v[32*int'(j)+:32];else if(j==7)getword={{16{v[239]}},v[224+:16]};else getword={{16{v[255]}},v[240+:16]};end
 endfunction
 function automatic [287:0] filled(input logic [287:0] v);
  logic [287:0] q;
  begin q=v;for(int c=0;c<3;c++)if(negative&&att)q[128+32*c+:32]=(v[128+32*c+:32]&32'hfffff000)|32'hfff;filled=q;end
 endfunction
 assign rq_used=st==COPYCAP||st==CAPCUR||st==CAPNEIGH;
 always_comb begin
  ratio_num=d[31]?-n:n;ratio_den=d[31]?-d:d;
  /* n/t and their difference are registered in separate owner phases. */
  ratio_start=st==SEGSTART;ratio_in0=getword(current,sent);ratio_in1=getword(neighbor,sent);
  raddr=inbase+{2'b0,index};
  if(st==COPYREAD||st==COPYCAP)raddr=inbase+{2'b0,copy_index};
  if(st==READNEIGH||st==CAPNEIGH)raddr=inbase+{2'b0,(neighbor_next?(index+1'b1==nin?4'd0:index+1'b1):(index==0?nin-1'b1:index-1'b1))};
  we=0;waddr=outbase+{2'b0,nout};wd=0;
  if(st==COPYCAP)begin we=!rst;waddr=outbase+{2'b0,copy_index};wd=filled(rq);end
  // Data is selected by ownership/state; classification gates only acceptance.
  if(st==CAPCUR)begin we=!rst&&!outside(rq)&&nout<10;wd=filled(rq);end
  if(st==SEGWRITE)begin
   we=!rst&&nout<10;wd=filled(segment);wd[32*component+:32]=negative?-segment[96+:32]:segment[96+:32];wd[272]=1;
  end
 end
 gx_ratio #(.EXTERNAL_FU(EXTERNAL_FU),.EXTERNAL_DIV(EXTERNAL_DIV)) ratio(.clk,.rst,.start(ratio_start),.num(ratio_num),.den(ratio_den),.busy(ratio_busy),
  .valid(st==SEGFEED&&sent<9),.outside_word(ratio_in0),.inside_word(ratio_in1),
  .red(att&&sent==4),.tex(sent>=7),.ready(ratio_ready),.out_valid(ratio_out),.out_ready(1'b1),.out_word(ratio_word),.fast_path(),
  .fu_advance,.fu_a,.fu_b,.fu_product,.div_start,.div_num,.div_den,.div_busy,.div_q);
 assign busy=st!=IDLE;
 always_ff @(posedge clk)begin
  done<=0;
  if(rst)begin st<=IDLE;done<=0;overflow<=0;result_count<=0;end
  else case(st)
   IDLE:if(start)begin
    src<=source_base;tmp<=temp_base;nin<=count;nout<=reuse_two?2:0;index<=reuse_two?2:0;cs<=reuse_two;att<=attribs;attr<=poly_attr;
    flip<=0;half<=0;copy_index<=0;overflow<=0;st<=count==0?FINISH:reuse_two?COPYREAD:READCUR;
   end
   COPYREAD:st<=COPYCAP;
   COPYCAP:begin copy_index<=copy_index+1'b1;if(copy_index==1)st<=nin<=2?HALFEND:READCUR;else st<=COPYREAD;end
   READCUR:st<=CAPCUR;
   CAPCUR:begin
    current<=rq;
    if(outside(rq))begin
     if(half==0&&!attr[12])begin nin<=0;st<=FINISH;end
     else begin neighbor_next<=0;st<=READNEIGH;end
    end else if(nout>=10)begin overflow<=1;nin<=0;st<=FINISH;end
    else begin nout<=nout+1'b1;st<=ADVANCE;end
   end
   READNEIGH:st<=CAPNEIGH;
   CAPNEIGH:begin neighbor<=rq;
    if(!outside(rq))begin sent<=0;received<=0;segment<=current;st<=SEGNUM;end
    else if(!neighbor_next)begin neighbor_next<=1;st<=READNEIGH;end else st<=ADVANCE;
   end
   SEGNUM:begin
    n<=negative?current[96+:32]+current[32*component+:32]:current[96+:32]-current[32*component+:32];
    t<=negative?neighbor[96+:32]+neighbor[32*component+:32]:neighbor[96+:32]-neighbor[32*component+:32];
    st<=SEGDEN;
   end
   SEGDEN:begin d<=n-t;if(MUT_SEGMENT)n<=t;st<=SEGSTART;end
   SEGSTART:st<=SEGFEED;
   SEGFEED:begin
    if(sent<9&&ratio_ready)sent<=sent+1'b1;
    if(ratio_out)begin
     if(received<7)segment[32*int'(received)+:32]<=ratio_word;
     else if(received==7)segment[224+:16]<=ratio_word[15:0];else segment[240+:16]<=ratio_word[15:0];
     received<=received+1'b1;
    end
    if(received==9&&!ratio_busy)st<=SEGWRITE;
   end
   SEGWRITE:if(nout>=10)begin overflow<=1;nin<=0;st<=FINISH;end else begin nout<=nout+1'b1;if(!neighbor_next)begin neighbor_next<=1;st<=READNEIGH;end else st<=ADVANCE;end
   ADVANCE:begin index<=index+1'b1;st<=index+1'b1==nin?HALFEND:READCUR;end
   HALFEND:begin
    nin<=nout;flip<=!flip;half<=half+1'b1;index<=cs?2:0;nout<=cs?2:0;copy_index<=0;
    if(nout==0||half==5)st<=FINISH;else if(cs)st<=COPYREAD;else st<=READCUR;
   end
   FINISH:begin result_count<=nin;result_base<=flip?tmp:src;done<=1;st<=IDLE;end
   default:st<=IDLE;
  endcase
 end
endmodule
