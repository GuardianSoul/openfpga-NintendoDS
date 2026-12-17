`timescale 1ns/1ps
module context_directed;
 reg clk=0;always #5 clk=~clk;
 reg rst=1,hdr_we=0,early_we=0,item_we=0,late_we=0;
 reg[2:0]hdr_index=0,early_index=0,late_index=0;reg[94:0]hdr_data=0;reg[78:0]early_data=0;reg early_xmaj=0;
 reg stage2_xmaj=0;reg[9:0]stage2_xlen=0;reg[7:0]stage2_ylen=0;
 reg[4:0]item_index=0;reg item_side=0;reg[16:0]item_data=0;reg[67:0]late_data=0;
 reg[3:0]phase=11;reg take=0,ep_second=0,sw=0,sp_sw=0,right_ready=0;
 reg[1:0]left_index=3,next_index=0,av_index=3;reg[2:0]header_next=0,header_current=0,attr_index=0;
 wire[78:0]current_stage1;wire[94:0]header;wire[106:0]left_primary,right_primary;wire[49:0]eps;wire[16:0]av_left,av_right;
 gpu3d_context_service dut(.*);
 reg[94:0]old_h[8];reg[38:0]old_sp[8];reg[67:0]old_l[8];reg[49:0]old_eps[8];reg[33:0]old_av[32];reg[78:0]old_ar[2];
 integer checks=0,hd_final=0,hd_item=0,early_final=0,reset_pending=0,full_reads=0,items_seen=0;
 function automatic[78:0]edge_data(input integer tag);
  edge_data={27'(32'h1000+tag),1'(tag),32'(32'h120000+33*tag),10'(7+tag),9'(2+tag)};
 endfunction
 function automatic[94:0]header_data(input integer tag);header_data={31'(32'h12345^tag),32'(32'h40008000+tag),32'(32'hff00+tag)};endfunction
 function automatic[67:0]last_data(input integer tag);last_data={10'(tag*3),9'(tag+2),16'(tag*7),24'(32'h1200+tag*11),9'(tag*13)};endfunction
 function automatic[9:0]x_len(input integer tag);x_len=10'(tag+4);endfunction
 function automatic[7:0]y_len(input integer tag);y_len=8'(tag+3);endfunction
 task automatic tick(input integer n=1);repeat(n)@(negedge clk);endtask
 task automatic header_write(input integer idx,input integer tag);
  hdr_we=1;hdr_index=3'(idx);hdr_data=header_data(tag);tick();hdr_we=0;tick(3);
 endtask
 task automatic new_edge(input integer row,input integer tag);
  reg[78:0]e;e=edge_data(tag);
  early_we=1;early_index=3'(row);early_data=edge_data(tag);early_xmaj=1'(tag>>1);
  old_eps[row]={e[50:19],x_len(tag),y_len(tag)};
  tick();early_we=0;stage2_xmaj=1'(tag>>1);stage2_xlen=x_len(tag);stage2_ylen=y_len(tag);tick(2);
 endtask
 task automatic items(input integer row,input integer tag);
  for(integer k=0;k<5;k++)begin hdr_we=(row==1&&k==1);if(hdr_we)begin hdr_index=2;hdr_data=header_data(85);end item_we=1;item_side=1'(row>>2);item_index={2'(row),3'(k)};item_data=17'(tag*101+k*13);tick();end
  item_we=0;hdr_we=0;tick(2);
 endtask
 task automatic finish_edge(input integer row,input integer tag);
  late_we=1;late_index=3'(row);late_data=last_data(tag);tick();late_we=0;tick(2);
 endtask
 task automatic finish_handoff_header(input integer row,input integer oldtag,input integer nr,input integer tag,input integer hi,input integer ht,input bit coalesce);
  reg[78:0]e;
  e=edge_data(tag);late_we=1;late_index=3'(row);late_data=last_data(oldtag);
  early_we=1;early_index=3'(nr);early_data=e;early_xmaj=1'(tag>>1);old_eps[nr]={e[50:19],x_len(tag),y_len(tag)};
  hdr_we=1;hdr_index=3'(hi);hdr_data=header_data(ht);
  tick();late_we=0;early_we=0;hdr_we=0;stage2_xmaj=1'(tag>>1);stage2_xlen=x_len(tag);stage2_ylen=y_len(tag);tick(2);
  if(coalesce)begin hdr_we=1;hdr_index=3'(hi);hdr_data=header_data(ht+1);tick();hdr_we=0;end
  tick(2);
 endtask
 task automatic consume(input integer idx,input bit swap_);
  next_index=2'(idx);header_next=3'(idx);right_ready=1;take=0;
  phase=8;tick();phase=10;tick();phase=0;take=1;tick();take=0;
  left_index=2'(idx);av_index=2'(idx);header_current=3'(idx);next_index=2'(idx+1);
  ep_second=0;sp_sw=swap_;phase=1;tick();sw=swap_;
  phase=2;tick();phase=3;tick();phase=4;tick();phase=5;tick();
  ep_second=1;phase=2;tick();phase=3;tick();phase=4;tick();phase=5;tick();phase=6;tick();
  for(integer k=0;k<5;k++)begin attr_index=3'(k);phase=7;tick();end
  phase=11;tick(2);
 endtask
 always @(posedge clk)if(!rst)begin
  if(hdr_we)old_h[hdr_index]<=hdr_data;
  if(early_we)begin old_sp[early_index]<={early_data[78:52],early_data[51],early_xmaj,early_data[18:9]};old_ar[early_index[2]]<=early_data;end
  if(late_we)begin
   old_l[late_index]<=late_data;
   if(current_stage1!==old_ar[late_index[2]])$fatal(1,"DIRECTED_STAGE1_OWNER");
  end
  if(item_we)begin
   items_seen++;if(item_side)old_av[item_index][33:17]<=item_data;else old_av[item_index][16:0]<=item_data;
  end
  if(hdr_we&&late_we)hd_final++;if(hdr_we&&item_we)hd_item++;if(early_we&&late_we)early_final++;
  if(take)begin checks++;if(right_primary!=={old_sp[{1'b1,next_index}],old_l[{1'b1,next_index}]})$fatal(1,"DIRECTED_RIGHT_VALUE");end
  if(phase==1)begin checks++;if(left_primary[106:68]!==old_sp[{1'b0,left_index}])$fatal(1,"DIRECTED_LEFT_SP_VALUE");end
  if(phase==2)begin checks++;if(eps!==old_eps[{ep_second?!sw:sw,av_index}])$fatal(1,"DIRECTED_EPS_VALUE");end
  if(phase==6)begin checks++;full_reads++;if(header!==old_h[header_current]||left_primary!=={old_sp[{1'b0,left_index}],old_l[{1'b0,left_index}]})$fatal(1,"DIRECTED_HEADER_LEFT_VALUE");end
  if(phase==7)begin checks++;if({av_right,av_left}!==old_av[{av_index,attr_index}])$fatal(1,"DIRECTED_AV_VALUE");end
 end
 initial begin
  tick(3);rst=0;
  header_write(3,30);new_edge(3,40);items(3,40);
  // Valid current left -> next right handoff, plus an unused next-header
  // slot. Replacing the same uncommitted header3SYS later tests coalescing.
  finish_handoff_header(3,40,7,41,0,50,1);items(7,41);finish_edge(7,41);consume(3,0);
  header_write(0,60);new_edge(0,61);items(0,61);
  finish_handoff_header(0,61,4,62,1,70,0);items(4,62);finish_edge(4,62);
  new_edge(1,63);items(1,63);finish_handoff_header(1,63,5,64,2,80,0);items(5,64);finish_edge(5,64);
  consume(0,0);consume(1,1);
  // Reset with both a partial header and the new early transaction pending.
  phase=11;hdr_we=1;hdr_index=0;hdr_data=header_data(91);early_we=1;early_index=0;early_data=edge_data(92);tick();hdr_we=0;early_we=0;
  if(!dut.hvalid||!dut.epending)$fatal(1,"DIRECTED_RESET_PRECONDITION");reset_pending++;rst=1;tick(2);rst=0;tick();
  header_write(0,130);new_edge(0,131);items(0,131);finish_handoff_header(0,131,4,132,1,140,0);items(4,132);finish_edge(4,132);consume(0,1);
  if(checks!=40||full_reads!=4||hd_final<4||hd_item<1||early_final<4||dut.coalesce<1||reset_pending!=1)$fatal(1,"DIRECTED_COVERAGE checks=%0d",checks);
  $display("CONTEXT_DIRECTED_PASS checks=%0d final_header=%0d item_header=%0d early_final=%0d coalesces=%0d reset_pending=%0d",checks,hd_final,hd_item,early_final,dut.coalesce,reset_pending);$finish;
 end
 initial begin #20000;$fatal(1,"DIRECTED_TIMEOUT");end
endmodule
