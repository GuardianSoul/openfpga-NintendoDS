// Experimental replacement service. No old geometry engine or microcode.
// One registered product pipeline, one exact divider, three tagged contexts.
module gx_ratio #(parameter bit EXTERNAL_FU=0, parameter bit MUT=0, parameter bit EXTERNAL_DIV=0, parameter bit MUT_RETIRE=0)(
 input logic clk,rst,
 input logic start,input logic [31:0] num,den,
 output logic busy,
 input logic valid,input logic [31:0] outside_word,inside_word,
 input logic red,tex,output logic ready,
 output logic out_valid,input logic out_ready,output logic [31:0] out_word,
 output logic fast_path,
 output logic div_start,output logic[63:0]div_num,output logic[31:0]div_den,
 output logic fu_advance,output logic[31:0]fu_a,fu_b,input logic[63:0]fu_product,
 input logic div_busy,input logic[31:0]div_q
);
 typedef enum logic [3:0] {IDLE,CLASSIFY,FACT_START,FACT_WAIT,RUN,FALL_MUL,FALL_DIV,FALL_WAIT,DRAIN} state_t;
 state_t state;
 logic [31:0] n,d,f,fall_a,fall_b;
 logic ds,db; logic [63:0] dn; logic [31:0] dq;
 assign div_start=ds;assign div_num=dn;assign div_den=d;
 generate if(EXTERNAL_DIV)begin:g_external_div
  assign db=div_busy;assign dq=div_q;
 end else begin:g_local_div
 gpu3d_gxdiv #(.SMALL(1),.R4(1),.P2X(0)) u_div(
 .clk,.clk2(1'b0),.rst,.start(ds),.qb(2'd2),.num(dn),.den(d),.busy(db),.q(dq));
 end endgenerate
 typedef struct packed {
  logic [31:0] base,mag,est;
  logic [32:0] numerator;
  logic neg,tx;
 } context_t;
 context_t ctx[3];
 logic [63:0] fall_full;
 logic [1:0] slot,prev_slot;
 logic [3:0] count,done;
 logic [1:0] phase;
 logic [31:0] ma,mb,ar,br;
 logic [63:0] product;
 assign fu_advance=advance;assign fu_a=ma;assign fu_b=mb;
 generate if(EXTERNAL_FU)begin:g_external_fu
  assign product=fu_product;assign ar=0;assign br=0;
 end else begin:g_local_fu
  always_ff @(posedge clk)if(!rst&&advance)begin ar<=ma;br<=mb;product<=$unsigned(ar)*$unsigned(br);end
 end endgenerate
 logic [1:0] tag0,tag1,ix0,ix1;
 // tag 1: exact numerator, 2: estimated quotient product, 3: correction product.
 logic advance,issue;
 logic [1:0] itag,iix;
 wire [31:0] iv=red?outside_word&32'hfffff000:outside_word;
 wire [31:0] ov=red?inside_word&32'hfffff000:inside_word;
 wire [31:0] dv=ov-iv;
 wire sg=(dv[31]^n[31]);
 wire [31:0] ab=dv[31]?-dv:dv;
 // The estimate is at most one low: 0 <= N-q0*d < 2*d < 2^33.
 // Low 33 bits therefore retain the exact remainder, even for d >= 2^31.
 // Two owned retirement stages cut context selection/residual, correction,
 // and sign/base addition into separate clocks. All stages share advance.
 logic rv,qv;
 logic [32:0] retire_rem;
 logic [31:0] retire_est,retire_den,retire_base;
 logic retire_neg,retire_tx;
 logic [31:0] corrected_q,corrected_base;
 logic corrected_neg,corrected_tx;
 wire correction=retire_rem >= {1'b0,retire_den};
 wire [31:0] quotient=retire_est+32'(!MUT && correction);
 wire [31:0] result=corrected_base+(corrected_neg?-corrected_q:corrected_q);
 wire [31:0] fall_result=ctx[0].base+(ctx[0].neg?-dq:dq);
 always_comb begin
  ds=0;dn=0;ma=0;mb=0;itag=0;iix=slot;issue=0;
  // Stall every pipeline stage together when the output is held or an input
  // phase lacks its attribute. This preserves all tags and record leases.
  advance=(!out_valid||out_ready);
  ready=state==RUN && count<9 && (fast_path?phase==0:1'b1) && (!out_valid||out_ready);
  if(state==RUN && fast_path && phase==0 && count<9 && !valid) advance=0;
  case(state)
   FACT_START: begin ds=1;dn={n,32'b0};end
   RUN: if(fast_path) begin
    case(phase)
     0: if(count<9) begin ma=ab;mb=n;itag=1;issue=1;end
     1: if(count<9) begin ma=ctx[slot].mag;mb=f;itag=2;issue=1;end
     2: if(count>0) begin ma=ctx[prev_slot].est;mb=d;itag=3;iix=prev_slot;issue=1;end
     default:;
    endcase
   end else if(valid&&ready) begin ma=dv;mb=sg?-n:n;itag=1;iix=0;issue=1;end
   FALL_DIV: begin ds=1;dn=fall_full;end
   default:;
  endcase
 end
 always_ff @(posedge clk) begin
  if(rst) begin state<=IDLE;busy<=0;out_valid<=0;tag0<=0;tag1<=0;count<=0;done<=0;phase<=0;slot<=0;prev_slot<=0;fast_path<=0;rv<=0;qv<=0;end
  else begin
   if(out_valid&&out_ready) out_valid<=0;
   if(advance) begin
    tag0<=issue?itag:0;ix0<=iix;tag1<=tag0;ix1<=ix0;
    if(tag1==1) begin
     if(fast_path) ctx[ix1].numerator<=product[32:0];
     else fall_full<=product-(fall_a[31]?{fall_b,32'b0}:64'b0)-(fall_b[31]?{fall_a,32'b0}:64'b0);
    end
    if(tag1==2) ctx[ix1].est<=product[63:32];
    rv<=tag1==3;
    qv<=rv;
    if(tag1==3) begin
     retire_rem<=ctx[ix1].numerator-product[32:0];
     retire_est<=ctx[ix1].est;retire_den<=d;retire_base<=ctx[ix1].base;
     retire_neg<=ctx[ix1].neg;retire_tx<=ctx[ix1].tx;
    end
    if(rv) begin
     corrected_q<=quotient ^ (MUT_RETIRE ? 32'd1 : 32'd0);corrected_base<=retire_base;
     corrected_neg<=retire_neg;corrected_tx<=retire_tx;
    end
    if(qv) begin
     out_word<=corrected_tx?{{16{result[15]}},result[15:0]}:result;
     out_valid<=1;done<=done+1'b1;
    end
   end
   case(state)
    IDLE: if(start) begin
     n<=num;d<=den;busy<=1;
     count<=0;done<=0;phase<=0;slot<=0;prev_slot<=0;
     state<=CLASSIFY;
    end
    CLASSIFY:begin
     fast_path<=!n[31]&&n<d&&d!=0;
     state<=!n[31]&&n<d&&d!=0?FACT_START:RUN;
    end
    FACT_START: state<=FACT_WAIT;
    FACT_WAIT: if(!db) begin f<=dq;state<=RUN;end
    RUN: if(advance) begin
     if(fast_path) begin
      if(phase==0&&count<9) begin ctx[slot].base<=iv;ctx[slot].mag<=ab;ctx[slot].neg<=dv[31];ctx[slot].tx<=tex;end
      if(phase==2) begin
       prev_slot<=slot;slot<=slot==2?0:slot+1'b1;count<=count+1'b1;
       if(count==9) state<=DRAIN;
      end
      phase<=phase==2?0:phase+1'b1;
     end else if(valid&&ready) begin
      ctx[0].base<=iv;ctx[0].neg<=sg;ctx[0].tx<=tex;
      // Preserve wrapped signed product, including negative MIN operands.
      fall_a<=dv;fall_b<=sg?-n:n;
      state<=FALL_MUL;
     end
    end
    FALL_MUL: if(tag1==1) state<=FALL_DIV;
    FALL_DIV: state<=FALL_WAIT;
    FALL_WAIT: if(!db&&(!out_valid||out_ready)) begin
     out_word<=ctx[0].tx?{{16{fall_result[15]}},fall_result[15:0]}:fall_result;
     out_valid<=1;count<=count+1'b1;
     if(count==8) state<=DRAIN;else state<=RUN;
    end
    DRAIN: if((fast_path?done==9:count==9)&&!out_valid&&!rv&&!qv) begin busy<=0;state<=IDLE;end
    default:state<=IDLE;
   endcase
  end
 end
endmodule
