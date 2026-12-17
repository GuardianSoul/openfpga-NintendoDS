#!/usr/bin/env python3
"""Private default-off whole-front candidate from exact placed3720 source."""
from pathlib import Path
import json,hashlib,shutil,subprocess
W=Path(__file__).resolve().parents[3];B=W/'build/raster-context-service-34';S=B/'placed-control';C=B/'candidate';C.mkdir(exist_ok=True)
assert not(B/'source-FROZEN.json').exists(),'frozen source: do not overwrite'
h=lambda b:hashlib.sha256(b).hexdigest()
s=(S/'gpu3d_front.sv').read_text();edits=[]
def edit(a,b):
 global s
 assert s.count(a)==1,(a[:160],s.count(a));s=s.replace(a,b,1);edits.append(dict(before=a,after=b))
edit('module gpu3d_front #(\n','module gpu3d_front #(\n    parameter bit CONTEXT_STORE = 0,\n')
edit('    // ---------------- banks (input stage -> edge units) ----------------', '''    wire [78:0] ctx_ar;
    wire [94:0] ctx_hr;
    wire [106:0] ctx_left,ctx_right;
    // ---------------- banks (input stage -> edge units) ----------------''')
edit('    generate if (PP2) begin : g_arp','    generate if (CONTEXT_STORE) begin : g_ctx_ar\n        assign ar_q=ctx_ar;\n    end else if (PP2) begin : g_arp')
edit('    if (HDR_M10K) begin : g_hdr_m10k','    if (CONTEXT_STORE) begin : g_ctx_hdr\n        assign hr_q=ctx_hr;\n    end else if (HDR_M10K) begin : g_hdr_m10k')
edit('        if (AVM_M10K && QR && !PP2) begin : g_m10k1','''        if (CONTEXT_STORE) begin : g_ctx_er
            assign er_n=ctx_left;assign er_rr=ctx_right;
        end else if (AVM_M10K && QR && !PP2) begin : g_m10k1''')
edit('        if (PP2) begin : g_avp','''        if (CONTEXT_STORE) begin : g_context
            gpu3d_context_service service(
                .clk,.rst,.hdr_we(hr_we),.hdr_index(h_w),.hdr_data(hr_wd),
                .early_we(a_ho_v),.early_index({a_ph==2'd3,(a_ph==2'd3) ? rr_wp : e_wp}),.early_data(a_res),.early_xmaj(u_xmaj),
                .stage2_xmaj(ub_xmaj),.stage2_xlen(ub_xlen),.stage2_ylen(ub_ylen),
                .item_we(av_we),.item_index(av_wa),.item_side(b_side),.item_data(b_it_v),
                .late_we(b_done),.late_index({b_side,b_side?rr_wp:e_wp}),.late_data({r_xcovinc,r_vbx,r_w,r_z,r_rt}),
                .phase(ss),.take(s_take),.ep_second(ep_k),.sw,.sp_sw,.right_ready(rp||e_res),
                .left_index(e_rp),.next_index(e_rn),.av_index(av_rp),.header_next(h_e),.header_current(h_s),.attr_index(at_k),
                .current_stage1(ctx_ar),.header(ctx_hr),.left_primary(ctx_left),.right_primary(ctx_right),
                .eps(eps_q),.av_left(avl_q),.av_right(avr_q));
        end else if (PP2) begin : g_avp''')
edit('    wire  [15:0] ew0 = (QR && !PP2 && AVM_M10K) ? ew0_q : e_w[0];','    wire  [15:0] ew0 = CONTEXT_STORE ? e_w[0] : (QR && !PP2 && AVM_M10K) ? ew0_q : e_w[0];')
edit('    wire  [23:0] ez0 = (QR && !PP2 && AVM_M10K) ? ez0_q : e_z[0];','    wire  [23:0] ez0 = CONTEXT_STORE ? e_z[0] : (QR && !PP2 && AVM_M10K) ? ez0_q : e_z[0];')
edit('    wire  [9:0]  ec0 = (QR && !PP2 && AVM_M10K) ? ec0_q : e_xcovinc[0];','    wire  [9:0]  ec0 = CONTEXT_STORE ? e_xcovinc[0] : (QR && !PP2 && AVM_M10K) ? ec0_q : e_xcovinc[0];')
edit('    always_ff @(posedge clk) if (ss == SS_FILL) begin ew0_q <= e_w[0]; ez0_q <= e_z[0]; ec0_q <= e_xcovinc[0]; end','    always_ff @(posedge clk) if (!CONTEXT_STORE && ss == SS_FILL) begin ew0_q <= e_w[0]; ez0_q <= e_z[0]; ec0_q <= e_xcovinc[0]; end')
# All copied old branches survive verbatim, default0. This opt-in requires
# exact current EP2/FDB layout, not an implicit fallback or feature deletion.
edit('    wire [78:0] ctx_ar;','''    initial if(CONTEXT_STORE && (!EP2||!FDB||EDGE2||ER_M10K||!HDR_M10K||!AVM_M10K||AVS_M10K!=2||!DS_LIN17||!DS_LINZ))
        $fatal(1,"CONTEXT_PROFILE");
    wire [78:0] ctx_ar;''')
rev=s
for e in reversed(edits):rev=rev.replace(e['after'],e['before'],1)
assert rev==(S/'gpu3d_front.sv').read_text()
(C/'gpu3d_front.sv').write_text(s)
r=(S/'gpu3d_raster.sv').read_text();r=r.replace('module gpu3d_raster #(\n','module gpu3d_raster #(\n    parameter bit CONTEXT_STORE=0,\n',1).replace('    gpu3d_front #(','    gpu3d_front #(.CONTEXT_STORE(CONTEXT_STORE),',1);assert '.CONTEXT_STORE(CONTEXT_STORE)'in r
(C/'gpu3d_raster.sv').write_text(r)
for p in S.glob('*.sv'):
 if p.name not in ['gpu3d_front.sv','gpu3d_raster.sv']:shutil.copyfile(p,C/p.name)
shutil.copyfile(W/'sim/gpu3d/context_service/rtl/gpu3d_context_service.sv',C/'gpu3d_context_service.sv')
(C/'front_original.sv').write_text((S/'gpu3d_front.sv').read_text().replace('module gpu3d_front #(','module front_original #(',1))
(C/'raster_original.sv').write_text((S/'gpu3d_raster.sv').read_text().replace('module gpu3d_raster #(','module raster_original #(',1).replace('    gpu3d_front #(','    front_original #(',1))
(B/'adaptation.json').write_text(json.dumps(dict(placed_before=h((S/'gpu3d_front.sv').read_bytes()),default=0,reversal_exact=True,front_edits=edits,candidate_files={p.name:h(p.read_bytes())for p in C.glob('*.sv')}),indent=2)+'\n')
print(json.dumps(dict(prepared=True,front_reversal=True,files=len(list(C.glob('*.sv'))))))
