// Experimental full transaction engine. No old microengine or instruction ROM.
module gx_transaction_eng #(parameter bit MUT_HANDOFF=0, parameter bit MUT_QUEUE=0, parameter bit MUT_POOL_COLLISION=0,
 parameter bit STACK4=0, parameter bit MUT_STACKBANK=0,
 parameter bit FIN2=0, parameter bit FIN_SHARE=1, parameter integer FIN_LANES=3,
 parameter bit MUT_FIN_TAG=0, parameter bit MUT_FIN_OWNER=0, parameter bit MUT_FIN_POOL=0,
 parameter bit PREFETCH=0, parameter bit MUT_PREF_OVERWRITE=0, parameter bit MUT_PREF_SWAP=0,
 parameter bit UNIFIED_FU=0, parameter bit OPERAND_PAGES=0, parameter bit MUT_OP_INDEX=0, MUT_OP_TAG=0, MUT_OP_RELEASE=0, MUT_OP_BYPASS=0,
 parameter bit PRIM_POOL=0, parameter bit MUT_PP_ID=0, parameter bit MUT_PP_RAW2=0,
 parameter bit MUT_PP_OVERWRITE=0, parameter bit MUT_PP_COLLISION=0) (
    input  logic         clk,
    input  logic         clk_2x,        // DIV_P2X: 2 x clk, rising with it
    input  logic         rst,
    // entries
    output logic [8:0]   e_addr,
    input  logic [39:0]  e_data,
    input  logic [8:0]   mx,
    input  logic         e_avail,       // gpu3d_gxfront: an entry the model executed is ready (dp != mx, or SPILL's)
    output logic         e_pop,         // the engine pops an entry this clock (gpu3d_gxfront SPILL counts it)
    input  logic         e_more,        // gpu3d_gxfront: entries the model executed are not all popped (idle needs none)
    output logic [8:0]   dp,
    input  logic [23:0]  zerodot,
    input  logic         swap_go,       // VBlank with a flush pending
    output logic         swap_ack,
    // polygon outcomes to the timing model
    output logic         oc_valid,
    output logic         oc_rej,
    output logic         oc_quad,
    // GXSTAT, RAM counts, DISP3DCNT overflow
    output logic         boxres,
    output logic         test_done,     // a test command's results are in
    output logic [11:0]  npoly,
    output logic [12:0]  nvert,
    output logic         ovf_set,
    // register-file-backed reads (clip/vector matrix, test results)
    input  logic         mrd_req,
    input  logic [4:0]   mrd_sel,
    output logic         mrd_ack,
    output logic [31:0]  mrd_data,      // R: the result in the clock mrd_cap is high (gpu3d_geom captures it)
    output logic         mrd_cap,
    input  logic [2:0]   tst_ra,        // GX_PAR TEST: the POS_TEST / VEC_TEST result word (POSTEST + tst_ra) to read
    output logic [31:0]  tst_q,         //   as written (combinational: an MLAB)
    // polygon records: header beat then vertex beats (gpu3d_raster ps_* format)
    output logic         po_valid,
    input  logic         po_ready,
    input  logic         s_draw,        // the polygon store draws a frame from its on-chip lists: a swap's sort output waits
    output logic         po_type,       // 0 header, 1 vertex
    output logic [127:0] po_data,
    output logic [10:0]  po_index,
    output logic         po_wv,         // the output word po_wk (0..3 of po_data) is written with po_wd
    output logic [1:0]   po_wk,
    output logic [31:0]  po_wd,
    // sort keys and start
    output logic         ks_we,
    output logic [10:0]  ks_idx,
    output logic [16:0]  ks_key,        // {translucent, ybot, ytop}
    output logic         sort_go,
    output logic         sort_manual,
    output logic [11:0]  sort_n,
    input  logic         sort_busy,
    // USORT: the sorted order, as gpu3d_gxsort's
    output logic         so_we,
    output logic [10:0]  so_pos,
    output logic [10:0]  so_idx,
    output logic         so_done,
    // test bench
    output logic [10:0]  dbg_upc,
    output logic         idle           // waiting for an entry, nothing in flight
);
 import gpu3d_gxu_pkg::*;
 typedef enum logic[7:0] {
  INITZERO,INITZERONEXT,INITSTACK,INITSTACKNEXT,INITSMALL,INITSMALLNEXT,INITMAT,INITMATNEXT,INITLIGHT,INITDONE,FETCH,FETCHCAP,DECODE,EXECUTE,MSTART,MWAIT,
  MATSET,MATDONE,VERTEX,VERTRESULT,PRIMROTATE,CULLSTART,CULLRESULT,PCOPY,PCOPYREAD,PCOPYCAP,
  CLIPSTART,CLIPWAIT,CLIPRESULT,WSCANREAD,WSCANCAP,FINREAD,FINCAP,FINSTART,FINRESULT,FINRAW,FINPAY,
  POLYCHECK,HEADER,SENDHEAD,SENDREAD,SENDCAP,SENDVERT,POLYEND,CACHE_RREAD,CACHE_RAW,CACHE_PREAD,CACHE_PAY,POLYADVANCE,
  SWAPWAIT,SORTSTART,SORTWAIT,MREAD,MREADRESULT,MRDCAP,MRDACK,TESTRESULT,
  LIGHTATTR,NORMALSTART,NORMALTEX,LIGHTWAIT,PRECOMP,LVSAVE,LVWRITE,EMIWRITE,SHINWRITE,
  BOXSET,BOXVERT,BOXRESULT,BOXFACE,BOXCOPYREAD,BOXCOPYCAP,BOXCLIPSTART,BOXCLIPWAIT,BOXCLIPRESULT,BOXDONE,FINPIPE
 } st_t;
 st_t state,return_state,pstate,preturn_state;
 logic[287:0] p_raw0,p_raw1,p_raw2,p_result;
 logic[127:0] p_payload;logic signed[63:0] p_dot;
 logic[3:0] p_op;logic p_ready,p_done;
 logic[31:0] p_attr,p_texture;logic[12:0] p_palette;
 logic[1:0] p_mode,p_flush;
 logic[8:0] p_vx,p_vwidth;logic[7:0] p_vy,p_vheight;
 logic[23:0] p_zerodot;
 typedef struct packed {
  logic[19:0] reserved;
  logic begin_event;
  logic[23:0] zero_dot;
  logic[1:0] flush,mode;
  logic[7:0] height;
  logic[8:0] width;
  logic[7:0] y;
  logic[8:0] x;
  logic[12:0] tex_palette;
  logic[31:0] texture,attr;
  logic[287:0] raw;
 } stage_token_t;
 stage_token_t stage_in,stage_out;
 logic stage_in_valid,stage_in_ready,stage_out_valid,backend_drained;
 logic fp_busy,fp_owner_idle,fp_prep_valid,fp_prep_ready,fp_prep_result_valid,fp_prep_result_ready;
 logic[287:0]fp_prep_raw,fp_out_raw;logic[127:0]fp_out_payload;
 logic fp_req_valid,fp_req_ready,fp_out_valid,fp_out_ready,fp_read_phase;
 logic[3:0]fp_issue,fp_retired,fp_out_index;logic[7:0]fp_epoch,fp_out_epoch;
 logic[1:0]fp_retire_phase;logic primitive_prep_owner;
 wire[127:0]fp_actual_payload=reuse_two&&fp_out_index<2?{fp_out_payload[127:116],reused_payload[fp_out_index[0]][115:57],fp_out_payload[56:17],reused_payload[fp_out_index[0]][16:0]}:fp_out_payload;
 logic primitive_valid,primitive_result_ready;logic[3:0]primitive_op;
 logic[287:0]primitive_raw;
 logic clip_div_start,clip_div_busy,fp_y_start,fp_y_busy;
 logic[63:0]clip_div_num,fp_y_num;logic[31:0]clip_div_den,clip_div_q,fp_y_den,fp_y_q;
 logic[3:0] stage_leases;
 assign stage_in_valid=state==LIGHTATTR||state==VERTRESULT;
 assign stage_in='{reserved:20'b0,begin_event:state==LIGHTATTR,zero_dot:zerodot,flush:flush_attrs,mode:poly_mode,
  height:viewport_height,width:viewport_width,y:viewport_y,x:viewport_x,tex_palette:palette,texture:texture_param,attr:current_attr,raw:math_result};
 assign backend_drained=pstate==FETCH&&stage_leases==0&&!adapter_busy&&(!FIN2||(!fp_busy&&fp_owner_idle));
 gx_stage_fifo #(.MUT_METADATA(MUT_QUEUE)) stage_queue(.clk,.rst,.in_valid(stage_in_valid),.in_ready(stage_in_ready),.in_data(stage_in),
  .out_valid(stage_out_valid),.out_ready(pstate==FETCH),.out_data(stage_out),.leases(stage_leases));
 assign primitive_valid=FIN2?(fp_prep_valid||pstate==MSTART):pstate==MSTART;
 assign primitive_op=FIN2&&fp_prep_valid?4'd15:p_op;
 assign primitive_raw=FIN2&&fp_prep_valid?fp_prep_raw:p_raw0;
 assign fp_prep_ready=FIN2&&pstate!=MSTART&&p_ready;
 assign primitive_result_ready=FIN2&&primitive_prep_owner?fp_prep_result_ready:pstate==MWAIT;
 assign fp_prep_result_valid=FIN2&&primitive_prep_owner&&p_done;
 always_ff @(posedge clk)begin
  if(rst)primitive_prep_owner<=0;
  else if(primitive_valid&&p_ready)primitive_prep_owner<=FIN2&&fp_prep_valid;
 end
 gx_math #(.EXTERNAL_FU(UNIFIED_FU),.PRIMITIVE_ONLY(1),.PRIMITIVE_PREP(FIN2),.PRIMITIVE_LANES(FIN2?FIN_LANES:4)) primitive_math(
  .clk,.rst,.valid(primitive_valid),.ready(p_ready),.op(primitive_op),.raw0(primitive_raw),.raw1(p_raw1),.raw2(PRIM_POOL?pool_q:p_raw2),
  .normal(30'b0),.texmode(2'b0),.matrix_mode(2'b0),.stack_slot(5'b0),.matrix_word(4'b0),.matrix_data(32'b0),.matrix_operand(512'b0),.operand_row_data(128'b0),.operand_row(),
  .vec_rd_en(1'b0),.vec_rd_addr(4'b0),.vec_rd_data(),.vp_x(p_vx),.vp_y(p_vy),.vp_width(p_vwidth),.vp_height(p_vheight),
  .fu_a(fu_be_a),.fu_b(fu_be_b),.fu_issue(fu_be_issue),.fu_contribution(fu_be_contribution),.fu_op(fu_be_op),.fu_product(fu_be_product),.fu_acc({64'b0,fu_be_acc}),
  .wsize(poly_wsize),.wbuffer(p_flush[1]),.result_valid(p_done),.result_ready(primitive_result_ready),.result_raw(p_result),
  .result_payload(p_payload),.result_dot(p_dot),.cycles(),.dbg_state(),.dbg_kind());
 logic[127:0]fu_fe_a,fu_be_a;logic[63:0]fu_fe_b,fu_be_b;logic fu_fe_issue,fu_be_issue,fu_clip_advance;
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
 logic[7:0] command;logic[31:0] parameter_word;logic[5:0] parameter_count;
 logic[31:0] parameters[32];logic[511:0] operand;
 // One complete next packet shares the existing parameter array. Only states
 // that have finished reading that array may let the physical parser run.
 logic pf_capture,pf_ready,pf_swap_lock;
 logic [7:0] pf_command;
 logic [31:0] pf_word;
 logic [5:0] pf_count;
 wire [7:0] pf_decoded=decode_entry(e_data[37:32]);
 wire [5:0] pf_nparams=gx_np(gx_hidx(pf_decoded));
 logic pf_safe;
 wire pf_empty=!pf_capture&&!pf_ready&&pf_count==0;
 always_comb begin
  pf_safe=state==FETCH || state==VERTRESULT || state==LIGHTATTR;
  // MATDONE uses the current command and operand, not the parameter array.
  // NORMAL/SHIN/BOX/readback paths remain conservative parser barriers.
  if(state==MWAIT && (return_state==VERTRESULT || return_state==MATDONE || return_state==FETCH)
     && command!=8'h21 && command!=8'h32 && command!=8'h34 && command!=8'h70)
   pf_safe=1;
  if(MUT_PREF_SWAP && state==SWAPWAIT)pf_safe=1;
 end
 wire pf_allow=PREFETCH&&pf_safe&&(!pf_swap_lock||MUT_PREF_SWAP)
   &&(!pf_ready||MUT_PREF_OVERWRITE);
 wire pf_pop=pf_capture&&pf_allow&&e_avail;


 // Default-off canonical store. Four independent 1W/1R W32/depth16 MLAB banks.
 logic[1:0] op_math_row;
 logic[127:0] op_row_data;
 logic[31:0] op_raw[4];
 wire[31:0] op_parameter0=OPERAND_PAGES?op_raw[0]:parameters[0];
 wire[31:0] op_parameter1=OPERAND_PAGES?op_raw[1]:parameters[1];
 wire[31:0] op_parameter2=OPERAND_PAGES?op_raw[2]:parameters[2];
 wire[31:0] shin_word=OPERAND_PAGES?op_raw[shin_index[3:2]]:parameters[shin_index[6:2]];
 logic op_active,op_fill,op_req_page,op_q_page;
 logic[2:0] op_format,op_req_format,op_q_format,op_req_row,op_q_row;
 logic[4:0] op_write_index,op_canonical;
 logic op_write,op_dispatch,op_bypass_valid;
 logic[1:0] op_bypass_bank;
 logic[31:0] op_write_data,op_bypass_data,op_bank_q[4];
 logic[7:0] op_capture_command;
 function automatic[2:0] operand_format(input[7:0] cmd);
  case(cmd)
   8'h16,8'h18:operand_format=1;
   8'h17,8'h19:operand_format=2;
   8'h1a:operand_format=3;
   8'h1b:operand_format=4;
   8'h1c:operand_format=5;
   8'h15:operand_format=6;
   default:operand_format=0;
  endcase
 endfunction
 always_comb begin
  op_capture_command=PREFETCH?pf_decoded:command;
  op_write_index=PREFETCH?pf_count[4:0]:parameter_count[4:0];
  op_write_data=PREFETCH?e_data[31:0]:parameter_word;
  op_write=OPERAND_PAGES&&!rst&&(PREFETCH?(pf_pop&&pf_nparams!=0):(state==DECODE&&gx_np(gx_hidx(command))!=0));
  op_dispatch=OPERAND_PAGES&&(PREFETCH?(state==FETCH&&pf_ready):
   (state==DECODE&&(gx_np(gx_hidx(command))==0||parameter_count+1'b1>=gx_np(gx_hidx(command)))));
  op_canonical=op_write_index;
  case(operand_format(op_capture_command))
   2,3:op_canonical=5'((int'(op_write_index)/3)*4+int'(op_write_index)%3);
   4:op_canonical=5'(int'(op_write_index)*5);
   5:op_canonical=5'd12+op_write_index;
   default:;
  endcase
  if(MUT_OP_INDEX&&operand_format(op_capture_command)==2)op_canonical=op_canonical^5'd1;
  op_req_page=op_active;op_req_format=op_format;op_req_row=0;
  if((state==MSTART||state==MWAIT)&&(math_op==8||math_op==14))op_req_row={1'b0,op_math_row};
  if(state==SHINWRITE)op_req_row=shin_index[6:4]+3'(shin_index[3:0]==15);
  if(state==INITZERO)op_req_format=7;
  if(state==INITMAT)op_req_format=6;
  if(op_dispatch)begin op_req_page=op_fill;op_req_row=0;op_req_format=operand_format(PREFETCH?pf_command:command);end
 end
 genvar op_bank;
 generate if(OPERAND_PAGES)begin:g_operand_pages
  for(op_bank=0;op_bank<4;op_bank++)begin:g_bank
   gpu3d_ram #(.W(32),.AW(4),.STYLE("MLAB")) mem(.clk,
    .we(op_write&&op_canonical[1:0]==2'(op_bank)),.waddr({op_fill,op_canonical[4:2]}),.wdata(op_write_data),
    .raddr({op_req_page,op_req_row}),.rdata(op_bank_q[op_bank]));
  end
  always_ff @(posedge clk)begin
   if(rst)begin op_active<=1;op_fill<=0;op_format<=7;op_q_format<=7;op_q_page<=0;op_q_row<=0;op_bypass_valid<=0;op_bypass_bank<=0;op_bypass_data<=0;end
   else begin
    op_q_page<=op_req_page;op_q_row<=MUT_OP_TAG?op_req_row+3'd1:op_req_row;op_q_format<=op_req_format;
    op_bypass_valid<=!MUT_OP_BYPASS&&op_write&&op_fill==op_req_page&&op_canonical[4:2]==op_req_row;
    op_bypass_bank<=op_canonical[1:0];op_bypass_data<=op_write_data;
    if(state==INITZERO)op_format<=7;
    if(state==INITMAT)op_format<=6;
    if(op_dispatch)begin op_active<=op_fill;op_fill<=!op_fill;op_format<=op_req_format;end
    if(MUT_OP_RELEASE&&state==MATDONE&&matrix_mode==2&&math_mode==1&&command!=8'h1b)op_active<=op_fill;
   end
  end
  always_comb begin
   for(int lane=0;lane<4;lane++)begin
    op_raw[lane]=op_bank_q[lane];
    if(op_bypass_valid&&op_bypass_bank==2'(lane))op_raw[lane]=op_bypass_data;
    case(op_q_format)
     2:if(lane==3)op_raw[lane]=op_q_row==3?32'd4096:32'd0;
     3:if(op_q_row==3||lane==3)op_raw[lane]=op_q_row==3&&lane==3?32'd4096:32'd0;
     4:if(op_q_row>=3||op_q_row!=3'(lane))op_raw[lane]=op_q_row==3&&lane==3?32'd4096:32'd0;
     5:if(op_q_row!=3||lane==3)op_raw[lane]=op_q_row==3'(lane)?32'd4096:32'd0;
     6:op_raw[lane]=op_q_row==3'(lane)?32'd4096:32'd0;
     7:op_raw[lane]=0;
     default:;
    endcase
    op_row_data[32*lane+:32]=op_raw[lane];
   end
  end
 end else begin:g_no_operand_pages
  assign op_active=0;assign op_fill=0;assign op_format=0;assign op_q_format=0;assign op_q_page=0;assign op_q_row=0;
  assign op_bypass_valid=0;assign op_bypass_bank=0;assign op_bypass_data=0;assign op_row_data=0;
  for(op_bank=0;op_bank<4;op_bank++)begin:g_zero
   assign op_bank_q[op_bank]=0;assign op_raw[op_bank]=0;
  end
 end endgenerate

 logic[1:0] matrix_mode,math_mode,poly_mode;logic[5:0] stack_pointer;logic projection_sp,texture_sp;
 logic[4:0] math_slot;logic[3:0] math_word,math_op;
 logic[31:0] math_data;logic[287:0] math_raw0,math_raw1,math_raw2,math_result;
 logic[127:0] math_payload;logic signed[63:0] math_dot;
 logic math_ready,math_valid,math_done;
 logic[29:0] normal_state,math_normal;
 logic[1:0] math_tex;logic[5:0] poly_wsize;
 logic[8:0] viewport_x,viewport_width;logic[7:0] viewport_y,viewport_height;
 logic[1:0] flush_attrs;logic[31:0] texture_param,polygon_attr,current_attr;logic[12:0] palette;
 logic signed[15:0] current_vertex[3];logic[31:0] current_color[3];logic[31:0] raw_tex,current_tex;
 logic[287:0] prim_v[4];
 logic[1:0] prim_id[4];logic[3:0] prim_valid;
 logic pp_read_owned,pp_q_valid;logic[5:0]pp_q_addr;
 wire pp_complete=primitive_count==(p_mode[0]?4:3);logic[2:0] primitive_count;logic strip_odd;
 logic[31:0] test_result[6];logic[4:0] read_select;logic[31:0] read_value;
 logic last_strip;logic[3:0] last_size;logic[1:0] old_id[2];logic[127:0] reused_payload[2];
 logic reuse_phase;logic[5:0] combined_outcode;
 logic reuse_two,was_clipped,facing,poly_degenerate;logic[3:0] poly_size,cursor;
 logic[10:0] poly_index;logic[7:0] ytop,ybot;logic[8:0] xbot;logic[3:0] vtop,vbot;
 logic[16:0] first_xy;logic all_same,all_behind;
 logic[127:0] finished_payload,header_payload;
 logic[5:0] pool_ra,pool_wa;logic pool_we;logic[287:0] pool_wd,pool_q;
 logic clip_start,clip_busy,clip_done,clip_overflow,clip_rq_used;logic[3:0] clip_count;logic[5:0] clip_base;
 logic[5:0] clip_ra,clip_wa;logic clip_we;logic[287:0] clip_wd;
 logic adapter_valid,adapter_ready,adapter_busy,adapter_type;logic[127:0] adapter_data;
 logic light_busy,light_start,light_we,light_cw;logic[10:0] light_addr,light_cwa;logic[31:0] light_data,light_cwd;
 logic[3:0] light_vec_addr;logic[31:0] light_vec_data;
 logic[4:0] init_stack_slot;logic[7:0] init_index;logic[1:0] init_bank,product_light,product_kind,product_channel;
 logic[4:0] diffuse[3],ambient[3],specular[3],emission[3],light_rgb[4][3];
 logic[2:0] lv_index;logic[1:0] selected_light;logic products_one;logic[6:0] shin_index;
 logic[2:0] box_corner,box_face;logic[1:0] box_index;logic signed[15:0] box_lo[3],box_hi[3];
 logic[127:0] actual_payload;
 function automatic[7:0] decode_entry(input[5:0] i);
  if(i>=1&&i<=13)decode_entry=8'(i)+8'h0f;
  else if(i>=14&&i<=25)decode_entry=8'(i)+8'h12;
  else if(i>=26&&i<=30)decode_entry=8'(i)+8'h16;
  else if(i>=31&&i<=32)decode_entry=8'(i)+8'h21;
  else if(i==33)decode_entry=8'h50;else if(i==34)decode_entry=8'h60;
  else if(i>=35&&i<=37)decode_entry=8'(i)+8'h4d;else decode_entry=0;
 endfunction
 function automatic[5:0] outcode(input[287:0] r);
  logic signed[31:0] x,y,z,w;begin x=$signed(r[0+:32]);y=$signed(r[32+:32]);z=$signed(r[64+:32]);w=$signed(r[96+:32]);outcode={z< -w,y< -w,x< -w,z>w,y>w,x>w};end
 endfunction
 function automatic[5:0] wbits(input[23:0] w);
  begin wbits=0;for(int k=0;k<6;k++)if((w>>(4*k))!=0)wbits=6'(4*k+4);end
 endfunction
 function automatic[2:0] corner_id(input[2:0] f,input[1:0] i);
  case(f)
   0:case(i)0:corner_id=0;1:corner_id=1;2:corner_id=2;default:corner_id=3;endcase
   1:corner_id=3'd4+{1'b0,i};
   2:case(i)0:corner_id=0;1:corner_id=3;2:corner_id=4;default:corner_id=5;endcase
   3:case(i)0:corner_id=1;1:corner_id=2;2:corner_id=7;default:corner_id=6;endcase
   4:case(i)0:corner_id=0;1:corner_id=1;2:corner_id=6;default:corner_id=5;endcase
   default:case(i)0:corner_id=2;1:corner_id=3;2:corner_id=4;default:corner_id=7;endcase
  endcase
 endfunction
 assign e_addr=dp;assign e_pop=PREFETCH?pf_pop:state==FETCHCAP&&e_avail;
 assign idle=backend_drained&&((state==FETCH&&!e_more&&(!PREFETCH||pf_empty))||(state==SWAPWAIT&&!swap_go&&(!PREFETCH||pf_empty)));
 assign dbg_upc={3'b0,state};
 assign math_valid=state==MSTART;
 assign tst_q=test_result[tst_ra<6?tst_ra:3'd0];
 assign mrd_cap=state==MRDCAP;assign mrd_ack=state==MRDACK;assign mrd_data=read_value;
 assign so_we=0;assign so_pos=0;assign so_idx=0;assign so_done=0;
 assign actual_payload=reuse_two&&cursor<2?{p_payload[127:116],reused_payload[cursor[0]][115:57],p_payload[56:17],reused_payload[cursor[0]][16:0]}:p_payload;
 gx_math #(.EXTERNAL_FU(UNIFIED_FU),.OPERAND_PAGES(OPERAND_PAGES),.MUT_HANDOFF(MUT_HANDOFF),.BANKED_STACK(STACK4),.MUT_STACKBANK(MUT_STACKBANK)) math(.clk,.rst,.valid(math_valid),.ready(math_ready),.op(math_op),.raw0(math_raw0),.raw1(math_raw1),.raw2(math_raw2),
  .normal(math_normal),.texmode(math_tex),.matrix_mode(math_mode),.stack_slot(math_slot),.matrix_word(math_word),.matrix_data(math_data),.matrix_operand(OPERAND_PAGES?512'b0:operand),.operand_row_data(op_row_data),.operand_row(op_math_row),
  .vec_rd_en(light_busy),.vec_rd_addr(light_vec_addr),.vec_rd_data(light_vec_data),
  .vp_x(viewport_x),.vp_y(viewport_y),.vp_width(viewport_width),.vp_height(viewport_height),.wsize(poly_wsize),.wbuffer(flush_attrs[1]),
  .fu_a(fu_fe_a),.fu_b(fu_fe_b),.fu_issue(fu_fe_issue),.fu_contribution(fu_fe_contribution),.fu_op(fu_fe_op),.fu_product(fu_fe_product),.fu_acc(fu_fe_acc),.result_valid(math_done),.result_ready(state==MWAIT),.result_raw(math_result),.result_payload(math_payload),.result_dot(math_dot),.cycles(),.dbg_state(),.dbg_kind());
 gx_transaction_light light(.clk,.rst,.we(light_we),.wa(light_addr),.wd(light_data),.start(light_start),.nrm(normal_state),.hold(1'b0),.abort(1'b0),.nr(),
  .busy(light_busy),.cw(light_cw),.cwa(light_cwa),.cwd(light_cwd),.vec_addr(light_vec_addr),.vec_data(light_vec_data[22:0]));
 gpu3d_ram #(.W(288),.AW(6),.STYLE("M10K, no_rw_check")) pool(.clk,.we(pool_we),.waddr(pool_wa),.wdata(pool_wd),.raddr(pool_ra),.rdata(pool_q));
 gx_poly_clip #(.EXTERNAL_FU(UNIFIED_FU),.EXTERNAL_DIV(FIN2&&FIN_SHARE)) clip(.clk,.rst,.start(clip_start),.count(poly_size),.reuse_two(state==BOXCLIPSTART?1'b0:reuse_two),.attribs(state==BOXCLIPSTART?1'b0:1'b1),
  .poly_attr(state==BOXCLIPSTART||state==BOXCLIPWAIT?current_attr:p_attr),.source_base(6'd4),.temp_base(6'd14),.busy(clip_busy),.done(clip_done),.overflow(clip_overflow),.result_count(clip_count),.result_base(clip_base),
  .fu_advance(fu_clip_advance),.fu_a(fu_clip_a),.fu_b(fu_clip_b),.fu_product(fu_clip_product),.raddr(clip_ra),.rq(pool_q),.rq_used(clip_rq_used),.we(clip_we),.waddr(clip_wa),.wd(clip_wd),
  .div_start(clip_div_start),.div_num(clip_div_num),.div_den(clip_div_den),.div_busy(clip_div_busy),.div_q(clip_div_q));
 assign fp_req_valid=FIN2&&pstate==FINPIPE&&fp_read_phase;
 assign fp_out_ready=FIN2&&pstate==FINPIPE&&fp_retire_phase==2;
 generate if(FIN2)begin:g_finish_pipeline
  gx_finish_pipe #(.MUT_TAG(MUT_FIN_TAG)) finisher(.clk,.rst,.valid(fp_req_valid),.ready(fp_req_ready),.raw(pool_q),.index(fp_issue),.epoch(fp_epoch),
   .vp_x(p_vx),.vp_y(p_vy),.vp_width(p_vwidth),.vp_height(p_vheight),.wsize(poly_wsize),.wbuffer(p_flush[1]),
   .prep_valid(fp_prep_valid),.prep_ready(fp_prep_ready),.prep_raw(fp_prep_raw),.prep_result_valid(fp_prep_result_valid),.prep_result_ready(fp_prep_result_ready),.prep_products(p_payload[63:0]),
   .y_start(fp_y_start),.y_num(fp_y_num),.y_den(fp_y_den),.y_busy(fp_y_busy),.y_q(fp_y_q),
   .out_valid(fp_out_valid),.out_ready(fp_out_ready),.out_raw(fp_out_raw),.out_payload(fp_out_payload),.out_index(fp_out_index),.out_epoch(fp_out_epoch),.busy(fp_busy));
  if(FIN_SHARE)begin:g_shared
   gx_div_owner #(.MUT_OWNER(MUT_FIN_OWNER)) owner(.clk,.rst,.claim_clip(clip_start),.release_clip(clip_done),
    .claim_finish(pstate==WSCANCAP&&cursor+1'b1==poly_size),.release_finish(pstate!=FINPIPE&&!fp_busy),
    .clip_start(clip_div_start),.clip_num(clip_div_num),.clip_den(clip_div_den),.clip_busy(clip_div_busy),.clip_q(clip_div_q),
    .finish_start(fp_y_start),.finish_num(fp_y_num),.finish_den(fp_y_den),.finish_busy(fp_y_busy),.finish_q(fp_y_q),.idle(fp_owner_idle));
  end else begin:g_dedicated
   assign clip_div_busy=0;assign clip_div_q=0;assign fp_owner_idle=!fp_y_busy;
   gpu3d_gxdiv #(.SMALL(1),.R4(1),.P2X(0)) y_div(.clk,.clk2(1'b0),.rst,.start(fp_y_start),.qb(2'd0),.num(fp_y_num),.den(fp_y_den),.busy(fp_y_busy),.q(fp_y_q));
  end
 end else begin:g_no_finish_pipeline
  assign fp_req_ready=0;assign fp_out_valid=0;assign fp_out_raw=0;assign fp_out_payload=0;assign fp_out_index=0;assign fp_out_epoch=0;
  assign fp_busy=0;assign fp_owner_idle=1;assign fp_prep_valid=0;assign fp_prep_raw=0;assign fp_prep_result_ready=0;
  assign fp_y_start=0;assign fp_y_num=0;assign fp_y_den=0;assign fp_y_busy=0;assign fp_y_q=0;assign clip_div_busy=0;assign clip_div_q=0;
 end endgenerate
 gx_record_adapter adapter(.clk,.rst,.record_valid(adapter_valid),.record_ready(adapter_ready),.record_type(adapter_type),.record_index(poly_index),.record_data(adapter_data),
  .busy(adapter_busy),.po_wv,.po_wk,.po_wd,.po_valid,.po_ready,.po_type,.po_index,.po_data);
 always_comb begin
  clip_start=pstate==CLIPSTART||state==BOXCLIPSTART;
  pool_ra=6'd4+{2'b0,cursor};pool_we=0;pool_wa=0;pool_wd=0;pp_read_owned=0;
  if(pstate==PCOPYREAD||pstate==PCOPYCAP)pool_ra=(reuse_phase?6'd36:6'd32)+{4'b0,old_id[cursor[0]]};
  if(pstate==PCOPY)begin pool_we=cursor<poly_size&&!(reuse_two&&cursor<2);pool_wa=6'd4+{2'b0,cursor};pool_wd=PRIM_POOL?pool_q:prim_v[cursor[1:0]];end
  if(pstate==PCOPYCAP)begin pool_we=!reuse_phase;pool_wa=6'd4+{2'b0,cursor};pool_wd=pool_q;end
  if(PRIM_POOL)begin
   if(pstate==FETCH)begin
    pool_wd=stage_out.raw;pool_wa={4'b0,prim_id[primitive_count[1:0]]};
    pool_we=stage_out_valid&&!stage_out.begin_event;
    if(MUT_PP_OVERWRITE&&primitive_count!=0)pool_wa={4'b0,prim_id[0]};
    if(stage_out_valid&&!stage_out.begin_event&&primitive_count+1'b1==(stage_out.mode[0]?4:3))begin
     pool_ra={4'b0,prim_id[stage_out.mode==2&&strip_odd?1:0]};pp_read_owned=1;
     if(MUT_PP_ID)pool_ra=pool_ra^6'd1;
    end
   end
   if(pstate==PRIMROTATE&&pp_complete)begin
    pool_ra={4'b0,prim_id[p_mode==2&&strip_odd?0:1]};pp_read_owned=1;
    if(MUT_PP_COLLISION)begin pool_we=1;pool_wa=pool_ra;pool_wd=~pool_q;end
   end
   if(pstate==CULLSTART||(pstate==MSTART&&p_op==2))begin
    pool_ra={4'b0,prim_id[MUT_PP_RAW2?1:2]};pp_read_owned=1;
   end
   if(pstate==CULLRESULT)begin pool_ra={4'b0,prim_id[0]};pp_read_owned=1;end
   if(pstate==PCOPY&&cursor<poly_size)begin
    pool_ra={4'b0,prim_id[2'(cursor+1'b1)]};
    pp_read_owned=cursor+1'b1<poly_size;
   end
   // Payload is already in Q at this edge; issue the next primitive read
   // while capturing it, so the return to PCOPY has no extra wait.
   if(pstate==PCOPYCAP&&reuse_phase&&cursor+1'b1>=2&&cursor+1'b1<poly_size)begin
    pool_ra={4'b0,prim_id[2'(cursor+1'b1)]};pp_read_owned=1;
   end
  end
  if(pstate==FINRAW)begin pool_we=1;pool_wa=6'd4+{2'b0,cursor};pool_wd=p_result;end
  if(pstate==FINPAY)begin pool_we=1;pool_wa=6'd40+{2'b0,cursor};pool_wd={160'b0,finished_payload};end
  if(FIN2&&pstate==FINPIPE)begin
   pool_ra=6'd4+{2'b0,fp_issue};
   if(fp_retire_phase==1)begin pool_we=fp_out_valid;pool_wa=6'd4+{2'b0,fp_out_index};pool_wd=fp_out_raw;end
   if(fp_retire_phase==2)begin pool_we=fp_out_valid;pool_wa=6'd40+{2'b0,fp_out_index};pool_wd={160'b0,finished_payload};end
   if(MUT_FIN_POOL&&!fp_read_phase&&fp_req_ready&&fp_issue<poly_size)begin pool_we=1;pool_wa=pool_ra;pool_wd=0;end
  end
  if(pstate==SENDREAD||pstate==SENDCAP||pstate==SENDVERT)pool_ra=6'd40+{2'b0,cursor};
  if(pstate==CACHE_RREAD)pool_ra=6'd4+{2'b0,cursor};
  if(pstate==CACHE_PREAD)pool_ra=6'd40+{2'b0,cursor};
  if(pstate==CACHE_RAW||pstate==CACHE_PAY)begin pool_we=1;pool_wa=(pstate==CACHE_RAW?6'd32:6'd36)+{2'b0,cursor};pool_wd=pool_q;pool_ra=(pstate==CACHE_RAW?6'd4:6'd40)+{2'b0,cursor};end
  if(state==BOXRESULT)begin pool_we=1;pool_wa=6'd48+{3'b0,box_corner};pool_wd=math_result;end
  if(state==BOXCOPYREAD||state==BOXCOPYCAP)pool_ra=6'd48+{3'b0,corner_id(box_face,box_index)};
  if(state==BOXCOPYCAP)begin pool_we=1;pool_wa=6'd4+{4'b0,box_index};pool_wd=pool_q;end
  if(clip_busy||clip_start)begin pool_ra=clip_ra;pool_we=clip_we;pool_wa=clip_wa;pool_wd=clip_wd;pp_read_owned=0;end
  // Deliberate accepted-port mutation: an early write collides with a
  // read whose next-cycle value CACHE_RAW actually consumes.
  if(MUT_POOL_COLLISION&&pstate==CACHE_RREAD)begin pool_we=1;pool_wa=pool_ra;pool_wd=0;end
  if(rst)pool_we=0;
  adapter_valid=(pstate==SENDHEAD||pstate==SENDVERT)&&po_ready;
  adapter_type=pstate==SENDVERT;adapter_data=adapter_type?finished_payload:header_payload;
  light_start=state==NORMALSTART;light_we=0;light_addr=0;light_data=0;
  if(state==INITLIGHT)begin light_we=1;if(init_index<128)light_addr=11'h180+{3'b0,init_index};else if(init_index<192)light_addr=11'h100+{3'b0,(init_index-8'd128)};else if(init_index<195)light_addr=11'h161+{3'b0,(init_index-8'd192)};else light_addr=init_index==195?11'he1:11'hd3;end
  if(state==LIGHTATTR)begin light_we=1;light_addr=11'hd3;light_data=current_attr;end
  if(state==PRECOMP)begin light_we=1;light_addr=11'h100+{5'b0,product_light,4'b0}+11'(product_kind==0?7+product_channel:product_kind==1?10+product_channel:13+product_channel);
   light_data=32'((product_kind==0?diffuse[product_channel]:product_kind==1?specular[product_channel]:ambient[product_channel])*light_rgb[product_light][product_channel])<<(product_kind==2?9:0);
  end
  if(state==LVWRITE)begin light_we=1;light_addr=11'h100+{5'b0,selected_light,4'b0}+{8'b0,lv_index};light_data=math_result[32*int'(lv_index)+:32];end
  if(state==EMIWRITE)begin light_we=1;light_addr=lv_index<3?11'h161+{8'b0,lv_index}:11'he1;light_data=lv_index<3?{27'b0,emission[lv_index[1:0]]}:{31'b0,parameter_word[15]};end
  if(state==SHINWRITE)begin light_we=1;light_addr=11'h180+{4'b0,shin_index};light_data={24'b0,shin_word[8*int'(shin_index[1:0])+:8]};end
  if(rst)begin light_we=0;light_start=0;end
 end
 // synthesis translate_off
 logic previous_pool_collision;
 always_ff @(posedge clk)begin
  if(rst)begin previous_pool_collision<=0;pp_q_valid<=0;pp_q_addr<=0;end
  else begin
   if(previous_pool_collision&&(clip_rq_used||pstate==PCOPYCAP||pstate==WSCANCAP||pstate==FINCAP||
      (PRIM_POOL&&((pstate==PRIMROTATE&&pp_complete)||pstate==CULLSTART||(pstate==MSTART&&p_op==2)))||
      pstate==SENDCAP||pstate==CACHE_RAW||pstate==CACHE_PAY||state==BOXCOPYCAP||(FIN2&&pstate==FINPIPE&&fp_read_phase&&fp_req_ready)))
    $fatal(1,"gx transaction consumed a read/write-colliding raw-pool value");
   previous_pool_collision<=pool_we&&pool_wa==pool_ra;
   pp_q_valid<=pp_read_owned;pp_q_addr<=pool_ra;
   if(PRIM_POOL)begin
    if(pstate==FETCH&&stage_out_valid&&!stage_out.begin_event&&pool_wa!={4'b0,prim_id[primitive_count[1:0]]})$fatal(1,"PRIMPOOL overwrite live reference");
    if(pstate==PRIMROTATE&&pp_complete&&(!pp_q_valid||pp_q_addr!={4'b0,prim_id[p_mode==2&&strip_odd?1:0]}))$fatal(1,"PRIMPOOL first operand read tag");
    if(pstate==CULLSTART&&(!pp_q_valid||pp_q_addr!={4'b0,prim_id[1]}))$fatal(1,"PRIMPOOL second operand read tag");
    if(pstate==MSTART&&p_op==2&&(!pp_q_valid||pp_q_addr!={4'b0,prim_id[2]}))$fatal(1,"PRIMPOOL raw2 read tag");
    if(pstate==PCOPY&&cursor<poly_size&&!(reuse_two&&cursor<2)&&(!pp_q_valid||pp_q_addr!={4'b0,prim_id[cursor[1:0]]}))$fatal(1,"PRIMPOOL copy read tag");
    for(int a=0;a<4;a++)for(int b=a+1;b<4;b++)if(prim_id[a]==prim_id[b])$fatal(1,"PRIMPOOL IDs not bijective");
    if(pstate==CULLSTART&&(!prim_valid[prim_id[0]]||!prim_valid[prim_id[1]]||!prim_valid[prim_id[2]]))$fatal(1,"PRIMPOOL cull invalid record");
   end
   if(FIN2&&fp_out_valid&&(fp_out_epoch!=fp_epoch||fp_out_index!=fp_retired))$fatal(1,"FINPIPE retirement epoch/order mismatch");
   if(FIN2&&pstate==MSTART&&fp_prep_valid)$fatal(1,"FINPIPE cull/prep MAC overlap");
   if(FIN2&&primitive_valid&&p_ready&&primitive_op!=2&&primitive_op!=15)$fatal(1,"FINPIPE primitive operation domain");
  end
 end
 // synthesis translate_on
 // synthesis translate_off
 always @(posedge clk)if(PREFETCH&&!rst)begin
  if(pf_pop&&pf_ready)$fatal(1,"PREFETCH overwrite live packet");
  if(pf_pop&&pf_swap_lock)$fatal(1,"PREFETCH captured past SWAP fence");
  if(pf_pop&&pf_count!=0&&pf_command!=pf_decoded)$fatal(1,"PREFETCH mixed command packet");
  if(state==FETCHCAP||state==DECODE)$fatal(1,"PREFETCH entered legacy parser");
  if((state==MREAD||state==MRDCAP||state==MRDACK)&&!pf_empty)$fatal(1,"PREFETCH readback with live input lease");
 end
 // synthesis translate_on
 always_ff @(posedge clk)begin
  oc_valid<=0;ovf_set<=0;swap_ack<=0;test_done<=0;ks_we<=0;sort_go<=0;
  if(rst)begin
   pstate<=FETCH;state<=INITZERO;init_bank<=0;init_index<=0;dp<=0;parameter_count<=0;pf_capture<=0;pf_ready<=0;pf_swap_lock<=0;pf_count<=0;pf_command<=0;pf_word<=0;
   fp_issue<=0;fp_retired<=0;fp_read_phase<=0;fp_retire_phase<=0;fp_epoch<=0;
   npoly<=0;nvert<=0;boxres<=0;matrix_mode<=0;stack_pointer<=0;projection_sp<=0;texture_sp<=0;
   poly_mode<=0;primitive_count<=0;strip_odd<=0;last_strip<=0;current_attr<=0;polygon_attr<=0;texture_param<=0;palette<=0;flush_attrs<=0;
   raw_tex<=0;current_tex<=0;normal_state<=0;viewport_x<=0;viewport_y<=0;viewport_width<=0;viewport_height<=0;math_tex<=0;poly_wsize<=0;
   for(int c=0;c<3;c++)begin current_vertex[c]<=0;current_color[c]<=32'hfff;diffuse[c]<=0;ambient[c]<=0;specular[c]<=0;emission[c]<=0;end
   for(int l=0;l<4;l++)for(int c=0;c<3;c++)light_rgb[l][c]<=0;
   for(int i=0;i<6;i++)test_result[i]<=0;
   for(int i=0;i<4;i++)begin if(!PRIM_POOL)prim_v[i]<=0;prim_id[i]<=2'(i);end
   prim_valid<=0;
   sort_n<=0;sort_manual<=0;read_value<=0;
  end else begin
   if(PREFETCH)begin
    // Entry availability already means the unchanged public model released
    // this entry. Physical capture never advances that model's command clock.
    if(pf_allow&&!pf_capture&&e_avail)pf_capture<=1;
    if(pf_pop)begin
     dp<=dp+1'b1;pf_capture<=0;pf_command<=pf_decoded;pf_word<=e_data[31:0];
     if(!OPERAND_PAGES&&pf_nparams!=0)parameters[pf_count[4:0]]<=e_data[31:0];
     if(pf_nparams==0 || pf_count+1'b1>=pf_nparams)begin
      pf_ready<=1;pf_count<=0;
      if(pf_decoded==8'h50)pf_swap_lock<=1;
     end else pf_count<=pf_count+1'b1;
    end
    if(state==SORTWAIT&&!sort_busy&&!sort_go)pf_swap_lock<=0;
   end
   if(light_cw&&light_cwa>=11'h14b&&light_cwa<11'h14e)current_color[light_cwa-11'h14b]<=light_cwd;
   case(state)
    INITZERO:begin if(!OPERAND_PAGES)operand<=0;math_mode<=init_bank;math_op<=14;return_state<=INITZERONEXT;state<=MSTART;end
    INITZERONEXT:if(init_bank==3)begin init_stack_slot<=0;state<=INITSTACK;end else begin init_bank<=init_bank+1'b1;state<=INITZERO;end
    INITSTACK:begin math_slot<=init_stack_slot;math_mode<=1;math_op<=4;return_state<=INITSTACKNEXT;state<=MSTART;end
    INITSTACKNEXT:begin init_stack_slot<=init_stack_slot+1'b1;if(init_stack_slot==31)begin init_bank<=0;state<=INITSMALL;end else state<=INITSTACK;end
    INITSMALL:begin math_slot<=0;math_mode<=init_bank;math_op<=4;return_state<=INITSMALLNEXT;state<=MSTART;end
    INITSMALLNEXT:if(init_bank==0)begin init_bank<=3;state<=INITSMALL;end else begin init_bank<=0;state<=INITMAT;end
    INITMAT:begin
     if(!OPERAND_PAGES)for(int i=0;i<16;i++)operand[32*i+:32]<=i%5==0?32'd4096:32'd0;
     math_mode<=init_bank;math_op<=14;return_state<=INITMATNEXT;state<=MSTART;
    end
    INITMATNEXT:if(init_bank==3)begin init_index<=0;state<=INITLIGHT;end else begin init_bank<=init_bank+1'b1;state<=INITMAT;end
    INITLIGHT:begin init_index<=init_index+1'b1;if(init_index==196)state<=INITDONE;end
    INITDONE:if(!sort_busy)state<=FETCH;
    FETCH:if(PREFETCH)begin
     if(pf_ready)begin command<=pf_command;parameter_word<=pf_word;pf_ready<=0;state<=EXECUTE;end
     else if(pf_empty&&!e_more&&mrd_req&&backend_drained)begin read_select<=mrd_sel;state<=MREAD;end
    end else if(!e_more&&mrd_req&&backend_drained)begin read_select<=mrd_sel;state<=MREAD;end else if(e_avail)state<=FETCHCAP;
    FETCHCAP:if(!PREFETCH&&e_avail)begin command<=decode_entry(e_data[37:32]);parameter_word<=e_data[31:0];dp<=dp+1'b1;state<=DECODE;end else state<=FETCH;
    DECODE:if(gx_np(gx_hidx(command))!=0)begin
     if(!OPERAND_PAGES)parameters[parameter_count[4:0]]<=parameter_word;
     if(parameter_count+1'b1>=gx_np(gx_hidx(command)))begin parameter_count<=0;state<=EXECUTE;end
     else begin parameter_count<=parameter_count+1'b1;state<=FETCH;end
    end else state<=EXECUTE;
    MSTART:if(math_ready)state<=MWAIT;
    MWAIT:if(math_done)state<=return_state;
    EXECUTE:case(command)
     8'h10:begin matrix_mode<=parameter_word[1:0];state<=FETCH;end
     8'h11,8'h12,8'h13,8'h14:begin
      math_mode<=matrix_mode;math_op<=command==8'h12||command==8'h14 ? 5:4;
      if(command==8'h11)begin math_slot<=stack_pointer[4:0];if(matrix_mode==0)projection_sp<=!projection_sp;else if(matrix_mode==3)texture_sp<=!texture_sp;else stack_pointer<=stack_pointer+1'b1;end
      else if(command==8'h12)begin math_slot<=5'(stack_pointer-6'($signed(parameter_word[5:0])));if(matrix_mode==0)projection_sp<=!projection_sp;else if(matrix_mode==3)texture_sp<=!texture_sp;else stack_pointer<=stack_pointer-parameter_word[5:0];end
      else math_slot<=parameter_word[4:0];
      return_state<=FETCH;state<=MSTART;
     end
     8'h15,8'h16,8'h17,8'h18,8'h19,8'h1a,8'h1b,8'h1c:begin
      if(!OPERAND_PAGES)for(int i=0;i<16;i++)begin
       if(command==8'h16||command==8'h18)operand[32*i+:32]<=parameters[i];
       else if(command==8'h17||command==8'h19)operand[32*i+:32]<=i%4==3?(i==15?32'd4096:32'd0):parameters[(i/4)*3+i%4];
       else if(command==8'h1a)operand[32*i+:32]<=i<12&&i%4<3?parameters[(i/4)*3+i%4]:(i==15?32'd4096:32'd0);
       else if(command==8'h1b)operand[32*i+:32]<=i%5==0?(i==15?32'd4096:parameters[i/5]):32'd0;
       else if(command==8'h1c)operand[32*i+:32]<=i>=12&&i<15?parameters[i-12]:(i%5==0?32'd4096:32'd0);
       else operand[32*i+:32]<=i%5==0?32'd4096:32'd0;
      end
      math_mode<=matrix_mode==2?1:matrix_mode;math_op<=command==8'h15||command==8'h16||command==8'h17 ? 14:8;
      return_state<=MATDONE;state<=MSTART;
     end
     8'h20:begin for(int c=0;c<3;c++)current_color[c]<={15'b0,parameter_word[5*c+:5],12'hfff};state<=FETCH;end
     8'h21:begin normal_state<=parameter_word[29:0];math_normal<=parameter_word[29:0];state<=NORMALSTART;end
     8'h22:begin raw_tex<=parameter_word;current_tex<=parameter_word;if(texture_param[31:30]==1)begin math_raw0<={32'b0,parameter_word,224'b0};math_tex<=1;math_op<=7;return_state<=NORMALTEX;state<=MSTART;end else state<=FETCH;end
     8'h23:begin current_vertex[0]<=op_parameter0[15:0];current_vertex[1]<=op_parameter0[31:16];current_vertex[2]<=op_parameter1[15:0];state<=VERTEX;end
     8'h24:begin for(int c=0;c<3;c++)current_vertex[c]<=16'($signed(parameter_word[10*c+:10]))<<<6;state<=VERTEX;end
     8'h25:begin current_vertex[0]<=parameter_word[15:0];current_vertex[1]<=parameter_word[31:16];state<=VERTEX;end
     8'h26:begin current_vertex[0]<=parameter_word[15:0];current_vertex[2]<=parameter_word[31:16];state<=VERTEX;end
     8'h27:begin current_vertex[1]<=parameter_word[15:0];current_vertex[2]<=parameter_word[31:16];state<=VERTEX;end
     8'h28:begin for(int c=0;c<3;c++)current_vertex[c]<=current_vertex[c]+16'($signed(parameter_word[10*c+:10]));state<=VERTEX;end
     8'h29:begin polygon_attr<=parameter_word;state<=FETCH;end
     8'h2a:begin texture_param<=parameter_word;state<=FETCH;end
     8'h2b:begin palette<=parameter_word[12:0];state<=FETCH;end
     8'h30:begin for(int c=0;c<3;c++)begin diffuse[c]<=parameter_word[5*c+:5];ambient[c]<=parameter_word[16+5*c+:5];if(parameter_word[15])current_color[c]<={15'b0,parameter_word[5*c+:5],12'hfff};end product_light<=0;product_kind<=0;product_channel<=0;products_one<=0;state<=PRECOMP;end
     8'h31:begin for(int c=0;c<3;c++)begin specular[c]<=parameter_word[5*c+:5];emission[c]<=parameter_word[16+5*c+:5];end lv_index<=0;state<=EMIWRITE;end
     8'h32:begin math_normal<=parameter_word[29:0];selected_light<=parameter_word[31:30];math_op<=9;return_state<=LVSAVE;state<=MSTART;end
     8'h33:begin for(int c=0;c<3;c++)light_rgb[parameter_word[31:30]][c]<=parameter_word[5*c+:5];products_one<=1;product_light<=parameter_word[31:30];product_kind<=0;product_channel<=0;state<=PRECOMP;end
     8'h34:begin shin_index<=0;state<=SHINWRITE;end
     8'h40:begin current_attr<=polygon_attr;poly_mode<=parameter_word[1:0];state<=LIGHTATTR;end
     8'h50:begin flush_attrs<=parameter_word[1:0];state<=SWAPWAIT;end
     8'h60:begin viewport_x<={1'b0,parameter_word[7:0]};viewport_y<=8'(8'd191-parameter_word[31:24]);viewport_width<=9'({1'b0,parameter_word[23:16]}-{1'b0,parameter_word[7:0]}+9'd1);viewport_height<=8'(parameter_word[31:24]-parameter_word[15:8]+8'd1);state<=FETCH;end
     8'h70:state<=BOXSET;
     8'h71:begin
      for(int c=0;c<3;c++)current_vertex[c]<=c==0?op_parameter0[15:0]:c==1?op_parameter0[31:16]:op_parameter1[15:0];
      math_raw0<={160'b0,32'd4096,32'($signed(op_parameter1[15:0])),32'($signed(op_parameter0[31:16])),32'($signed(op_parameter0[15:0]))};math_op<=12;math_tex<=0;return_state<=TESTRESULT;state<=MSTART;
     end
     8'h72:begin math_normal<=parameter_word[29:0];math_op<=13;return_state<=TESTRESULT;state<=MSTART;end
     default:state<=FETCH;
    endcase
    MATDONE:if(matrix_mode==2&&math_mode==1&&command!=8'h1b)begin math_mode<=2;state<=MSTART;end else state<=FETCH;
    LIGHTATTR:if(stage_in_ready)state<=FETCH;
    NORMALSTART:if(texture_param[31:30]==2)begin math_raw0<={32'b0,raw_tex,224'b0};math_tex<=2;math_op<=7;return_state<=NORMALTEX;state<=MSTART;end else state<=LIGHTWAIT;
    NORMALTEX:begin current_tex<=math_result[224+:32];state<=command==8'h21 ? LIGHTWAIT:FETCH;end
    LIGHTWAIT:if(!light_busy)state<=FETCH;
    LVSAVE:begin lv_index<=0;state<=LVWRITE;end
    LVWRITE:begin lv_index<=lv_index+1'b1;if(lv_index==3)state<=FETCH;end
    EMIWRITE:begin lv_index<=lv_index+1'b1;if(lv_index==3)begin products_one<=0;product_light<=0;product_kind<=0;product_channel<=0;state<=PRECOMP;end end
    PRECOMP:begin
     product_channel<=product_channel+1'b1;
     if(product_channel==2)begin product_channel<=0;product_kind<=product_kind+1'b1;
      if(product_kind==2)begin product_kind<=0;product_light<=product_light+1'b1;if(products_one||product_light==3)state<=FETCH;end
     end
    end
    SHINWRITE:begin shin_index<=shin_index+1'b1;if(shin_index==127)state<=FETCH;end
    VERTEX:begin
     math_raw0<={32'b0,(texture_param[31:30]==3?raw_tex:current_tex),current_color[2],current_color[1],current_color[0],32'd4096,32'(current_vertex[2]),32'(current_vertex[1]),32'(current_vertex[0])};
     math_op<=15;math_tex<=texture_param[31:30]==3?3:0;return_state<=VERTRESULT;state<=MSTART;
    end
    VERTRESULT:if(stage_in_ready)state<=FETCH;
    SWAPWAIT:if(swap_go&&backend_drained&&!s_draw)begin swap_ack<=1;state<=SORTSTART;end
    SORTSTART:begin sort_n<=npoly;sort_manual<=flush_attrs[0];sort_go<=1;npoly<=0;nvert<=0;last_strip<=0;state<=SORTWAIT;end
    SORTWAIT:if(!sort_busy&&!sort_go)state<=FETCH;
    MREAD:if(read_select>=25)begin read_value<=test_result[read_select-25];state<=MRDCAP;end else begin
     math_op<=11;math_mode<=read_select<16?0:2;math_word<=read_select<16?read_select[3:0]:4'(((read_select-16)/3)*4+(read_select-16)%3);return_state<=MREADRESULT;state<=MSTART;
    end
    MREADRESULT:begin read_value<=math_payload[31:0];state<=MRDCAP;end
    MRDCAP:state<=MRDACK;
    MRDACK:state<=FETCH;
    TESTRESULT:begin
     if(command==8'h71)for(int i=0;i<4;i++)test_result[i]<=math_result[32*i+:32];
     else begin test_result[4]<={math_result[32+:16],math_result[0+:16]};test_result[5]<={16'b0,math_result[64+:16]};end
     test_done<=1;state<=FETCH;
    end
    BOXSET:if(backend_drained)begin
     box_lo[0]<=op_parameter0[15:0];box_lo[1]<=op_parameter0[31:16];box_lo[2]<=op_parameter1[15:0];
     box_hi[0]<=op_parameter0[15:0]+op_parameter1[31:16];box_hi[1]<=op_parameter0[31:16]+op_parameter2[15:0];box_hi[2]<=op_parameter1[15:0]+op_parameter2[31:16];
     box_corner<=0;boxres<=0;state<=BOXVERT;
    end
    BOXVERT:begin
     math_raw0<={160'b0,32'd4096,32'($signed(box_corner>=4?box_hi[2]:box_lo[2])),32'($signed(box_corner==2||box_corner==3||box_corner==4||box_corner==7?box_hi[1]:box_lo[1])),32'($signed(box_corner==1||box_corner==2||box_corner==6||box_corner==7?box_hi[0]:box_lo[0]))};
     math_op<=12;math_tex<=0;return_state<=BOXRESULT;state<=MSTART;
    end
    BOXRESULT:begin box_corner<=box_corner+1'b1;if(box_corner==7)begin box_face<=0;box_index<=0;state<=BOXCOPYREAD;end else state<=BOXVERT;end
    BOXCOPYREAD:state<=BOXCOPYCAP;
    BOXCOPYCAP:begin box_index<=box_index+1'b1;if(box_index==3)begin poly_size<=4;state<=BOXCLIPSTART;end else state<=BOXCOPYREAD;end
    BOXCLIPSTART:state<=BOXCLIPWAIT;
    BOXCLIPWAIT:if(clip_done)state<=BOXCLIPRESULT;
    BOXCLIPRESULT:if(clip_count!=0||clip_overflow)begin boxres<=1;state<=BOXDONE;end else if(box_face==5)state<=BOXDONE;else begin box_face<=box_face+1'b1;box_index<=0;state<=BOXCOPYREAD;end
    BOXDONE:begin test_done<=1;state<=FETCH;end
    default:state<=FETCH;
   endcase
   case(pstate)
    FETCH:if(stage_out_valid)begin
     p_zerodot<=stage_out.zero_dot;p_flush<=stage_out.flush;p_mode<=stage_out.mode;
     p_vheight<=stage_out.height;p_vwidth<=stage_out.width;p_vy<=stage_out.y;p_vx<=stage_out.x;
     p_palette<=stage_out.tex_palette;p_texture<=stage_out.texture;p_attr<=stage_out.attr;
     if(stage_out.begin_event)begin primitive_count<=0;strip_odd<=0;last_strip<=0;
      if(PRIM_POOL)begin prim_valid<=0;for(int i=0;i<4;i++)prim_id[i]<=2'(i);end
     end
     else begin
      if(PRIM_POOL)prim_valid[prim_id[primitive_count[1:0]]]<=1;else prim_v[primitive_count[1:0]]<=stage_out.raw;
      primitive_count<=primitive_count+1'b1;pstate<=PRIMROTATE;end
    end
    MSTART:if(p_ready)pstate<=MWAIT;
    MWAIT:if(p_done)pstate<=preturn_state;
    PRIMROTATE:if(primitive_count==(p_mode[0]?4:3))begin
     if(p_mode==2&&strip_odd)begin
      if(PRIM_POOL)begin prim_id[0]<=prim_id[1];prim_id[1]<=prim_id[0];end
      else begin prim_v[0]<=prim_v[1];prim_v[1]<=prim_v[0];end
     end
     if(p_mode==3)begin
      if(PRIM_POOL)begin prim_id[2]<=prim_id[3];prim_id[3]<=prim_id[2];end
      else begin prim_v[2]<=prim_v[3];prim_v[3]<=prim_v[2];end
     end
     if(PRIM_POOL)p_raw0<=pool_q;
     poly_size<=p_mode[0]?4:3;pstate<=CULLSTART;
    end else pstate<=FETCH;
    CULLSTART:begin
     if(PRIM_POOL)p_raw1<=pool_q;else begin p_raw0<=prim_v[0];p_raw1<=prim_v[1];p_raw2<=prim_v[2];end
     p_op<=2;preturn_state<=CULLRESULT;pstate<=MSTART;end
    CULLRESULT:if((p_dot<0&&!p_attr[7])||(p_dot>0&&!p_attr[6]))begin last_strip<=0;oc_valid<=1;oc_rej<=1;oc_quad<=0;pstate<=POLYADVANCE;end else begin
     facing<=p_dot<=0;reuse_two<=p_mode[1]&&last_strip&&last_size==(p_mode[0]?4:3);reuse_phase<=0;cursor<=0;
     old_id[0]<=p_mode==3?3:strip_odd?2:0;old_id[1]<=p_mode==3?2:strip_odd?1:2;
     combined_outcode<=0;was_clipped<=0;pstate<=PCOPY;
    end
    PCOPY:if(cursor==poly_size)begin cursor<=0;pstate<=combined_outcode==0?WSCANREAD:CLIPSTART;poly_wsize<=0;end
     else if(reuse_two&&cursor<2)begin reuse_phase<=0;pstate<=PCOPYREAD;end
     else begin combined_outcode<=combined_outcode|outcode(PRIM_POOL?pool_q:prim_v[cursor[1:0]]);cursor<=cursor+1'b1;end
    PCOPYREAD:pstate<=PCOPYCAP;
    PCOPYCAP:if(!reuse_phase)begin combined_outcode<=combined_outcode|outcode(pool_q);reuse_phase<=1;pstate<=PCOPYREAD;end
     else begin reused_payload[cursor[0]]<=pool_q[127:0];cursor<=cursor+1'b1;reuse_phase<=0;pstate<=PCOPY;end
    CLIPSTART:pstate<=CLIPWAIT;
    CLIPWAIT:if(clip_done)pstate<=CLIPRESULT;
    CLIPRESULT:if(clip_count==0||clip_overflow)begin last_strip<=0;oc_valid<=1;oc_rej<=1;oc_quad<=0;pstate<=POLYADVANCE;end else begin poly_size<=clip_count;cursor<=0;poly_wsize<=0;pstate<=WSCANREAD;end
    WSCANREAD:pstate<=WSCANCAP;
    WSCANCAP:begin
     if(wbits(pool_q[96+:24])>poly_wsize)poly_wsize<=wbits(pool_q[96+:24]);was_clipped<=was_clipped||pool_q[272];
     cursor<=cursor+1'b1;if(cursor+1'b1==poly_size)begin cursor<=0;ytop<=192;ybot<=0;xbot<=0;vtop<=0;vbot<=0;all_same<=1;all_behind<=1;poly_degenerate<=0;pstate<=FIN2?FINPIPE:FINREAD;fp_issue<=0;fp_retired<=0;fp_read_phase<=0;fp_retire_phase<=0;fp_epoch<=fp_epoch+1'b1;end else pstate<=WSCANREAD;
    end
    FINREAD:pstate<=FINCAP;
    FINCAP:begin p_raw0<=pool_q;p_op<=1;preturn_state<=FINRESULT;pstate<=MSTART;end
    FINRESULT:begin
     finished_payload<=actual_payload;
     if(actual_payload[9+:8]<ytop)begin ytop<=actual_payload[9+:8];vtop<=cursor;end
     if(actual_payload[9+:8]>ybot||(actual_payload[9+:8]==ybot&&actual_payload[0+:9]>xbot))begin ybot<=actual_payload[9+:8];xbot<=actual_payload[0+:9];vbot<=cursor;end
     if(cursor==0)first_xy<=actual_payload[16:0];else all_same<=all_same&&first_xy==actual_payload[16:0];
     all_behind<=all_behind&&p_result[96+:24]>p_zerodot;poly_degenerate<=poly_degenerate||p_result[96+:24]==0;pstate<=FINRAW;
    end
    FINRAW:pstate<=FINPAY;
    FINPAY:begin cursor<=cursor+1'b1;pstate<=cursor+1'b1==poly_size?POLYCHECK:FINREAD;end
    FINPIPE:begin
     if(!fp_read_phase&&fp_issue<poly_size&&fp_req_ready)fp_read_phase<=1;
     if(fp_req_valid&&fp_req_ready)begin fp_read_phase<=0;fp_issue<=fp_issue+1'b1;end
     if(fp_out_valid)case(fp_retire_phase)
      0:begin
       finished_payload<=fp_actual_payload;
       if(fp_actual_payload[9+:8]<ytop)begin ytop<=fp_actual_payload[9+:8];vtop<=fp_out_index;end
       if(fp_actual_payload[9+:8]>ybot||(fp_actual_payload[9+:8]==ybot&&fp_actual_payload[0+:9]>xbot))begin ybot<=fp_actual_payload[9+:8];xbot<=fp_actual_payload[0+:9];vbot<=fp_out_index;end
       if(fp_out_index==0)first_xy<=fp_actual_payload[16:0];else all_same<=all_same&&first_xy==fp_actual_payload[16:0];
       all_behind<=all_behind&&fp_out_raw[96+:24]>p_zerodot;poly_degenerate<=poly_degenerate||fp_out_raw[96+:24]==0;fp_retire_phase<=1;
      end
      1:fp_retire_phase<=2;
      2:begin fp_retired<=fp_retired+1'b1;fp_retire_phase<=0;if(fp_out_index+1'b1==poly_size)begin cursor<=0;pstate<=POLYCHECK;end end
      default:fp_retire_phase<=0;
     endcase
    end
    POLYCHECK:if(!p_attr[13]&&all_same&&all_behind)begin last_strip<=0;oc_valid<=1;oc_rej<=1;oc_quad<=0;pstate<=POLYADVANCE;end
     else if(npoly>=2048||nvert+13'(poly_size)>6144)begin ovf_set<=1;last_strip<=0;oc_valid<=1;oc_rej<=1;oc_quad<=0;pstate<=POLYADVANCE;end
     else begin
      poly_index<=npoly[10:0];npoly<=npoly+1'b1;nvert<=nvert+13'(poly_size)-(reuse_two&&!was_clipped?13'd2:13'd0);
      oc_valid<=1;oc_rej<=0;oc_quad<=poly_size==4;pstate<=HEADER;
     end
    HEADER:begin header_payload<={20'b0,(poly_degenerate||ybot>192),p_flush[1],facing,ybot,ytop,vbot,vtop,poly_size,p_palette,p_texture,p_attr};pstate<=SENDHEAD;end
    SENDHEAD:if(adapter_valid&&adapter_ready)begin cursor<=0;pstate<=SENDREAD;end
    SENDREAD:pstate<=SENDCAP;
    SENDCAP:begin finished_payload<=pool_q[127:0];pstate<=SENDVERT;end
    SENDVERT:if(adapter_valid&&adapter_ready)begin cursor<=cursor+1'b1;pstate<=cursor+1'b1==poly_size?POLYEND:SENDREAD;end
    POLYEND:begin
     ks_we<=1;ks_idx<=poly_index;ks_key<={((p_texture[28:26]==1)||(p_texture[28:26]==6)||(p_attr[20:16]>0&&p_attr[20:16]<31)),ybot,ytop};
     last_strip<=p_mode[1]&&!was_clipped&&poly_size==(p_mode[0]?4:3);last_size<=poly_size;cursor<=0;
     pstate<=p_mode[1]&&!was_clipped&&poly_size==(p_mode[0]?4:3)?CACHE_RREAD:POLYADVANCE;
    end
    CACHE_RREAD:pstate<=CACHE_RAW;
    CACHE_RAW:pstate<=CACHE_PREAD;
    CACHE_PREAD:pstate<=CACHE_PAY;
    CACHE_PAY:begin cursor<=cursor+1'b1;pstate<=cursor+1'b1==poly_size?POLYADVANCE:CACHE_RREAD;end
    POLYADVANCE:begin
     if(p_mode==2)begin
      primitive_count<=2;
      if(PRIM_POOL)begin
       if(strip_odd)begin prim_id[1]<=prim_id[2];prim_id[2]<=prim_id[1];end
       else begin prim_id[0]<=prim_id[1];prim_id[1]<=prim_id[2];prim_id[2]<=prim_id[0];end
      end else if(strip_odd)prim_v[1]<=prim_v[2];else begin prim_v[0]<=prim_v[1];prim_v[1]<=prim_v[2];end
      strip_odd<=!strip_odd;
     end else if(p_mode==3)begin
      primitive_count<=2;
      if(PRIM_POOL)begin prim_id[0]<=prim_id[3];prim_id[1]<=prim_id[2];prim_id[2]<=prim_id[0];prim_id[3]<=prim_id[1];end
      else begin prim_v[0]<=prim_v[3];prim_v[1]<=prim_v[2];end
     end
     else primitive_count<=0;pstate<=FETCH;
    end
    default:pstate<=FETCH;
   endcase
  end
 end
endmodule
