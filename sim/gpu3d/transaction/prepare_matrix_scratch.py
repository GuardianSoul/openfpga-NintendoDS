"""Freeze exact d011/2693 integrated lighting exclusion before scratch storage edits."""
from pathlib import Path
import subprocess,json,hashlib,struct
R=Path(__file__).resolve().parents[3];O=R/'build/gxburst-dma/matrix-scratch-220'
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def main():
 assert not O.exists();O.mkdir(parents=True)
 paths=[x['path'] for x in json.loads((R/'build/gxburst-dma/frontend-prefetch-source-01/manifest.json').read_text())['sources']]
 for rel in paths:
  data=subprocess.check_output(['git','show','d011f5c01:'+rel],cwd=R);assert data==subprocess.check_output(['git','show','403ffffcb:'+rel],cwd=R)
  p=O/'before'/rel;p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes(data)
  p=O/'candidate'/rel;p.parent.mkdir(parents=True,exist_ok=True);p.write_bytes(data)
 for name,new in [('gx_math','gx_math_before'),('gx_transaction_eng','gx_eng_before'),('gpu3d_geom_transaction','gx_geom_before')]:
  text=(O/'before/sim/gpu3d/transaction'/(name+'.sv')).read_text().replace('module '+name+' #(','module '+new+' #(')
  if name=='gx_transaction_eng':text=text.replace('gx_math #(','gx_math_before #(')
  if name=='gpu3d_geom_transaction':text=text.replace('gx_transaction_eng #(','gx_eng_before #(')
  (O/(new+'.sv')).write_text(text)
 top=(R/'sim/gpu3d/transaction/tb_operand_pages.sv').read_text();top=top[:top.index(' assign read_boundary=')]
 top=top.replace('module tb_operand_pages #','module tb_matrix_scratch #').replace('input logic clk,rst,tick,vblank,po_ready,we,','input logic clk,rst,tick,vblank,po_ready,we, input logic[2:0]fault,').replace('output logic[1:0]read_boundary','output logic[2:0]read_boundary').replace('gpu3d_geom_d56 #','gx_geom_before #')
 top=top.replace('.TX_PREFETCH(PREFETCH)) control(','.TX_PREFETCH(PREFETCH),.TX_OPERAND_PAGES(1)) control(')
 top+='''
 wire lastsave=candidate.u_eng.math.state==candidate.u_eng.math.DSAVE&&candidate.u_eng.math.kind==candidate.u_eng.math.MATPRODUCT&&candidate.u_eng.math.row==3;
 wire commit=candidate.u_eng.math.state==candidate.u_eng.math.MCOMMIT&&candidate.u_eng.math.opcode==8;
 wire lease=lastsave||commit;
 assign read_boundary=lastsave?3'd1:commit?3'd2+{1'b0,candidate.u_eng.math.row}:
  candidate.u_eng.light_busy&&candidate.u_eng.texture_param[31:30]==2?3'd6:0;
 longint clocks,leases,commits,lasts,lights,tex2,mode2,coeff,records,reads;
 initial begin clocks=0;leases=0;commits=0;lasts=0;lights=0;tex2=0;mode2=0;coeff=0;records=0;reads=0;end
 always @(posedge clk)begin
  clocks=clocks+1;
  if(!rst)begin
   if(lease)begin
    leases=leases+1;
    $display("SCRATCH_LEASE clock=%0d last=%0d commit=%0d row=%0d mode=%0d light=%0d vec=%0d",clocks,lastsave,commit,candidate.u_eng.math.row,candidate.u_eng.math.mode,candidate.u_eng.light_busy,candidate.u_eng.math.vec_rd_en);
    if(candidate.u_eng.light_busy||candidate.u_eng.math.vec_rd_en)$fatal(1,"SCRATCH actual lighting port overlap");
   end
   if(lastsave)lasts=lasts+1;if(commit)commits=commits+1;
   if(candidate.u_eng.light_busy)begin lights=lights+1;if(candidate.u_eng.texture_param[31:30]==2)tex2=tex2+1;end
   if(candidate.u_eng.state==candidate.u_eng.MATDONE&&candidate.u_eng.matrix_mode==2&&candidate.u_eng.math_mode==1&&candidate.u_eng.command!=8'h1b)mode2=mode2+1;
   if(control.u_eng.state!==candidate.u_eng.state||control.u_eng.pstate!==candidate.u_eng.pstate||control.u_eng.math.state!==candidate.u_eng.math.state)$fatal(1,"SCRATCH engine/math cycle state differs");
   if({control.u_eng.math_valid,control.u_eng.math_ready,control.u_eng.math_done}!=={candidate.u_eng.math_valid,candidate.u_eng.math_ready,candidate.u_eng.math_done})$fatal(1,"SCRATCH math handshake differs");
   for(int lane=0;lane<4;lane++)begin
    if(control.u_eng.math.mwe[lane])begin
     coeff=coeff+1;
     if(!candidate.u_eng.math.mwe[lane]||control.u_eng.math.ma[lane]!==candidate.u_eng.math.ma[lane]||control.u_eng.math.md[lane]!==candidate.u_eng.math.md[lane])$fatal(1,"SCRATCH live coefficient write differs");
    end
    if(candidate.u_eng.math.mwe[lane]&&candidate.u_eng.math.ma[lane]<20&&!control.u_eng.math.mwe[lane])$fatal(1,"SCRATCH premature live write");
    if(control.u_eng.math.state==control.u_eng.math.DRUN&&control.u_eng.math.issue<control.u_eng.math.dot_issues&&control.u_eng.math.kind==control.u_eng.math.MATPRODUCT&&control.u_eng.math.cb[lane]!==candidate.u_eng.math.cb[lane])$fatal(1,"SCRATCH product input differs");
   end
   if(control.u_eng.light_busy!==candidate.u_eng.light_busy||control.u_eng.light_cw!==candidate.u_eng.light_cw||(control.u_eng.light_cw&&control.u_eng.light_cwd!==candidate.u_eng.light_cwd))$fatal(1,"SCRATCH lighting differs");
   if(control.u_eng.math_done&&({control.u_eng.math_result,control.u_eng.math_payload}!=={candidate.u_eng.math_result,candidate.u_eng.math_payload}))$fatal(1,"SCRATCH math result differs");
   if(control.u_eng.pool_we!==candidate.u_eng.pool_we||(control.u_eng.pool_we&&({control.u_eng.pool_wa,control.u_eng.pool_wd}!=={candidate.u_eng.pool_wa,candidate.u_eng.pool_wd})))$fatal(1,"SCRATCH pool write differs");
   if({control.po_wv,control.po_wk,control.po_wd}!=={candidate.po_wv,candidate.po_wk,candidate.po_wd})$fatal(1,"SCRATCH word trace differs");
   if(control.so_we!==candidate.so_we||(control.so_we&&({control.so_pos,control.so_idx}!=={candidate.so_pos,candidate.so_idx})))$fatal(1,"SCRATCH sort trace differs");
  end
 end
 final $display("SCRATCH_COVER leases=%0d last=%0d commits=%0d lights=%0d tex2=%0d mode2=%0d coeff=%0d",leases,lasts,commits,lights,tex2,mode2,coeff);
endmodule
'''
 (O/'tb_matrix_scratch.sv').write_text(top)
 # One actual input-binding fault, used before changing any storage.
 p=O/'candidate/sim/gpu3d/transaction/gx_transaction_eng.sv';t=p.read_text();assert t.count('.vec_rd_en(light_busy)')==1;t=t.replace('.vec_rd_en(light_busy)','.vec_rd_en(light_busy || (tb_matrix_scratch.fault==1 && math.state==math.MCOMMIT && math.opcode==8))');p.write_text(t)
 cpp=(R/'sim/gpu3d/transaction/operand_pages_pair.cpp').read_text().replace('Vtb_operand_pages','Vtb_matrix_scratch').replace('d{&ctx};','d{&ctx};d.fault=0;').replace('if(argc>2){for(int phase=1;phase<=3;phase++)','if(argc>2&&std::string(argv[2])=="reset"){for(int phase=1;phase<=6;phase++)').replace('OPERAND_RESET_PASS','SCRATCH_RESET_PASS')
 cpp=cpp.replace('d.rst=1;for(int i=0;i<8;i++)tick();','if(argc>2&&std::string(argv[2])!="reset")d.fault=unsigned(std::stoul(argv[2]));\n  d.rst=1;for(int i=0;i<8;i++)tick();')
 # Read every completed matrix product, not merely the final identity after a frame.
 cpp=cpp.replace('size_t at=8;','unsigned matrixWords=0;size_t at=8;').replace('cmd(c,v);}', 'cmd(c,v);if(c>=0x18&&c<=0x1c){unsigned need=c==0x18?16:c==0x19?12:c==0x1a?9:3;if(++matrixWords==need){matrixWords=0;idle();for(unsigned k=0;k<16;k++)read(0x640+4*k);for(unsigned k=0;k<9;k++)read(0x680+4*k);}}}')
 (O/'matrix_pair.cpp').write_text(cpp)
 b=bytearray(b'NDSGX001')
 def c(op,v=0):b.extend(b'C'+bytes([op])+struct.pack('<I',v&0xffffffff))
 c(0x29,0x001f10cf);c(0x40);c(0x2a,2<<30);c(0x21,0x1ff|(0x100<<10)|(0x20<<20));c(0x10,2)
 for i in range(16):c(0x18,4096 if i%5==0 else i*19-77)
 c(0x2a,0);c(0x41)
 b.extend((R/'build/gxburst-dma/operand-pages-pin-01/operand-sensitive.bin').read_bytes()[8:]);(O/'matrix-sensitive.bin').write_bytes(b)
 for n in ['mode3.bin','fences.bin','finite-mixed.bin']:(O/n).write_bytes((R/'build/gxburst-dma/operand-pages-pin-01'/n).read_bytes())
 (O/'sources.json').write_text(json.dumps(paths,indent=2)+'\n')
 (O/'before-storage-FROZEN.json').write_text(json.dumps({'source':'d011f5c01=403ffffcb sources exact before reversible observation/rename hooks','files':{str(p.relative_to(O)):sha(p) for p in O.rglob('*') if p.is_file()}},indent=2)+'\n')
 print(O)
if __name__=='__main__':main()
