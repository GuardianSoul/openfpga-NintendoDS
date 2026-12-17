"""Generate default-off scratch alternative from frozen d011, after exclusion PASS."""
from pathlib import Path
import json,hashlib
R=Path(__file__).resolve().parents[3];O=R/'build/gxburst-dma/matrix-scratch-220';D=R/'sim/gpu3d/transaction/matrix_scratch'
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def main():
 rows=json.loads((O/'exclusion-results.json').read_text());assert len(rows)==5 and all(x['accepted'] for x in rows)
 assert 'SCRATCH actual lighting port overlap' in (O/'exclusion-overlap.log').read_text()
 assert all('SCRATCH_RESET_PASS owned_boundary='+str(i) in (O/'exclusion-normal.log').read_text() for i in range(1,7))
 D.mkdir(exist_ok=False)
 for name in ['gx_math','gx_transaction_eng','gpu3d_geom_transaction']:
  t=(O/'before/sim/gpu3d/transaction'/(name+'.sv')).read_text()
  if name=='gx_math':
   t=t.replace('parameter bit OPERAND_PAGES=0,','parameter bit MATRIX_SCRATCH=0, parameter bit OPERAND_PAGES=0,')
   t=t.replace('logic [31:0] matrix_temp[4][4];','logic [31:0] matrix_commit_word[4];')
   marker=' logic dirty;'
   storage=''' // Integrated-only scratch alternative. Default retains exact register storage.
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
'''
   assert t.count(marker)==1;t=t.replace(marker,storage+marker)
   t=t.replace('mbank=vec_rd_en?{3\'d2,vec_rd_addr[3:2]}:{3\'d1,row};', '''mbank=vec_rd_en?{3'd2,vec_rd_addr[3:2]}:{3'd1,row};
  if(MATRIX_SCRATCH&&state==DSAVE&&kind==MATPRODUCT&&row==3)mbank=5'd20;
  if(MATRIX_SCRATCH&&state==MCOMMIT&&opcode==8)mbank={3'd5,2'(row+1'b1)};''')
   s='   if(state==MCOMMIT)begin';assert t.count(s)==1
   t=t.replace(s,'''   if(MATRIX_SCRATCH&&state==DSAVE&&kind==MATPRODUCT)begin
    ma[c]={3'd5,row};md[c]=acc[c][43:12];mwe[c]=!rst;
   end
'''+s).replace(':matrix_temp[c][row];',':matrix_commit_word[c];')
   t=t.replace('MATPRODUCT:begin for(int c=0;c<4;c++)matrix_temp[c][row]<=acc[c][43:12];','MATPRODUCT:begin ')
  if name=='gx_transaction_eng':
   t=t.replace('parameter bit OPERAND_PAGES=0,','parameter bit MATRIX_SCRATCH=0, parameter bit OPERAND_PAGES=0,')
   t=t.replace('gx_math #(.OPERAND_PAGES(OPERAND_PAGES)', 'gx_math #(.MATRIX_SCRATCH(MATRIX_SCRATCH),.OPERAND_PAGES(OPERAND_PAGES)')
  if name=='gpu3d_geom_transaction':
   t=t.replace('parameter bit TX_OPERAND_PAGES =', 'parameter bit TX_MATRIX_SCRATCH=0,\n    parameter bit TX_OPERAND_PAGES =')
   # All named TX engine profile plumbing on one line in frozen wrapper.
   key='.OPERAND_PAGES(TX_OPERAND_PAGES)';assert t.count(key)==1;t=t.replace(key,'.MATRIX_SCRATCH(TX_MATRIX_SCRATCH),'+key)
  (D/(name+'.sv')).write_text(t)
  (O/'candidate/sim/gpu3d/transaction'/(name+'.sv')).write_text(t)
 # Capsule-only actual DUT fault hooks, not synthesis source.
 p=O/'candidate/sim/gpu3d/transaction/gx_transaction_eng.sv';t=p.read_text().replace('.vec_rd_en(light_busy)','.vec_rd_en(light_busy || (tb_matrix_scratch.fault==1 && math.state==math.MCOMMIT && math.opcode==8))');p.write_text(t)
 p=O/'candidate/sim/gpu3d/transaction/gx_math.sv';t=p.read_text()
 t=t.replace("ma[c]={3'd5,row};md[c]=acc[c][43:12];mwe[c]=!rst;", "ma[c]={3'd5,row};if(tb_matrix_scratch.fault==2)ma[c]=ma[c]^5'd1;if(tb_matrix_scratch.fault==4)ma[c]={1'b0,mode,row};md[c]=acc[c][43:12];mwe[c]=!rst;")
 t=t.replace("mbank=5'd20;", "mbank=tb_matrix_scratch.fault==3?5'd21:5'd20;")
 t=t.replace("if(state==MCOMMIT)begin ma[c]={1'b0,mode,row};", "if(state==MCOMMIT)begin ma[c]={1'b0,mode,row};if(tb_matrix_scratch.fault==5&&opcode==8&&mode==2)ma[c]={3'd1,row};")
 p.write_text(t)
 p=O/'tb_matrix_scratch.sv';t=p.read_text();key='.TX_OPERAND_PAGES(1),.TX_MUT_OP_INDEX';assert t.count(key)==1;t=t.replace(key,'.TX_MATRIX_SCRATCH(1),'+key);p.write_text(t)
 files={str(p.relative_to(O)):sha(p) for p in O.rglob('*') if p.is_file() and not any(x.endswith('-obj') for x in p.relative_to(O).parts) and p.name!='prototype-FROZEN.json'}
 (O/'prototype-FROZEN.json').write_text(json.dumps(dict(scope='Frozen scratch candidate, unchanged d011 control; test-only actual binding/address faults explicitly separate',files=files,production_files={str(p.relative_to(R)):sha(p) for p in D.glob('*.sv')}),indent=2)+'\n')
 print('FROZEN',len(files),'files; no added synthesized state/RAM/DSP declared')
if __name__=='__main__':main()
