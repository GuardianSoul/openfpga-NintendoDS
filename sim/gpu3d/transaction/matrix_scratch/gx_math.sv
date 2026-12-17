// Actual bounded replacement math, no instruction store or old-engine fallback.
// Matrix API is column-major; raw = {metadata32,texture32,color96,position128}.
module gx_math #(parameter bit MUT_HANDOFF=0, parameter bit PRIMITIVE_ONLY=0, parameter bit SHORT_DOT=1, parameter bit MUT_SHORT=0,
 parameter bit MATRIX_SCRATCH=0, parameter bit OPERAND_PAGES=0, parameter bit BANKED_STACK=0, parameter bit MUT_STACKBANK=0,
 parameter bit PRIMITIVE_PREP=0, parameter integer PRIMITIVE_LANES=4)(
 input logic clk,rst,input logic valid,output logic ready,
 input logic [3:0] op, // 0 vertex+texture+finish,1 finish,2 cull,3 matrixwrite,4 save,5 restore,6 rebuild,7 texture
 input logic [287:0] raw0,raw1,raw2,input logic [29:0] normal,
 input logic [1:0] texmode,matrix_mode,input logic [4:0] stack_slot,
 input logic [3:0] matrix_word,input logic [31:0] matrix_data,
 input logic [511:0] matrix_operand,
 input logic [127:0] operand_row_data, output logic [1:0] operand_row,
 input logic vec_rd_en,input logic [3:0] vec_rd_addr,output logic [31:0] vec_rd_data,
 input logic [8:0] vp_x,vp_width,input logic [7:0] vp_y,vp_height,
 input logic [5:0] wsize,input logic wbuffer,
 output logic result_valid,input logic result_ready,
 output logic [287:0] result_raw,output logic [127:0] result_payload,
 output logic signed [63:0] result_dot,output logic [31:0] cycles,
 output logic [4:0] dbg_state,output logic [2:0] dbg_kind
);
 typedef enum logic [4:0] {IDLE,START,COPY,COPYDRAIN,DINIT,DRUN,DSAVE,CNORM,FPREP,MULXY,MULWAIT,MULCAP,DX,DWX,DY,DWY,DZ,DWZ,PACK,DONE,MCOMMIT,READMAT,READWAIT,LRECIP,WLRECIP} state_t;
 typedef enum logic [2:0] {REBUILD,POSITION,TEXTURE,CROSS0,CROSS1,CDOT,MATPRODUCT,VECTOR} dot_t;
 localparam integer LANES=PRIMITIVE_ONLY?PRIMITIVE_LANES:4;
 state_t state;dot_t kind;
 logic [4:0] ma[4],mbank;
 logic [3:0] mwe;
 logic [31:0] md[4],mq[4],msecond[4];
 logic [9:0] pvwa,pvra;logic [4:0] smwa,smra;
 logic pvwe,smwe;logic [31:0] swdata,pvq,smq;
 logic [31:0] pvbank_q[4];
 wire banked_copy=BANKED_STACK && mode!=0 && mode!=3;
 logic copy_valid;logic [4:0] copy_tag;
 logic [3:0] look_issue;logic [1:0] vec_lane;
 assign vec_rd_data=msecond[vec_lane];
 always_ff @(posedge clk)vec_lane<=vec_rd_addr[1:0];
 genvar bank, stack_lane, serial_lane, empty_lane;
 generate if(!PRIMITIVE_ONLY)begin:g_coefficients
 for(bank=0;bank<4;bank++)begin:g_matrix
  gpu3d_tdp #(.W(32),.AW(5)) mem(.clk,.a_addr(ma[bank]),.a_we(mwe[bank]),.a_d(md[bank]),.a_q(mq[bank]),.b_addr(mbank),.b_q(msecond[bank]));
 end
 if(BANKED_STACK)begin:g_banked_stack
  for(stack_lane=0;stack_lane<4;stack_lane++)begin:g_lane
   gpu3d_ram #(.W(32),.AW(8),.STYLE("M10K")) pvs(.clk,.we(pvwe),
    .waddr({ss,copy_tag[4:2]}),.wdata(mq[stack_lane]),.raddr({ss,cp[4:2]}),.rdata(pvbank_q[stack_lane]));
  end
  assign pvq=0;
 end else begin:g_serial_stack
  gpu3d_ram #(.W(32),.AW(10),.STYLE("M10K")) pvs(.clk,.we(pvwe),.waddr(pvwa),.wdata(swdata),.raddr(pvra),.rdata(pvq));
  for(serial_lane=0;serial_lane<4;serial_lane++)begin:g_zero_stack
   assign pvbank_q[serial_lane]=0;
  end
 end
 gpu3d_ram #(.W(32),.AW(5),.STYLE("M10K")) sms(.clk,.we(smwe),.waddr(smwa),.wdata(swdata),.raddr(smra),.rdata(smq));
 end else begin:g_no_coefficients
  assign pvq=0;assign smq=0;
  for(empty_lane=0;empty_lane<4;empty_lane++)begin:g_zero_stack
   assign pvbank_q[empty_lane]=0;
  end
  for(bank=0;bank<4;bank++)begin:g_zero
   assign mq[bank]=0;assign msecond[bank]=0;
  end
 end endgenerate
 // Integrated-only scratch alternative. Default retains exact register storage.
 genvar scratch_lane;
 generate if(!MATRIX_SCRATCH)begin:g_matrix_temp
  logic[31:0]matrix_temp[4][4];
  for(scratch_lane=0;scratch_lane<4;scratch_lane++)begin:g_lane
   assign matrix_commit_word[scratch_lane]=matrix_temp[scratch_lane][row];
   always_ff @(posedge clk)if(!rst&&state==DSAVE&&kind==MATPRODUCT)
    matrix_temp[scratch_lane][row]<=acc[scratch_lane][43:12];
  end
 end else begin:g_matrix_scratch
  for(scratch_lane=0;scratch_lane<4;scratch_lane++)begin:g_lane
   assign matrix_commit_word[scratch_lane]=msecond[scratch_lane];
  end
 end endgenerate
 // synthesis translate_off
 always @(posedge clk)if(!rst&&MATRIX_SCRATCH&&
  ((state==DSAVE&&kind==MATPRODUCT&&row==3)||(state==MCOMMIT&&opcode==8)))
  if(vec_rd_en)$fatal(1,"MATRIX_SCRATCH lighting port overlap");
 // synthesis translate_on
 logic dirty;
 logic [287:0] source[3];
 logic [29:0] nrm;logic [3:0] opcode;logic [1:0] tm,mode;
 logic [4:0] ss;logic [5:0] cp;
 logic [8:0] vx,vwidth;logic [7:0] vy,vheight;logic [5:0] wsz;logic wb;
 logic [1:0] row;
 logic [511:0] operand;logic [31:0] matrix_commit_word[4];logic [3:0] read_word;
 always_comb begin
  operand_row=row;
  if(state==START||state==IDLE)operand_row=0;
  if((state==MCOMMIT&&opcode==14)||(state==DSAVE&&kind==MATPRODUCT))operand_row=row+1'b1;
 end
 wire cull_kind=kind==CROSS0||kind==CROSS1||kind==CDOT;
 logic [3:0] issue,received;
 logic short_dot;
 wire[1:0] term=short_dot?issue[1:0]:issue[2:1];
 wire[1:0] look_term=short_dot?look_issue[1:0]:look_issue[2:1];
 wire[3:0] dot_issues=cull_kind?4'd2:short_dot?4'd4:4'd8;
 function automatic logic fits16(input logic[31:0] value);
  fits16=value[31:16]=={16{value[15]}};
 endfunction
 wire short_xyz=fits16(source[0][0+:32])&&fits16(source[0][32+:32])&&fits16(source[0][64+:32]);
 wire short_allowed=kind==VECTOR||(kind==POSITION&&(MUT_SHORT||(short_xyz&&fits16(source[0][96+:32]))))||
  (kind==TEXTURE&&(tm!=3||MUT_SHORT||short_xyz));
 logic signed [31:0] ca[4],cb[4],ar[4],corr_a0[4],corr_a1[4];
 logic signed [15:0] br[4];
 logic signed [47:0] product[4];
 logic signed [63:0] acc[4];
 logic v0,v1,hi0,hi1,sub0,sub1;
 logic signed [63:0] contribution[4];
 logic [3:0] correction0,correction1;
 logic [31:0] w24,denxy,xmul,ymul;
 logic [8:0] fx;logic [7:0] fy;logic [23:0] fz;logic [15:0] fw;
 logic ds,db;logic [1:0] qb;logic [63:0] dn;logic [31:0] dd,dq;
 generate if(PRIMITIVE_ONLY&&PRIMITIVE_PREP)begin:g_prep_no_divider
  assign db=0;assign dq=0;
 end else begin:g_exact_divider
  gpu3d_gxdiv #(.SMALL(1),.R4(1),.P2X(0)) divider(.clk,.clk2(1'b0),.rst,.start(ds),.qb,.num(dn),.den(dd),.busy(db),.q(dq));
 end endgenerate
 function automatic logic signed [31:0] pos(input logic [287:0] r,input int i);pos=$signed(r[32*i+:32]);endfunction
 function automatic logic signed [31:0] delta(input int r,input int i);delta=pos(source[r],i)-pos(source[1],i);endfunction
 function automatic [31:0] neg_s11(input logic [10:0] value);
  logic [10:0] negated;
  begin negated=11'd0-value;neg_s11={{21{negated[10]}},negated};end
 endfunction
 function automatic [8:0] color(input logic [31:0] c);
  logic signed [31:0] v;begin v=$signed(c)>>>12;color=v==0?9'b0:{v[4:0],4'hf};end
 endfunction
 logic signed [31:0] zsigned,zvalue;
 logic signed [31:0] norm[3];
 logic [31:0] wn,wback;logic signed [31:0] light_den;logic recip_negative;
 always_comb begin
  look_issue=state==DINIT?0:issue+1'b1;
  mbank=vec_rd_en?{3'd2,vec_rd_addr[3:2]}:{3'd1,row};
  if(MATRIX_SCRATCH&&state==DSAVE&&kind==MATPRODUCT&&row==3)mbank=5'd20;
  if(MATRIX_SCRATCH&&state==MCOMMIT&&opcode==8)mbank={3'd5,2'(row+1'b1)};
  pvra={ss,cp[4:0]};pvwa={ss,copy_tag};
  smra={mode==3,cp[3:0]};smwa={mode==3,copy_tag[3:0]};
  swdata=mq[copy_tag[1:0]];pvwe=0;smwe=0;mwe=0;
  for(int c=0;c<4;c++)begin
   ma[c]={(kind==REBUILD?3'd0:kind==POSITION?3'd4:kind==MATPRODUCT?{1'b0,mode}:kind==VECTOR?3'd2:3'd3),look_term};md[c]=0;
   if(state==IDLE&&valid&&op==3&&matrix_word[1:0]==2'(c))begin ma[c]={1'b0,matrix_mode,matrix_word[3:2]};md[c]=matrix_data;mwe[c]=!rst;end
   if(state==DSAVE&&kind==REBUILD)begin ma[c]={3'd4,row};md[c]=acc[c][43:12];mwe[c]=!rst;end
   if(MATRIX_SCRATCH&&state==DSAVE&&kind==MATPRODUCT)begin
    ma[c]={3'd5,row};md[c]=acc[c][43:12];mwe[c]=!rst;
   end
   if(state==MCOMMIT)begin ma[c]={1'b0,mode,row};md[c]=opcode==14?(OPERAND_PAGES?operand_row_data[32*c+:32]:operand[32*(4*int'(row)+c)+:32]):matrix_commit_word[c];mwe[c]=!rst;end
   if(state==READMAT||state==READWAIT)ma[c]={(mode==0?3'd4:{1'b0,mode}),read_word[3:2]};
   if(state==COPY||state==COPYDRAIN)begin
    if(opcode==4)ma[c]={(mode==0||mode==3?{1'b0,mode}:cp[4]?3'd2:3'd1),cp[3:2]};
    else if(copy_valid&&(banked_copy||copy_tag[1:0]==2'(c)))begin
     ma[c]={(mode==0||mode==3?{1'b0,mode}:copy_tag[4]?3'd2:3'd1),copy_tag[3:2]};
     md[c]=mode==0||mode==3?smq:banked_copy?pvbank_q[MUT_STACKBANK?(c^1):c]:pvq;mwe[c]=!rst;
    end
   end
  end
  if((state==COPY||state==COPYDRAIN)&&copy_valid&&opcode==4&&!rst)begin
   if(mode==0||mode==3)smwe=1;else pvwe=1;
  end
 end
 always_comb begin
  wn=wsz<16?w24<<(6'd16-wsz):w24>>(wsz-6'd16);
  wback=wsz<16?wn>>(6'd16-wsz):wn<<(wsz-6'd16);
  zsigned=source[0][95] ? -$signed(dq) : $signed(dq);
  zvalue=($signed(zsigned)+32'sh3fff)<<<9;
  light_den=32'sd512-32'($signed(acc[2][22:12]));
  ds=0;qb=0;dn=0;dd=denxy;
  if(state==LRECIP)begin ds=1;qb=2;dn=64'd262144;dd=w24;end
  if(state==DX)begin ds=1;dn={32'b0,xmul};end
  if(state==DY)begin ds=1;dn={32'b0,ymul};end
  if(state==DZ)begin
   ds=1;qb=1;dd=w24;
   dn={32'b0,(source[0][95]?-source[0][64+:32]:source[0][64+:32])}<<14;
  end
  for(int c=0;c<4;c++)begin
   contribution[c]=hi1 ? ((64'($signed(product[c]))<<<16)+(correction1[c] ? (64'($signed(corr_a1[c]))<<<16) : 64'sd0)) : 64'($signed(product[c]));
   ca[c]=0;cb[c]=0;
   if(kind==REBUILD)begin ca[c]=$signed(mq[c]);cb[c]=$signed(msecond[term]);end
   if(kind==MATPRODUCT)begin ca[c]=$signed(mq[c]);cb[c]=$signed(OPERAND_PAGES?operand_row_data[32*int'(term)+:32]:operand[32*(4*int'(row)+int'(term))+:32]);end
   if(kind==VECTOR)begin ca[c]=$signed(mq[c]);cb[c]=term==3?0:32'($signed(nrm[10*int'(term)+:10]));end
   if(kind==POSITION)begin ca[c]=$signed(mq[c]);cb[c]=pos(source[0],int'(term));end
   if(kind==TEXTURE)begin
    ca[c]=$signed(mq[c]);
    case(tm)
     1:case(term)
      0:cb[c]={{16{source[0][239]}},source[0][224+:16]};
      1:cb[c]={{16{source[0][255]}},source[0][240+:16]};
      default:cb[c]=1;
     endcase
     2:cb[c]=term==3?0:32'($signed(nrm[10*int'(term)+:10]));
     default:cb[c]=term==3?0:(MUT_HANDOFF?pos(result_raw,int'(term)):pos(source[0],int'(term)));
    endcase
   end
   if(kind==CROSS0)case(c)
    0:begin ca[c]=delta(0,1);cb[c]=delta(2,3);end
    1:begin ca[c]=delta(0,3);cb[c]=delta(2,0);end
    2:begin ca[c]=delta(0,0);cb[c]=delta(2,1);end
    default:;
   endcase
   if(kind==CROSS1)case(c)
    0:begin ca[c]=delta(0,3);cb[c]=delta(2,1);end
    1:begin ca[c]=delta(0,0);cb[c]=delta(2,3);end
    2:begin ca[c]=delta(0,1);cb[c]=delta(2,0);end
    default:;
   endcase
   if(kind==CDOT&&c<3)begin ca[c]=pos(source[1],c==2?3:c);cb[c]=norm[c];end
   if(state==MULXY)begin
    if(c==0)begin ca[c]=$signed((source[0][0+:32]+w24)>>(w24>65535?1:0));cb[c]={23'b0,vwidth};end
    if(c==1)begin ca[c]=$signed((w24-source[0][32+:32])>>(w24>65535?1:0));cb[c]={24'b0,vheight};end
   end
  end
 end
 wire normal_fits=(acc[0][63:31]=={33{acc[0][63]}})&&(acc[1][63:31]=={33{acc[1][63]}})&&(acc[2][63:31]=={33{acc[2][63]}});
 assign dbg_state=state;assign dbg_kind=kind;
 assign ready=state==IDLE;assign result_valid=state==DONE;
 always_ff @(posedge clk)begin
  if(rst)begin state<=IDLE;v0<=0;v1<=0;dirty<=1;short_dot<=0;cycles<=0;copy_valid<=0;end
  else begin
   if(state!=IDLE&&state!=DONE)cycles<=cycles+1'b1;
   v0<=state==DRUN&&issue<dot_issues;v1<=v0;
   hi0<=issue[0]&&!short_dot;hi1<=hi0;sub0<=kind==CROSS1;sub1<=sub0;
   for(int c=0;c<LANES;c++)begin
    ar[c]<=ca[c];br[c]<=issue[0]&&!short_dot&&state!=MULXY?cb[c][31:16]:cb[c][15:0];
    corr_a0[c]<=ca[c];corr_a1[c]<=corr_a0[c];
    correction0[c]<=cb[c][15];correction1[c]<=correction0[c];
    product[c]<=ar[c]*br[c];
    if(v1)begin
     acc[c]<=sub1 ? acc[c]-contribution[c] : acc[c]+contribution[c];
    end
   end
   for(int c=LANES;c<4;c++)begin
    ar[c]<=0;br[c]<=0;product[c]<=0;acc[c]<=0;
    corr_a0[c]<=0;corr_a1[c]<=0;correction0[c]<=0;correction1[c]<=0;
   end
   case(state)
    IDLE:if(valid)begin
     source[0]<=raw0;source[1]<=PRIMITIVE_ONLY&&MUT_HANDOFF?raw2:raw1;source[2]<=PRIMITIVE_ONLY&&MUT_HANDOFF?raw1:raw2;result_raw<=raw0;result_payload<=0;result_dot<=0;
     if(!OPERAND_PAGES&&!PRIMITIVE_ONLY&&(op==8||op==14))operand<=matrix_operand;read_word<=matrix_word;copy_valid<=0;copy_tag<=0;opcode<=PRIMITIVE_ONLY?(op==2?4'd2:PRIMITIVE_PREP&&op==15?4'd15:4'd1):op;tm<=texmode;nrm<=normal;mode<=matrix_mode;ss<=stack_slot;cp<=0;
     vx<=vp_x;vy<=vp_y;vwidth<=vp_width;vheight<=vp_height;wsz<=wsize;wb<=wbuffer;cycles<=1;state<=START;
     if(op==3&&matrix_mode<2)dirty<=1;
    end
    START:if(PRIMITIVE_ONLY&&PRIMITIVE_PREP)begin
     if(opcode==2)begin kind<=CROSS0;state<=DINIT;end else state<=FPREP;
    end else case(opcode)
     0:begin row<=0;kind<=dirty?REBUILD:POSITION;state<=DINIT;end
     1:state<=FPREP;
     2:begin kind<=CROSS0;state<=DINIT;end
     3:state<=DONE;
     4,5:state<=COPY;
     6:begin kind<=REBUILD;row<=0;state<=DINIT;end
     7:begin kind<=TEXTURE;state<=tm==0?DONE:DINIT;end
     9:begin kind<=VECTOR;state<=DINIT;end
     8:begin kind<=MATPRODUCT;row<=0;state<=DINIT;end
     11:if(dirty&&mode==0)begin kind<=REBUILD;row<=0;state<=DINIT;end else state<=READMAT;
     12:begin row<=0;kind<=dirty?REBUILD:POSITION;state<=DINIT;end
     13:begin kind<=VECTOR;state<=DINIT;end
     14:begin row<=0;state<=MCOMMIT;end
     15:begin row<=0;kind<=dirty?REBUILD:POSITION;state<=DINIT;end
     default:state<=DONE;
    endcase
    COPY:begin
     copy_valid<=1;copy_tag<=cp[4:0];cp<=cp+(banked_copy?6'd4:6'd1);
     if(cp==(mode==0||mode==3?15:banked_copy?28:31))state<=COPYDRAIN;
    end
    COPYDRAIN:begin copy_valid<=0;if(opcode==5&&mode!=3)dirty<=1;state<=DONE;end
    DINIT:begin short_dot<=SHORT_DOT&&short_allowed;issue<=0;received<=0;for(int c=0;c<4;c++)if(kind!=CROSS1)acc[c]<=0;state<=DRUN;end
    DRUN:begin
     if(issue<dot_issues)issue<=issue+1'b1;
     if(v1)begin received<=received+1'b1;if(received==(cull_kind?4'd1:short_dot?4'd3:4'd7))state<=DSAVE;end
    end
    DSAVE:if(PRIMITIVE_ONLY&&PRIMITIVE_PREP)case(kind)
     CROSS0:begin kind<=CROSS1;state<=DINIT;end
     CROSS1:state<=CNORM;
     CDOT:begin result_dot<=acc[0]+acc[1]+acc[2];state<=DONE;end
     default:state<=DONE;
    endcase else case(kind)
     REBUILD:begin
      row<=row+1'b1;
      if(row==3)begin dirty<=0;if(opcode==6)state<=DONE;else if(opcode==11)state<=READMAT;else begin kind<=POSITION;state<=DINIT;end end
      else state<=DINIT;
     end
     POSITION:begin
      for(int c=0;c<4;c++)result_raw[32*c+:32]<=acc[c][43:12];
      if(opcode==12)state<=DONE;else if(tm==0)state<=opcode==15?DONE:FPREP;else begin kind<=TEXTURE;state<=DINIT;end
     end
     TEXTURE:begin
      for(int c=0;c<2;c++)result_raw[224+16*c+:16]<=16'(($signed(acc[c])>>>(tm==1?12:tm==2?21:24))+(tm==1 ? 64'sd0 : 64'($signed(source[0][224+16*c+:16]))));
      state<=opcode==7||opcode==15?DONE:FPREP;
     end
     CROSS0:begin kind<=CROSS1;state<=DINIT;end
     CROSS1:state<=CNORM;
     CDOT:begin result_dot<=acc[0]+acc[1]+acc[2];state<=DONE;end
     MATPRODUCT:begin row<=row+1'b1;state<=row==3?MCOMMIT:DINIT;end
     VECTOR:begin
      if(opcode==9)begin
       for(int c=0;c<3;c++)result_raw[32*c+:32]<=neg_s11(acc[c][22:12]);
       recip_negative<=light_den[31];w24<=light_den[31]?-light_den:light_den;
       if(light_den==0)begin result_raw[96+:32]<=0;state<=DONE;end else state<=LRECIP;
      end else begin for(int c=0;c<3;c++)result_raw[32*c+:32]<={16'b0,(acc[c][24:9]|(acc[c][21]?16'hf000:16'h0000))};state<=DONE;end
     end
     default:state<=DONE;
    endcase
    CNORM:if(normal_fits)begin for(int c=0;c<3;c++)norm[c]<=acc[c][31:0];kind<=CDOT;state<=DINIT;end
     else for(int c=0;c<3;c++)acc[c]<=acc[c]>>>4;
    FPREP:begin
     // Use transformed positions while retaining original object record for texture.
     if(opcode==0)begin source[0]<=result_raw;w24<={8'b0,result_raw[96+:24]};end
     else w24<={8'b0,source[0][96+:24]};
     state<=MULXY;
    end
    MULXY:begin denxy<=(w24>>(w24>65535?1:0))<<1;state<=MULWAIT;end
    MULWAIT:state<=MULCAP;
    MULCAP:begin xmul<=product[0][31:0];ymul<=product[1][31:0];fw<=wn[15:0];
     if(PRIMITIVE_ONLY&&PRIMITIVE_PREP&&opcode==15)begin result_payload<={64'b0,product[1][31:0],product[0][31:0]};state<=DONE;end
     else if(w24==0)begin fx<=0;fy<=0;fz<=24'h7ffe00;state<=PACK;end else state<=DX;
    end
    DX:state<=DWX;
    DWX:if(!db)begin fx<=9'(dq+{23'b0,vx});state<=DY;end
    DY:state<=DWY;
    DWY:if(!db)begin fy<=8'(dq+{24'b0,vy});if(wb)begin fz<=wback>32'hffffff ? 24'hffffff:wback[23:0];state<=PACK;end else state<=DZ;end
    DZ:state<=DWZ;
    DWZ:if(!db)begin fz<=zvalue[31]?24'd0:zvalue>32'shffffff ? 24'hffffff:zvalue[23:0];state<=PACK;end
    PACK:begin
     result_raw[96+:32]<=w24;
     result_payload<={12'b0,result_raw[240+:16],result_raw[224+:16],color(result_raw[192+:32]),color(result_raw[160+:32]),color(result_raw[128+:32]),fw,fz,fy,fx};
     state<=DONE;
    end
    MCOMMIT:begin row<=row+1'b1;if(row==3)begin if(mode<2)dirty<=1;state<=DONE;end end
    READMAT:state<=READWAIT;
    READWAIT:begin result_payload[31:0]<=mq[read_word[1:0]];state<=DONE;end
    LRECIP:state<=WLRECIP;
    WLRECIP:if(!db)begin result_raw[96+:32]<=recip_negative?-dq:dq;state<=DONE;end
    DONE:if(result_ready)state<=IDLE;
    default:state<=IDLE;
   endcase
  end
 end
endmodule
