// One bounded SYS-clock context-store prototype. Default-off at its caller.
// Two ordinary 40-bit SDP banks; no added clock, producer stall or live slot.
`default_nettype none
module gpu3d_context_service(
 input wire clk,rst,
 input wire hdr_we,input wire[2:0]hdr_index,input wire[94:0]hdr_data,
 input wire early_we,input wire[2:0]early_index,input wire[78:0]early_data,input wire early_xmaj,
 input wire stage2_xmaj,input wire[9:0]stage2_xlen,input wire[7:0]stage2_ylen,
 input wire item_we,input wire[4:0]item_index,input wire item_side,input wire[16:0]item_data,
 input wire late_we,input wire[2:0]late_index,input wire[67:0]late_data,
 input wire[3:0]phase,input wire take,ep_second,sw,sp_sw,right_ready,
 input wire[1:0]left_index,next_index,av_index,input wire[2:0]header_next,header_current,attr_index,
 output wire[78:0]current_stage1,output wire[94:0]header,
 output wire[106:0]left_primary,right_primary,output wire[49:0]eps,
 output wire[16:0]av_left,av_right
);
 localparam[3:0] IDLE=0,SP0=1,EPS=2,EP=3,EPM=4,EPW=5,FILL=6,ATTR=7,RCP=8,LX=9,OUT=10;
 localparam[2:0] N=0,SP=1,RL=2,LL=3,ER=4,AV=5,H0=1,H1=2,H2=3,RH=4,LH=5,EH=6;
 reg[78:0]s1=0;
 reg hvalid=0;reg[94:0]hbuf=0;reg[2:0]hi=0;reg[1:0]hc=0;
 reg epending=0,estep=0;reg[2:0]ei=0;
 reg[94:0]hq=0;reg[38:0]sq=0;reg[39:0]ll=0;reg[27:0]lh=0;reg[33:0]aq=0;
 reg[2:0]k0=0,k1=0,ri0=0,ri1=0,si=0;
 reg[2:0]hv=0;reg[1:0]lv=0;
 wire[39:0]q0,q1;reg[5:0]wa0,wa1,ra0,ra1;reg[39:0]d0,d1;reg[3:0]we0,we1;
 reg[2:0]nk0,nk1,ni0,ni1;
 wire[49:0]early_eps={s1[50:19],stage2_xlen,stage2_ylen};
 wire[38:0]held_sp={s1[78:52],s1[51],stage2_xmaj,s1[18:9]};
 wire[38:0]new_sp={early_data[78:52],early_data[51],early_xmaj,early_data[18:9]};
 wire hrequest=hdr_we||hvalid;wire[94:0]hd=hdr_we?hdr_data:hbuf;
 wire[2:0]hx=hdr_we?hdr_index:hi;wire[1:0]hp=hdr_we?2'd0:hc;
 wire issue_sp=(epending&&!estep)||(!epending&&early_we);
 wire issue_eps=epending&&estep;
 wire[2:0]ex=epending?ei:early_index;
 wire sp_grant=!late_we&&issue_sp;
 wire eps_grant=!late_we&&!issue_sp&&issue_eps;
 wire hgrant=!late_we&&!eps_grant&&hrequest;
 always @* begin
  we0=0;we1=0;wa0=0;wa1=0;d0=0;d1=0;
  if(late_we)begin
   we0=15;we1=15;wa0=6'd48+6'(late_index);wa1=6'd32+6'(late_index);
   d0=late_data[39:0];d1={12'd0,late_data[67:40]};
  end else if(sp_grant)begin
   we0=15;wa0=6'd32+6'(ex);d0={1'b0,epending?held_sp:new_sp};
  end else if(eps_grant)begin
   we0=15;we1=15;wa0=6'd40+6'(ex);wa1=6'd24+6'(ex);
   d0=early_eps[39:0];d1={30'd0,early_eps[49:40]};
  end else if(item_we)begin
   we0=item_side?4'b1100:4'b0011;wa0={1'b0,item_index};d0={3'd0,item_data,3'd0,item_data};
  end
  if(hgrant)begin
   we1=15;wa1=6'(3*hx+hp);
   case(hp)0:d1=hd[39:0];1:d1=hd[79:40];default:d1={25'd0,hd[94:80]};endcase
  end
`ifndef ALTERA_RESERVED_QIS
  if($test$plusargs("ctx_wrong_address")&&|we0)wa0=wa0^6'd1;
  if($test$plusargs("ctx_drop_write")&&late_we)begin we0=0;we1=0;end
`endif
 end
 always @* begin
  ra0=0;ra1=0;nk0=N;nk1=N;ni0=0;ni1=0;
  case(phase)
   RCP,LX,OUT,IDLE:begin
    if(phase==IDLE&&take)begin
     ra0=6'd32+6'({1'b0,next_index});nk0=SP;ni0={1'b0,next_index};
     ra1=6'(3*header_next);nk1=H0;ni1=header_next;
    end else if(phase==RCP||!right_ready)begin
     ra0=6'd32+6'({1'b1,next_index});nk0=SP;ni0={1'b1,next_index};
    end else begin
     ra0=6'd48+6'({1'b1,next_index});ra1=6'd32+6'({1'b1,next_index});
     nk0=RL;nk1=RH;ni0={1'b1,next_index};ni1={1'b1,next_index};
    end
   end
   SP0:begin
    ra0=6'd40+6'({sp_sw,av_index});ra1=6'd24+6'({sp_sw,av_index});nk0=ER;nk1=EH;ni0={sp_sw,av_index};ni1=ni0;
   end
   EPS:begin
    ra0=6'd48+6'({1'b0,left_index});nk0=LL;ni0={1'b0,left_index};
    ra1=6'(3*header_current+1);nk1=H1;ni1=header_current;
   end
   EP:begin ra1=6'(3*header_current+2);nk1=H2;ni1=header_current;end
   EPM:begin ra1=6'd32+6'({1'b0,left_index});nk1=LH;ni1={1'b0,left_index};end
   EPW:if(!ep_second)begin
    ra0=6'd40+6'({!sw,av_index});ra1=6'd24+6'({!sw,av_index});nk0=ER;nk1=EH;ni0={!sw,av_index};ni1=ni0;
   end else begin ra0=6'({av_index,3'd0});nk0=AV;end
   FILL:begin ra0=6'({av_index,3'd1});nk0=AV;end
   ATTR:begin ra0=6'({av_index,3'(attr_index+3'd2)});nk0=AV;end
   default:;
  endcase
 end
 wire[3:0][9:0]qb0,qb1;
 gpu3d_ram_be4 #(.W(10),.AW(6)) bank0(.clk,.we(we0),.waddr(wa0),.wdata(d0),.raddr(ra0),.rdata(qb0));
 gpu3d_ram_be4 #(.W(10),.AW(6)) bank1(.clk,.we(we1),.waddr(wa1),.wdata(d1),.raddr(ra1),.rdata(qb1));
 assign q0=qb0;assign q1=qb1;
 // Same-cycle consumers see the registered RAM word before its hold latch.
 wire[38:0]sp_now=(k0==SP)?q0[38:0]:sq;
 assign current_stage1=s1;assign header=hq;
 assign left_primary={sp_now,lh,ll};
 assign right_primary={sq,q1[27:0],q0};
 assign eps={q1[9:0],q0};
 assign av_left=aq[16:0];assign av_right=aq[33:17];
 always @(posedge clk)begin
  k0<=nk0;k1<=nk1;ri0<=ni0;ri1<=ni1;
  if(early_we)s1<=early_data;
  if(hdr_we)begin hbuf<=hdr_data;hi<=hdr_index;hc<=0;hvalid<=1;end
  if(hgrant)begin
   hi<=hx;hc<=hp+2'd1;hvalid<=hp!=2'd2;
  end
  if(early_we)begin
   ei<=early_index;epending<=1;estep<=sp_grant;
`ifndef ALTERA_RESERVED_QIS
   if($test$plusargs("ctx_wrong_owner"))ei<=early_index^3'd1;
`endif
  end
  if(epending&&sp_grant)estep<=1;
  if(eps_grant)epending<=0;
  if(k0==SP)begin sq<=q0[38:0];si<=ri0;end
  if(k0==LL)begin ll<=q0;lv[0]<=1;end
  if(k0==AV)aq<={q0[36:20],q0[16:0]};
  if(k1==LH)begin lh<=q1[27:0];lv[1]<=1;end
  case(k1)H0:begin hq[39:0]<=q1;hv[0]<=1;end H1:begin hq[79:40]<=q1;hv[1]<=1;end H2:begin hq[94:80]<=q1[14:0];hv[2]<=1;end default:;endcase
  if(take)begin hv<=0;lv<=0;end
  if(rst)begin hvalid<=0;epending<=0;k0<=0;k1<=0;hv<=0;lv<=0;end
 end
`ifndef ALTERA_RESERVED_QIS
 integer headers=0,coalesce=0,simultaneous=0,earlylate=0,reads=0,ends=0;
 always @(posedge clk)if(!rst)begin
  if(hdr_we)begin headers++;if(hvalid)coalesce++;end
  if(hdr_we&&late_we)simultaneous++;
  if(early_we&&late_we)earlylate++;
  if(take)begin
   reads++;if(k0!=RL||k1!=RH||ri0!={1'b1,next_index}||ri1!={1'b1,next_index}||si!={1'b1,next_index})$fatal(1,"CTX_RIGHT_READ_DATE");
  end
  if(hdr_we&&hvalid&&hi!=hdr_index)$fatal(1,"CTX_HEADER_PENDING_OVERFLOW");
  if(early_we&&epending)$fatal(1,"CTX_EARLY_PENDING_OVERFLOW");
  if(item_we&&(late_we||issue_sp||issue_eps))$fatal(1,"CTX_ITEM_WRITE_CONFLICT");
  if(phase==SP0&&(k0!=SP||ri0!={1'b0,left_index}))$fatal(1,"CTX_LEFT_SP_DATE");
  if(phase==EPS&&(k0!=ER||k1!=EH||ri0!={ep_second?!sw:sw,av_index}))$fatal(1,"CTX_EPS_READ_DATE");
  if(phase==FILL&&(hv!=7||lv!=3))$fatal(1,"CTX_HEADER_LATE_DATE");
 end
 final $display("CONTEXT_COVERAGE headers=%0d coalesced=%0d hdr_final=%0d early_final=%0d takes=%0d",headers,coalesce,simultaneous,earlylate,reads);
`endif
endmodule
`default_nettype wire
