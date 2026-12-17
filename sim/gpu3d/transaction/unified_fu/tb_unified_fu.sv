module tb_unified_fu(
 input logic clk,clk_2x,rst,stress,input logic[2:0]fault,
 input logic fe_valid,fe_result_ready,input logic[3:0]fe_job,
 input logic[287:0]fe_raw0,fe_raw1,fe_raw2,input logic[29:0]normal,
 input logic[1:0]texmode,matrix_mode,input logic[4:0]stack_slot,input logic[3:0]matrix_word,
 input logic[31:0]matrix_data,input logic[511:0]matrix_operand,
 input logic vec_rd_en,input logic[3:0]vec_rd_addr,
 input logic be_valid,be_result_ready,input logic[3:0]be_job,input logic[287:0]be_raw0,be_raw1,be_raw2,
 input logic[8:0]vp_x,vp_width,input logic[7:0]vp_y,vp_height,input logic[5:0]wsize,input logic wbuffer,
 input logic ratio_start,ratio_valid,ratio_out_ready,red,tex,input logic[31:0]num,den,outside_word,inside_word,
 input logic[223:0]stress_a,input logic[111:0]stress_b,input logic[2:0]stress_fe_op,stress_be_op,
 input logic stress_clip_advance,input logic[31:0]stress_clip_a,stress_clip_b,
 output logic fe_ready,fe_done,be_ready,be_done,ratio_busy,ratio_ready,ratio_out_valid,output logic[31:0]ratio_out_word,
 output logic[4:0]fe_state,be_state,output logic[3:0]ratio_state,
 output logic[63:0]checked,three_active,stress_checked,phase_E,phase_M,peak_checked
);
 wire crst=rst||stress;
 logic[127:0]fa,ba;logic[63:0]fb,bb;logic fi,bi;
 logic[255:0]fc,bc,facc;logic[191:0]fp,bp,bacc;
 logic[2:0]fo,bo;logic ca;logic[31:0]c_a,c_b;logic[63:0]cp;
 logic[127:0]fraw,unused0;logic[1:0]row_c,row_r;logic[127:0]oprow_c,oprow_r;
 logic ref_fe_ready,ref_fe_done,ref_be_ready,ref_be_done,ref_ratio_busy,ref_ratio_ready,ref_ratio_valid;
 logic[287:0]fr,fr_ref,br,br_ref;logic[127:0]fpay,fpay_ref,bpay,bpay_ref;
 logic[63:0]fdot,fdot_ref,bdot,bdot_ref;logic[31:0]cycles0,cycles1,bcycles0,bcycles1,vec0,vec1,ref_ratio_word;
 logic[4:0]ref_fstate,ref_bstate;logic[2:0]kind0,kind1,bkind0,bkind1;
 logic[2:0]sfo,sbo;
 always_ff @(posedge clk)begin sfo<=stress_fe_op;sbo<=stress_be_op;end
 for(genvar k=0;k<4;k++)begin:g_operand
  assign oprow_c[32*k+:32]=matrix_operand[32*(4*int'(row_c)+k)+:32];
  assign oprow_r[32*k+:32]=matrix_operand[32*(4*int'(row_r)+k)+:32];
 end
 gx_math #(.EXTERNAL_FU(1),.OPERAND_PAGES(1),.BANKED_STACK(1)) frontend(
 .clk,.rst(crst),.valid(fe_valid),.ready(fe_ready),.op(fe_job),.raw0(fe_raw0),.raw1(fe_raw1),.raw2(fe_raw2),.normal,
 .texmode,.matrix_mode,.stack_slot,.matrix_word,.matrix_data,.matrix_operand,.operand_row_data(oprow_c),.operand_row(row_c),
 .vec_rd_en,.vec_rd_addr,.vec_rd_data(vec0),.vp_x,.vp_y,.vp_width,.vp_height,.wsize,.wbuffer,
 .result_valid(fe_done),.result_ready(fe_result_ready),.result_raw(fr),.result_payload(fpay),.result_dot(fdot),.cycles(cycles0),.dbg_state(fe_state),.dbg_kind(kind0),
 .fu_a(fa),.fu_b(fb),.fu_issue(fi),.fu_contribution(fc),.fu_op(fo),.fu_product(fp),.fu_acc(facc));
 gx_math_ref #(.OPERAND_PAGES(1),.BANKED_STACK(1)) frontend_ref(
 .clk,.rst(crst),.valid(fe_valid),.ready(ref_fe_ready),.op(fe_job),.raw0(fe_raw0),.raw1(fe_raw1),.raw2(fe_raw2),.normal,
 .texmode,.matrix_mode,.stack_slot,.matrix_word,.matrix_data,.matrix_operand,.operand_row_data(oprow_r),.operand_row(row_r),
 .vec_rd_en,.vec_rd_addr,.vec_rd_data(vec1),.vp_x,.vp_y,.vp_width,.vp_height,.wsize,.wbuffer,
 .result_valid(ref_fe_done),.result_ready(fe_result_ready),.result_raw(fr_ref),.result_payload(fpay_ref),.result_dot(fdot_ref),.cycles(cycles1),.dbg_state(ref_fstate),.dbg_kind(kind1));
 gx_math #(.EXTERNAL_FU(1),.PRIMITIVE_ONLY(1),.PRIMITIVE_PREP(1),.PRIMITIVE_LANES(3)) primitive_math(
 .clk,.rst(crst),.valid(be_valid),.ready(be_ready),.op(be_job),.raw0(be_raw0),.raw1(be_raw1),.raw2(be_raw2),.normal(30'b0),
 .texmode(2'b0),.matrix_mode(2'b0),.stack_slot(5'b0),.matrix_word(4'b0),.matrix_data(32'b0),.matrix_operand(512'b0),.operand_row_data(128'b0),.operand_row(),
 .vec_rd_en(1'b0),.vec_rd_addr(4'b0),.vec_rd_data(),.vp_x,.vp_y,.vp_width,.vp_height,.wsize,.wbuffer,
 .result_valid(be_done),.result_ready(be_result_ready),.result_raw(br),.result_payload(bpay),.result_dot(bdot),.cycles(bcycles0),.dbg_state(be_state),.dbg_kind(bkind0),
 .fu_a(ba),.fu_b(bb),.fu_issue(bi),.fu_contribution(bc),.fu_op(bo),.fu_product(bp),.fu_acc({64'b0,bacc}));
 gx_math_ref #(.PRIMITIVE_ONLY(1),.PRIMITIVE_PREP(1),.PRIMITIVE_LANES(3)) primitive_ref(
 .clk,.rst(crst),.valid(be_valid),.ready(ref_be_ready),.op(be_job),.raw0(be_raw0),.raw1(be_raw1),.raw2(be_raw2),.normal(30'b0),
 .texmode(2'b0),.matrix_mode(2'b0),.stack_slot(5'b0),.matrix_word(4'b0),.matrix_data(32'b0),.matrix_operand(512'b0),.operand_row_data(128'b0),.operand_row(),
 .vec_rd_en(1'b0),.vec_rd_addr(4'b0),.vec_rd_data(),.vp_x,.vp_y,.vp_width,.vp_height,.wsize,.wbuffer,
 .result_valid(ref_be_done),.result_ready(be_result_ready),.result_raw(br_ref),.result_payload(bpay_ref),.result_dot(bdot_ref),.cycles(bcycles1),.dbg_state(ref_bstate),.dbg_kind(bkind1));
 gx_ratio #(.EXTERNAL_FU(1)) ratio(.clk,.rst(crst),.start(ratio_start),.num,.den,.busy(ratio_busy),.valid(ratio_valid),.outside_word,.inside_word,
 .red,.tex,.ready(ratio_ready),.out_valid(ratio_out_valid),.out_ready(ratio_out_ready),.out_word(ratio_out_word),.fast_path(),.div_start(),.div_num(),.div_den(),.div_busy(1'b0),.div_q(32'b0),
 .fu_advance(ca),.fu_a(c_a),.fu_b(c_b),.fu_product(cp));
 gx_ratio_ref ratio_ref(.clk,.rst(crst),.start(ratio_start),.num,.den,.busy(ref_ratio_busy),.valid(ratio_valid),.outside_word,.inside_word,
 .red,.tex,.ready(ref_ratio_ready),.out_valid(ref_ratio_valid),.out_ready(ratio_out_ready),.out_word(ref_ratio_word),.fast_path(),.div_start(),.div_num(),.div_den(),.div_busy(1'b0),.div_q(32'b0));
 assign ratio_state=ratio.state;
 logic[255:0]scf;logic[191:0]scb;
 for(genvar j=0;j<4;j++)assign scf[64*j+:64]={{16{fp[48*j+47]}},fp[48*j+:48]};
 for(genvar j=0;j<3;j++)assign scb[64*j+:64]={{16{bp[48*j+47]}},bp[48*j+:48]};
 gx_unified_fu service(.clk,.clk_2x,.rst,.fault,
 .fe_a(stress?stress_a[127:0]:fa),.fe_b(stress?stress_b[63:0]:fb),.fe_issue(stress?1'b1:fi),
 .be_a(stress?stress_a[223:128]:ba[95:0]),.be_b(stress?stress_b[111:64]:bb[47:0]),.be_issue(stress?1'b1:bi),
 .fe_contribution(stress?scf:fc),.be_contribution(stress?scb:bc[191:0]),.fe_op(stress?sfo:fo),.be_op(stress?sbo:bo),
 .fe_product(fp),.be_product(bp[143:0]),.fe_acc(facc),.be_acc(bacc),
 .clip_advance(stress?stress_clip_advance:ca),.clip_a(stress?stress_clip_a:c_a),.clip_b(stress?stress_clip_b:c_b),.clip_product(cp));
 assign bp[191:144]=0;
 logic signed[31:0]ra[7];logic signed[15:0]rb[7];logic signed[47:0]rp[7];logic[63:0]racc[7];
 logic[31:0]rca,rcb;logic[63:0]rcp;logic[7:0]warm;integer ledger_count=0;integer ledger_tail=0;
 function automatic[63:0]ref_acc(input[2:0]op,input[63:0]a,input signed[47:0]p);
  case(op)1:ref_acc=a+64'(p);2:ref_acc=a-64'(p);3:ref_acc=0;4:ref_acc=$signed(a)>>>4;default:ref_acc=a;endcase
 endfunction
 initial begin checked=0;three_active=0;stress_checked=0;phase_E=0;phase_M=0;peak_checked=0;warm=0;end
 always @(posedge clk_2x)if(!rst)begin
  if(service.mid)phase_M=phase_M+1;else phase_E=phase_E+1;
  if(!stress&&fi&&bi&&ratio.issue&&ca)ledger_tail=8;else if(ledger_tail>0)ledger_tail=ledger_tail-1;
  if(ledger_count<256&&ledger_tail>0)begin
   $display("UFU_LEDGER mid=%0d owner0=%0d lane0=%0d epoch0=%0d p0=%012x owner4=%0d limb4=%0d slot4=%0d epoch4=%0d p4=%012x pubslot=%0d clip=%016x feacc0=%016x beacc0=%016x",service.mid,service.product_tag[0].owner,service.product_tag[0].lane,service.product_tag[0].epoch,service.pp[0],service.product_tag[4].owner,service.product_tag[4].lane,service.product_tag[4].slot,service.product_tag[4].epoch,service.pp[4],service.clip_publish_slot,cp,facc[63:0],bacc[63:0]);ledger_count=ledger_count+1;
  end
 end
 always @(posedge clk)begin
  if(rst)warm<=0;else if(warm!=255)warm<=warm+1'b1;
  if(!rst&&stress)begin
   for(int j=0;j<7;j++)begin
    ra[j]<=$signed(stress_a[32*j+:32]);rb[j]<=$signed(stress_b[16*j+:16]);rp[j]<=ra[j]*rb[j];
    racc[j]<=j==3&&sfo==4?racc[j]:ref_acc(j<4?sfo:sbo,racc[j],rp[j]);
   end
   if(stress_clip_advance)begin rca<=stress_clip_a;rcb<=stress_clip_b;rcp<=$unsigned(rca)*$unsigned(rcb);end
   if(warm>4)begin
    stress_checked=stress_checked+1;if(stress_clip_advance)peak_checked=peak_checked+1;
    for(int j=0;j<7;j++)begin
     if(j<4)begin
      if(fp[48*j+:48]!==rp[j])$fatal(1,"UFU stress FE product phase");
      if(facc[64*j+:64]!==racc[j])$fatal(1,"UFU stress FE feedback priority");
     end else begin
      if(bp[48*(j-4)+:48]!==rp[j])$fatal(1,"UFU stress BE product phase");
      if(bacc[64*(j-4)+:64]!==racc[j])begin $display("UFU_DIAG warm=%0d check=%0d j=%0d op=%0d got=%016x want=%016x prod=%012x refprod=%012x",warm,stress_checked,j,sbo,bacc[64*(j-4)+:64],racc[j],bp[48*(j-4)+:48],rp[j]);$fatal(1,"UFU stress BE feedback priority");end
     end
    end
    if(cp!==rcp)$fatal(1,"UFU stress full64 clip/parking");
   end
  end
  if(!crst)begin
   checked=checked+1;
   if(fi&&bi&&ratio.issue&&ca)three_active=three_active+1;
   if({fe_ready,fe_done,fe_state,kind0,cycles0,row_c}!={ref_fe_ready,ref_fe_done,ref_fstate,kind1,cycles1,row_r})$fatal(1,"UFU frontend SYS control mismatch");
   if({be_ready,be_done,be_state,bkind0,bcycles0}!={ref_be_ready,ref_be_done,ref_bstate,bkind1,bcycles1})$fatal(1,"UFU primitive SYS control mismatch");
   if(fe_done&&({fr,fpay,fdot}!={fr_ref,fpay_ref,fdot_ref}))$fatal(1,"UFU frontend result mismatch");
   if(be_done&&({br,bpay,bdot}!={br_ref,bpay_ref,bdot_ref}))$fatal(1,"UFU primitive result mismatch");
   if({ratio_busy,ratio_ready,ratio_out_valid,ratio.state}!={ref_ratio_busy,ref_ratio_ready,ref_ratio_valid,ratio_ref.state})$fatal(1,"UFU ratio SYS control mismatch");
   if(ratio_out_valid&&ratio_out_word!==ref_ratio_word)$fatal(1,"UFU ratio output mismatch");
   if(ratio.tag1!=0&&ratio.advance&&cp!==ratio_ref.product)$fatal(1,"UFU ratio full64 consumer mismatch");
   if(vec_rd_en&&vec0!==vec1)$fatal(1,"UFU vector readback mismatch");
   for(int j=0;j<4;j++)begin
    if(frontend.mwe[j]!==frontend_ref.mwe[j]||(frontend.mwe[j]&&({frontend.ma[j],frontend.md[j]}!=={frontend_ref.ma[j],frontend_ref.md[j]})))$fatal(1,"UFU matrix write mismatch");
    if((frontend.v1||frontend.state==frontend.MULCAP)&&frontend.product[j]!==frontend_ref.product[j])$fatal(1,"UFU frontend product consumer mismatch");
    if(frontend.state==frontend.DSAVE&&frontend.acc[j]!==frontend_ref.acc[j])$fatal(1,"UFU frontend feedback mismatch");
    if(j<3)begin
     if((primitive_math.v1||primitive_math.state==primitive_math.MULCAP)&&primitive_math.product[j]!==primitive_ref.product[j])$fatal(1,"UFU primitive product consumer mismatch");
     if(primitive_math.state==primitive_math.DSAVE&&primitive_math.acc[j]!==primitive_ref.acc[j])$fatal(1,"UFU primitive feedback mismatch");
    end
   end
  end
 end
 final $display("UFU_COVER actual_SYS=%0d all3_issues=%0d continuous_SYS=%0d peak9_SYS=%0d E=%0d M=%0d",checked,three_active,stress_checked,peak_checked,phase_E,phase_M,peak_checked);
endmodule
