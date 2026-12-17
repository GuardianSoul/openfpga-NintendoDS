"""Prepare actual d011 three-client FU alternative; no builds/runs in this script."""
from pathlib import Path
import subprocess,json,hashlib
R=Path(__file__).resolve().parents[3];D=R/'sim/gpu3d/transaction/unified_fu';O=R/'build/gxburst-dma/unified-fu-224';B=R/'build/gxburst-dma/matrix-scratch-220/before'
def main():
 D.mkdir(exist_ok=True);O.mkdir(exist_ok=False)
 for name in ['gx_math','gx_ratio','gx_poly_clip','gx_transaction_eng','gpu3d_geom_transaction']:
  t=(B/'sim/gpu3d/transaction'/(name+'.sv')).read_text()
  if name=='gx_math':
   t=t.replace('parameter bit OPERAND_PAGES=0,','parameter bit EXTERNAL_FU=0, parameter bit OPERAND_PAGES=0,')
   t=t.replace('output logic [4:0] dbg_state,', '''output logic[127:0]fu_a,output logic[63:0]fu_b,output logic fu_issue,
 output logic[255:0]fu_contribution,output logic[2:0]fu_op,
 input logic[191:0]fu_product,input logic[255:0]fu_acc,
 output logic [4:0] dbg_state,''')
   marker=' wire normal_fits='
   code=''' genvar fu_lane;
 always_comb begin
  fu_a=0;fu_b=0;fu_contribution=0;
  fu_issue=(state==DRUN&&issue<dot_issues)||state==MULXY;
  fu_op=v1?(sub1?3'd2:3'd1):3'd0;
  if(state==DINIT&&kind!=CROSS1)fu_op=3;
  if(state==CNORM&&!normal_fits)fu_op=4;
  for(int j=0;j<LANES;j++)begin
   fu_a[32*j+:32]=ca[j];fu_b[16*j+:16]=issue[0]&&!short_dot&&state!=MULXY?cb[j][31:16]:cb[j][15:0];
   fu_contribution[64*j+:64]=contribution[j];
  end
 end
 generate if(EXTERNAL_FU)begin:g_external_fu
  for(fu_lane=0;fu_lane<4;fu_lane++)begin:g_lane
   assign product[fu_lane]=fu_lane<LANES?fu_product[48*fu_lane+:48]:48'b0;
   assign acc[fu_lane]=fu_lane<LANES?fu_acc[64*fu_lane+:64]:64'b0;
   assign ar[fu_lane]=0;assign br[fu_lane]=0;
  end
 end else begin:g_local_fu
  always_ff @(posedge clk)if(!rst)begin
   for(int j=0;j<LANES;j++)begin
    ar[j]<=ca[j];br[j]<=issue[0]&&!short_dot&&state!=MULXY?cb[j][31:16]:cb[j][15:0];product[j]<=ar[j]*br[j];
    if(v1)acc[j]<=sub1?acc[j]-contribution[j]:acc[j]+contribution[j];
    if(state==DINIT&&kind!=CROSS1)acc[j]<=0;
    if(j<3&&state==CNORM&&!normal_fits)acc[j]<=acc[j]>>>4;
   end
   for(int j=LANES;j<4;j++)begin ar[j]<=0;br[j]<=0;product[j]<=0;acc[j]<=0;end
  end
 end endgenerate
'''
   assert t.count(marker)==1;t=t.replace(marker,code+marker)
   t=t.replace("    ar[c]<=ca[c];br[c]<=issue[0]&&!short_dot&&state!=MULXY?cb[c][31:16]:cb[c][15:0];\n",'')
   t=t.replace('    product[c]<=ar[c]*br[c];\n','').replace('    if(v1)begin\n     acc[c]<=sub1 ? acc[c]-contribution[c] : acc[c]+contribution[c];\n    end\n','')
   t=t.replace('    ar[c]<=0;br[c]<=0;product[c]<=0;acc[c]<=0;\n','')
   t=t.replace('for(int c=0;c<4;c++)if(kind!=CROSS1)acc[c]<=0;','')
   t=t.replace('else for(int c=0;c<3;c++)acc[c]<=acc[c]>>>4;','else begin end')
  elif name=='gx_ratio':
   t=t.replace('parameter bit MUT=0,','parameter bit EXTERNAL_FU=0, parameter bit MUT=0,')
   t=t.replace(' input logic div_busy,input logic[31:0]div_q',' output logic fu_advance,output logic[31:0]fu_a,fu_b,input logic[63:0]fu_product,\n input logic div_busy,input logic[31:0]div_q')
   t=t.replace(' logic [63:0] product;',''' logic [63:0] product;
 assign fu_advance=advance;assign fu_a=ma;assign fu_b=mb;
 generate if(EXTERNAL_FU)begin:g_external_fu
  assign product=fu_product;assign ar=0;assign br=0;
 end else begin:g_local_fu
  always_ff @(posedge clk)if(!rst&&advance)begin ar<=ma;br<=mb;product<=$unsigned(ar)*$unsigned(br);end
 end endgenerate''')
   t=t.replace('    ar<=ma;br<=mb;product<=$unsigned(ar)*$unsigned(br);\n','')
  elif name=='gx_poly_clip':
   t=t.replace('parameter bit MUT_SEGMENT=0,','parameter bit EXTERNAL_FU=0, parameter bit MUT_SEGMENT=0,')
   t=t.replace(' input logic div_busy,input logic[31:0]div_q',' output logic fu_advance,output logic[31:0]fu_a,fu_b,input logic[63:0]fu_product,\n input logic div_busy,input logic[31:0]div_q')
   t=t.replace('gx_ratio #(.EXTERNAL_DIV(EXTERNAL_DIV))','gx_ratio #(.EXTERNAL_FU(EXTERNAL_FU),.EXTERNAL_DIV(EXTERNAL_DIV))').replace('  .div_start,.div_num,.div_den,.div_busy,.div_q);','  .fu_advance,.fu_a,.fu_b,.fu_product,.div_start,.div_num,.div_den,.div_busy,.div_q);')
  elif name=='gx_transaction_eng':
   t=t.replace('parameter bit OPERAND_PAGES=0,','parameter bit UNIFIED_FU=0, parameter bit OPERAND_PAGES=0,')
   marker=' logic[7:0] command;'
   wires=''' logic[127:0]fu_fe_a,fu_be_a;logic[63:0]fu_fe_b,fu_be_b;logic fu_fe_issue,fu_be_issue,fu_clip_advance;
 logic[255:0]fu_fe_contribution,fu_be_contribution,fu_fe_acc;logic[191:0]fu_fe_product,fu_be_product,fu_be_acc;
 logic[2:0]fu_fe_op,fu_be_op;logic[31:0]fu_clip_a,fu_clip_b;logic[63:0]fu_clip_product;
 generate if(UNIFIED_FU)begin:g_unified_fu
 gx_unified_fu service(.clk,.clk_2x,.rst,.fe_a(fu_fe_a),.fe_b(fu_fe_b),.fe_issue(fu_fe_issue),
  .be_a(fu_be_a[95:0]),.be_b(fu_be_b[47:0]),.be_issue(fu_be_issue),
  .fe_contribution(fu_fe_contribution),.be_contribution(fu_be_contribution[191:0]),.fe_op(fu_fe_op),.be_op(fu_be_op),
  .fe_product(fu_fe_product),.be_product(fu_be_product[143:0]),.fe_acc(fu_fe_acc),.be_acc(fu_be_acc),
  .clip_advance(fu_clip_advance),.clip_a(fu_clip_a),.clip_b(fu_clip_b),.clip_product(fu_clip_product));
 assign fu_be_product[191:144]=0;
 end else begin:g_independent_fu
 assign fu_fe_product=0;assign fu_be_product=0;assign fu_fe_acc=0;assign fu_be_acc=0;assign fu_clip_product=0;
 end endgenerate
'''
   assert t.count(marker)==1;t=t.replace(marker,wires+marker)
   t=t.replace('gx_math #(.PRIMITIVE_ONLY(1)', 'gx_math #(.EXTERNAL_FU(UNIFIED_FU),.PRIMITIVE_ONLY(1)').replace('gx_math #(.OPERAND_PAGES(OPERAND_PAGES)', 'gx_math #(.EXTERNAL_FU(UNIFIED_FU),.OPERAND_PAGES(OPERAND_PAGES)')
   t=t.replace('.wsize(poly_wsize),.wbuffer(p_flush[1]),.result_valid', '.fu_a(fu_be_a),.fu_b(fu_be_b),.fu_issue(fu_be_issue),.fu_contribution(fu_be_contribution),.fu_op(fu_be_op),.fu_product(fu_be_product),.fu_acc({64\'b0,fu_be_acc}),\n  .wsize(poly_wsize),.wbuffer(p_flush[1]),.result_valid')
   t=t.replace('.result_valid(math_done)', '.fu_a(fu_fe_a),.fu_b(fu_fe_b),.fu_issue(fu_fe_issue),.fu_contribution(fu_fe_contribution),.fu_op(fu_fe_op),.fu_product(fu_fe_product),.fu_acc(fu_fe_acc),.result_valid(math_done)')
   t=t.replace('gx_poly_clip #(', 'gx_poly_clip #(.EXTERNAL_FU(UNIFIED_FU),')
   t=t.replace('.raddr(clip_ra),', '.fu_advance(fu_clip_advance),.fu_a(fu_clip_a),.fu_b(fu_clip_b),.fu_product(fu_clip_product),.raddr(clip_ra),')
  elif name=='gpu3d_geom_transaction':
   t=t.replace('parameter bit TX_OPERAND_PAGES =','parameter bit TX_UNIFIED_FU=0,\n    parameter bit TX_OPERAND_PAGES =').replace('.OPERAND_PAGES(TX_OPERAND_PAGES)', '.UNIFIED_FU(TX_UNIFIED_FU),.OPERAND_PAGES(TX_OPERAND_PAGES)')
  (D/(name+'.sv')).write_text(t)
 # Immutable original closure, explicit references only.
 for rel in json.loads((R/'build/gxburst-dma/matrix-scratch-220/sources.json').read_text()):
  p=O/'control'/rel;p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes((B/rel).read_bytes())
 print(O)
if __name__=='__main__':main()
