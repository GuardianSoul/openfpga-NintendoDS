// Default-off d011 alternative: five actual signed32x16 lanes at clk_2x.
// Every SYS reserves FE4 + primitive3 + clip two limbs; no utilization arbiter.
module gx_unified_fu(
 input logic clk,clk_2x,rst,
 input logic[127:0] fe_a,input logic[63:0]fe_b,input logic fe_issue,
 input logic[95:0]be_a,input logic[47:0]be_b,input logic be_issue,
 input logic[255:0]fe_contribution,input logic[191:0]be_contribution,
 input logic[2:0]fe_op,be_op,
 output logic[191:0]fe_product,output logic[143:0]be_product,
 output logic[255:0]fe_acc,output logic[191:0]be_acc,
 input logic clip_advance,input logic[31:0]clip_a,clip_b,
 output logic[63:0]clip_product
`ifdef GX_FU_FAULT_TEST
 ,input logic[2:0]fault
`endif
);
`ifndef GX_FU_FAULT_TEST
 wire[2:0]fault=0;
`endif
 typedef struct packed {logic valid;logic[1:0]owner;logic[2:0]lane;logic[7:0]epoch;logic slot;} tag_t;
 logic toggle=0,seen=0,reset_seen=1;
 logic[7:0]epoch=0;
 wire mid=toggle!=seen;
 wire selected_mid=mid^(fault==5);
 wire[7:0]issue_epoch=epoch+8'(reset_seen);
 logic signed[31:0]pa[5];logic signed[15:0]pb[5];logic signed[47:0]pp[5];
 tag_t input_tag[5],product_tag[5];
 logic[95:0]be_hold_a;logic[47:0]be_hold_b;logic be_hold_valid;
 logic[31:0]clip_hold_a,clip_hold_b;logic clip_hold_valid,clip_hold_slot;
 logic[7:0]hold_epoch;
 logic[191:0]fe_return;logic[143:0]be_return;
 logic[255:0]fe_sum_hold;logic[447:0]acc;
 logic[63:0]sum_a[5],sum_b[5],sum_value[5];logic[4:0]sum_sub;
 logic[63:0]fe_selected[4],be_selected[3];
 logic[31:0]clip_correction_a,clip_correction_b;
 logic signed[47:0]clip_low;tag_t clip_low_tag;
 logic clip_seq,clip_ar_slot,clip_ar_valid,clip_publish_slot,clip_publish_valid;
 logic[7:0]clip_ar_epoch,clip_publish_epoch;
 logic[63:0]park_data[2];logic[7:0]park_epoch[2];logic[1:0]park_valid;
 logic signed[63:0]term0,term1,term2,term3,term4;
 logic[63:0]csa0,carry0,csa1,carry1,csa2,carry2;
 wire[1:0]return_slot={1'b0,product_tag[4].slot^(fault==4)};
 assign fe_product=fe_return;assign be_product=be_return;
 assign fe_acc=acc[255:0];assign be_acc=acc[447:256];
 assign clip_product=clip_publish_valid&&park_valid[clip_publish_slot]&&park_epoch[clip_publish_slot]==clip_publish_epoch?park_data[clip_publish_slot]:64'b0;
 function automatic[63:0]feedback(input[2:0]op,input[63:0]oldvalue,result);
  case(op)1,2:feedback=result;3:feedback=0;4:feedback=$signed(oldvalue)>>>4;default:feedback=oldvalue;endcase
 endfunction
 always_comb begin
  // Exact unsigned32x32 from signed32x16 limbs, modulo2^64.
  term0={{16{clip_low[47]}},clip_low};
  term1=$signed({{16{pp[4][47]}},pp[4]})<<<16;
  term2=clip_correction_b[15]?($signed({{32{clip_correction_a[31]}},clip_correction_a})<<<16):64'sd0;
  term3=clip_correction_b[31]?($signed({{32{clip_correction_a[31]}},clip_correction_a})<<<32):64'sd0;
  term4=clip_correction_a[31]&&fault!=2?({32'b0,clip_correction_b}<<32):64'b0;
  csa0=term0^term1^term2;carry0=((term0&term1)|(term0&term2)|(term1&term2))<<1;
  csa1=csa0^carry0^term3;carry1=((csa0&carry0)|(csa0&term3)|(carry0&term3))<<1;
  csa2=csa1^carry1^term4;carry2=((csa1&carry1)|(csa1&term4)|(carry1&term4))<<1;
  for(int j=0;j<5;j++)begin sum_a[j]=0;sum_b[j]=0;sum_sub[j]=0;end
  // Interval E->M serves FE four feedbacks and exact clip reconstruction.
  if(mid)begin
   for(int j=0;j<4;j++)begin sum_a[j]=acc[64*j+:64];sum_b[j]=fe_contribution[64*j+:64];sum_sub[j]=fe_op==2;end
   sum_a[4]=csa2;sum_b[4]=carry2;
  end else begin
   for(int j=0;j<3;j++)begin sum_a[j]=acc[256+64*j+:64];sum_b[j]=be_contribution[64*j+:64];sum_sub[j]=be_op==2;end
  end
  for(int j=0;j<5;j++)sum_value[j]=sum_a[j]+(sum_b[j]^{64{sum_sub[j]}})+64'(sum_sub[j]);
  for(int j=0;j<4;j++)fe_selected[j]=j==3&&fe_op==4?acc[64*j+:64]:feedback(fe_op,acc[64*j+:64],sum_value[j]);
  for(int j=0;j<3;j++)be_selected[j]=feedback(be_op,acc[256+64*j+:64],sum_value[j]);
 end
 always_ff @(posedge clk)begin
  if(rst)begin toggle<=0;reset_seen<=1;be_hold_valid<=0;clip_hold_valid<=0;clip_seq<=0;clip_ar_valid<=0;clip_publish_valid<=0;end
  else begin
   toggle<=!toggle;reset_seen<=0;if(reset_seen)epoch<=epoch+1'b1;
   be_hold_a<=be_a;be_hold_b<=be_b;be_hold_valid<=be_issue;hold_epoch<=issue_epoch;
   clip_hold_a<=clip_a;clip_hold_b<=clip_b;clip_hold_valid<=clip_advance;clip_hold_slot<=clip_seq;
   if(clip_advance)begin
    clip_ar_valid<=1;clip_ar_slot<=clip_seq;clip_ar_epoch<=issue_epoch;clip_seq<=!clip_seq;
    clip_publish_valid<=clip_ar_valid;clip_publish_slot<=clip_ar_slot;clip_publish_epoch<=clip_ar_epoch;
   end
   acc[255:0]<=fe_sum_hold;
   for(int j=0;j<3;j++)acc[256+64*j+:64]<=be_selected[j];
  end
 end
 always_ff @(posedge clk_2x)begin
  if(rst)begin
   seen<=0;park_valid<=0;fe_return<=0;be_return<=0;fe_sum_hold<=0;clip_low_tag<='0;
   for(int j=0;j<5;j++)begin input_tag[j]<='0;product_tag[j]<='0;end
  end else begin
   seen<=toggle;
   for(int j=0;j<5;j++)begin
    pp[j]<=pa[j]*pb[j];product_tag[j]<=input_tag[j];
    if(fault==3)product_tag[j].epoch<=input_tag[j].epoch^8'd1;
   end
   if(!selected_mid)begin
    for(int j=0;j<4;j++)begin
     pa[j]<=$signed(fe_a[32*j+:32]);pb[j]<=$signed(fe_b[16*j+:16]);
     input_tag[j]<={1'(fe_issue),2'd0,3'(j),8'(issue_epoch),1'b0};
     if(product_tag[j].valid)begin
      if(fault==1)be_return[48*(j%3)+:48]<=pp[j];else fe_return[48*j+:48]<=pp[j];
     end
    end
    pa[4]<=$signed(clip_a);pb[4]<=$signed(clip_b[15:0]);
    input_tag[4]<={1'(clip_advance),2'd2,3'd0,8'(issue_epoch),1'(clip_seq)};
    clip_low<=pp[4];clip_low_tag<=product_tag[4];
   end else begin
    for(int j=0;j<3;j++)begin
     pa[j]<=$signed(be_hold_a[32*j+:32]);pb[j]<=$signed(be_hold_b[16*j+:16]);
     input_tag[j]<={1'(be_hold_valid),2'd1,3'(j),8'(hold_epoch),1'b0};
     if(product_tag[j].valid)be_return[48*j+:48]<=pp[j];
    end
    pa[3]<=0;pb[3]<=0;input_tag[3]<='0;
    pa[4]<=$signed(clip_hold_a);pb[4]<=$signed(clip_hold_b[31:16]);
    input_tag[4]<={1'(clip_hold_valid),2'd2,3'd1,8'(hold_epoch),1'(clip_hold_slot)};
    clip_correction_a<=clip_hold_a;clip_correction_b<=clip_hold_b;
    for(int j=0;j<4;j++)fe_sum_hold[64*j+:64]<=fe_selected[j];
    if(product_tag[4].valid)begin
     park_data[return_slot[0]]<=sum_value[4];
     park_epoch[return_slot[0]]<=product_tag[4].epoch;park_valid[return_slot[0]]<=1;
    end
   end
  end
 end
 // synthesis translate_off
 always @(posedge clk_2x)if(!rst)begin
  if(!selected_mid)begin
   for(int j=0;j<4;j++)if(product_tag[j].valid&&({product_tag[j].owner,product_tag[j].lane,product_tag[j].epoch}!={2'd0,3'(j),epoch}))$fatal(1,"UFU owner/epoch FE return");
  end else begin
   for(int j=0;j<3;j++)if(product_tag[j].valid&&({product_tag[j].owner,product_tag[j].lane,product_tag[j].epoch}!={2'd1,3'(j),epoch}))$fatal(1,"UFU owner/epoch primitive return");
   if(product_tag[4].valid&&(!clip_low_tag.valid||clip_low_tag.owner!=2||clip_low_tag.slot!=product_tag[4].slot||clip_low_tag.epoch!=product_tag[4].epoch||product_tag[4].epoch!=epoch))$fatal(1,"UFU clip owner/epoch return");
  end
 end
 // synthesis translate_on
endmodule
