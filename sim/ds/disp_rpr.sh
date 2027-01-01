#!/bin/bash
# nds_disp RPR (the affine reference points in u_pr), WYR (the windows' Y bytes in u_pr), SWR / WXR (the rest of the state words) and gpu2d_bg LAD
# (the look-ahead without registers of its own) and gpu2d_obj RMP, ORW and OBW, 2026-12-31:
#   disp_rpr.sh BUILD_DIR [REF] [PART...]      parts: off rp rprule wy wyrule both bothrule lnc swr wx wxrule lad prd prdrule prdhit pal card ds late edge mut
#                                              mut2 mut3 mut4 mut5 rmp mut6 orw mut7 obw obwlim mut8 (all without one)
# off      both switches off = REF, clock for clock, as the card is set, with the defaults and without AR_RAM
# rp, wy, both   on = REF, clock for clock, with the writes left out that RPR / WYR treat otherwise on purpose (tb_disp_eq --rpr, --wyr)
# *rule    on, every write at every time, against the rule in registers (tb_disp_eq_top TB_RPR, TB_WYR)
# lnc      LNC (the drawn line's number once) on = REF, clock for clock, every write at every time
# swr      RPR + WYR + SWR = RPR + WYR (this tree both), clock for clock, every write at every time; then the same with display captures
# wx       WXR on = without it (this tree both), clock for clock, no WIN0H / WIN1H write while a line is drawn; wxrule: every write, against the rule
# lad      LAD on = without it (this tree both), clock for clock, every write at every time; then with display captures; then with affine layers in their maps
# pal      gpu2d PALH (both palettes read 16 bits wide) on = without it (this tree both, all switches on), clock for clock, all at every time
#          palhit: the same with many palette writes to the word an engine reads in that clock (a read then gives the old color)
# prd      PRD (the CPU reads its registers from u_pr) on = without it, clock for clock, no such read while the sequencer may want the port;
#          prdrule: every access at every time, every state word, every word read and the reference points against the rule
#          prdhit: the same with a CPU read in every second or third clock the sequencer works (prdrule has about 110 in 3 million clocks)
# card     exactly the card's set (all of them but LAD, with LNC): the runs of prd and prdrule once more, and with affine layers in their maps
# rmp      gpu2d_obj RMP (the prefetch scan in the drawing pipeline's address path) on = without it, every memory request on every clock with it
# orw      gpu2d_obj ORW (an ordinary OBJ's row through the rotated ones' row path) and RMP on = without them, as rmp
# obw      gpu2d_obj OBW (the work limit, the right edge and a rotated OBJ's offsets after the scan's clock), ORW and RMP on = without them, as rmp
# obwlim   the same with many large OBJs on the lines drawn (tb_disp_eq --crowd): the work limit ends lines, which the random OBJs of the other parts never reach
# ds       BG2X written at 15 times of a line: with RPR the lines show what the DS shows (tb_disp_rpr.cpp), without it some do not; the same lines
# late     (after ds, its builds) a line whose registers load around the next line's start, where a window opens: right with WYR, wrong without
# edge     (after ds, its builds) WIN0H written at many times of a line: what the line leaves behind is by the edges it was drawn with (WXR)
# mut      planted bugs, each of which one of the runs above must catch
# A build takes 400 MB, so all runs share the folder BUILD_DIR/run and all planted bugs BUILD_DIR/mut (under 3 GB together)
# Env: VERILATOR (default tools/verilator-locked), CYC (clocks a seed, 3,000,000), SEEDS ("1 2"), J (build jobs, 4); for the planted bugs MSEEDS (1), ONLY (one name)
B=$1; REF=${2:-75cbe14c5}; shift; shift 2>/dev/null
PARTS=${*:-off rp rprule wy wyrule both bothrule lnc swr wx wxrule lad prd prdrule prdhit pal card ds late edge mut mut2 mut3 mut4 mut5 rmp mut6 orw mut7 obw obwlim mut8}
V=${VERILATOR:-tools/verilator-locked}
export EQ_J=${J:-4} EQ_CYCLES=${CYC:-3000000} EQ_SEEDS=${SEEDS:-1 2}
R="+define+TB_RPR"; W="+define+TB_WYR"; S="$R $W +define+TB_SWR"; X="$S +define+TB_WXR"; L="$X +define+TB_LAD"; P="$L +define+TB_PRD"; H="$P +define+TB_PALH"; C="$X +define+TB_LNC +define+TB_PRD +define+TB_PALH"; M="$C +define+TB_RMP"; O="$M +define+TB_ORW"; Q="$O +define+TB_OBW"
bad=0; declare -A BASE
one() {      # NAME DEFS ARGS SELF [ROOT] [DEFS of the version compared with, SELF]: disp_eq.sh on the card's settings; prints its lines
  EQ_CFGS=full EQ_VDEF="$2" EQ_ODEF="$([ -n "$4" ] && echo "${6:-$2}")" EQ_ARGS="$3" EQ_SELF=$4 nice -n 19 sh sim/ds/disp_eq.sh $V $B/$1 $REF ${5:-.}     # ($1: run or mut)
}
say() { local n=$1 o r; shift; o=$(one run "$@"); r=$?; echo "$n: $([ $r = 0 ] && echo PASS || echo FAIL)"; echo "$o" | cut -c1-640 | sed 's/^/    /'; [ $r = 0 ] || bad=1; }
for p in $PARTS; do case $p in
  off) o=$(EQ_CFGS="full rel def noar" nice -n 19 sh sim/ds/disp_eq.sh $V $B/run $REF); r=$?
       echo "off: $([ $r = 0 ] && echo PASS || echo FAIL)"; echo "$o" | cut -c1-330 | sed 's/^/    /'; [ $r = 0 ] || bad=1 ;;
  rp)       say rp "$R" "--rpr" ;;
  rprule)   say rprule "$R" "" 1 ;;
  wy)       say wy "$W" "--wyr" ;;
  wyrule)   say wyrule "$W" "" 1 ;;
  both)     say both "$R $W" "--rpr --wyr" ;;
  bothrule) say bothrule "$R $W" "" 1 ;;
  lnc)      say lnc "+define+TB_LNC" "" ;;
  swr)      say swr "$S" "--rst 400000" 1 . "$R $W"; say swrcap "$S" "--cap" 1 . "$R $W" ;;
  wx)       say wx "$X" "--wxr" 1 . "$S" ;;
  wxrule)   say wxrule "$X" "" 1 ;;
  lad)      say lad "$L" "--rst 400000" 1 . "$X"; say ladcap "$L" "--cap" 1 . "$X"; say ladaff "$L" "--aff --rst 400000" 1 . "$X" ;;
  prd)      say prd "$P" "--prd --rst 400000" 1 . "$L" ;;
  pal)      say pal "$H" "--rst 400000" 1 . "$P"; say palhit "$H" "--palhit --rst 400000" 1 . "$P"; say palhitaff "$H" "--palhit --aff --rst 400000" 1 . "$P" ;;
  rmp)      say rmp "$M" "--rst 400000" 1 . "$C"; say rmpfew "$M" "--few --rst 400000" 1 . "$C"; say rmpcap "$M" "--cap" 1 . "$C"; say rmpaff "$M" "--aff --rst 400000" 1 . "$C" ;;
  orw)      say orw "$O" "--rst 400000" 1 . "$C"; say orwfew "$O" "--few --rst 400000" 1 . "$C"; say orwcap "$O" "--cap" 1 . "$C"; say orwaff "$O" "--aff --rst 400000" 1 . "$C" ;;
  obwlim)   say obwlim "$Q" "--crowd --rst 400000" 1 . "$C"; say obwlimaff "$Q" "--crowd --aff --rst 400000" 1 . "$C" ;;
  obw)      say obw "$Q" "--rst 400000" 1 . "$C"; say obwfew "$Q" "--few --rst 400000" 1 . "$C"; say obwcap "$Q" "--cap" 1 . "$C"; say obwaff "$Q" "--aff --rst 400000" 1 . "$C" ;;
  prdrule)  say prdrule "$P" "--rst 400000" 1; say prdcap "$P" "--cap" 1 ;;
  prdhit)   say prdhit "$P" "--prhit --rst 400000" 1; say prdhitcap "$P" "--prhit --cap" 1; say prdhitaff "$P" "--prhit --aff --rst 400000" 1 ;;
  card)     say card "$C" "--prd --rst 400000" 1 . "$X"; say cardaff "$C" "--prd --aff --rst 400000" 1 . "$X"; say cardrule "$C" "--rst 400000" 1; say cardcap "$C" "--cap" 1 ;;
  ds) for x in 0 1; do d=$B/ds$x; mkdir -p $d
        nice -n 19 $V --cc --exe --build -j $EQ_J -O3 --x-assign fast --x-initial fast -Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-CASEINCOMPLETE \
          --top-module tb_disp_eq_top --prefix Vrpr -Mdir $d +define+TB_FULL $([ $x = 1 ] && echo $X +define+TB_LNC) -GTAG_MLAB=1 -GOAM_CPU=1 -GTEX_IDXW=7 -GHURRY_AT=1 \
          rtl/gpu2d/gpu2d_pkg.sv rtl/ds/nds_ram.sv rtl/gpu2d/gpu2d_ram.sv rtl/gpu2d/gpu2d_cache.sv rtl/gpu2d/gpu2d_bg.sv rtl/gpu2d/gpu2d_obj.sv rtl/gpu2d/gpu2d.sv \
          rtl/ds/nds_disp_refs.sv rtl/ds/nds_disp.sv sim/ds/tb_disp_eq_top.sv $(realpath sim/ds/tb_disp_rpr.cpp) -o tb_disp_rpr > $d.log 2>&1 || { /usr/bin/grep rror $d.log | head -5; bad=1; }
        $d/tb_disp_rpr > $d.txt; done
      f() { sed -E 's/^(ok |BAD) //; s/, [0-9a-f]+ then [0-9a-f]+; (DS|GBATEK) .*//' $1 | /usr/bin/grep engine; }     # the case and the line it shows on
      b=$(tail -n 1 $B/ds1.txt); [ -s $B/ds0.txt ] && cmp -s <(f $B/ds0.txt) <(f $B/ds1.txt) && l="on the same lines" || l="ON OTHER LINES"
      echo "ds: without RPR $(tail -n 1 $B/ds0.txt); with RPR $b; $l"; case "$b $l" in PASS*"on the same lines") ;; *) bad=1 ;; esac
      /usr/bin/grep "^BAD" $B/ds0.txt | sed 's/^/    without: /' | head -12 ;;
  late) $B/ds0/tb_disp_rpr late > $B/late0.txt; $B/ds1/tb_disp_rpr late > $B/late1.txt; b=$(tail -n 1 $B/late1.txt)
      echo "late: $b; with WYR $(head -n 1 $B/late1.txt | sed 's/^late: //')"; echo "    without: $(tail -n 1 $B/late0.txt); $(head -n 1 $B/late0.txt | sed 's/^late: //')"
      [ "$b" = PASS ] || bad=1 ;;
  edge) $B/ds0/tb_disp_rpr edge > $B/edge0.txt; $B/ds1/tb_disp_rpr edge > $B/edge1.txt; b=$(tail -n 1 $B/edge1.txt)
      echo "edge: $b; with WXR $(head -n 1 $B/edge1.txt | sed 's/^edge: //')"; echo "    without: $(tail -n 1 $B/edge0.txt); $(head -n 1 $B/edge0.txt | sed 's/^edge: //')"
      [ "$b" = PASS ] || bad=1 ;;
  mut|mut2|mut3|mut4|mut5|mut6|mut7|mut8)
    export EQ_SEEDS=${MSEEDS:-1}
    m() {    # NAME RUN(rule|eq|self) DEFS OLD NEW [ARGS] [FILE] [DEFS of the version compared with]: the tree with OLD (exactly once in FILE, nds_disp.sv) replaced
      [ -z "$ONLY" ] || [ "$ONLY" = "$1" ] || return 0
      local out d=$B/mut; mkdir -p $d/src/rtl/gpu2d $d/src/rtl/ds; cp rtl/gpu2d/*.sv $d/src/rtl/gpu2d/; cp rtl/ds/nds_ram.sv rtl/ds/nds_disp_refs.sv rtl/ds/nds_disp.sv $d/src/rtl/ds/
      python3 -c 'import sys; p,o,n=sys.argv[1:]; s=open(p).read(); assert s.count(o)==1,(s.count(o),o); open(p,"w").write(s.replace(o,n))' $d/src/${7:-rtl/ds/nds_disp.sv} "$4" "$5" || { echo "$1: the text to change is not there once"; bad=1; return; }
      local a=""; [ $2 = rule ] || a="$6"
      local k="$2|$3|$a|$8"           # what the tree without a planted bug does in the same run: it must pass, or "caught" says nothing
      if [ -z "${BASE[$k]:-}" ]; then BASE[$k]=1; one mut "$3" "$a" "$([ $2 = eq ] || echo 1)" . "$8" > /dev/null || { echo "$p: FAILS WITHOUT A PLANTED BUG TOO ($2 $a)"; bad=1; }; fi
      if o=$(one mut "$3" "$a" "$([ $2 = eq ] || echo 1)" $d/src "$8"); then echo "mut $1: NOT CAUGHT"; [ -z "$ONLY" ] || echo "$o"; bad=1; return; fi
      out=$o; o=$(echo "$out" | /usr/bin/grep -oE "[1-9][0-9]* (off the rule|wrong|mismatches)|cycle [0-9]+: [a-z0-9_]+ old|gpu2d_bg LAD: [a-zA-Z0-9]+" | sort -u | head -4 | tr '\n' ',' | sed 's/,$//; s/ old/ differs/g')
      if [ -n "$o" ]; then echo "mut $1: caught ($o)"; return; fi
      o=$(echo "$out" | /usr/bin/grep -oE "nds_disp( [A-Z]+)?: .{0,70}" | head -1)                       # (the unit's own simulation check stops a run at its first hit)
      if [ -n "$o" ]; then echo "mut $1: caught by the unit's own check ($o)"; else echo "mut $1: THE RUN FAILED WITHOUT A DIFFERENCE: $(echo "$out" | cut -c1-300)"; bad=1; fi     # (a build error, say)
    }
    if [ $p = mut6 ]; then      # RMP: M NAME OLD NEW. (rmp_step and rmp_look leave the picture right and ask for other blocks)
      M() { m $1 self "$M +define+G2D_RMP_NOCHECK" "$2" "$3" "$FEW--rst 400000" rtl/gpu2d/gpu2d_obj.sv "$C"; }
      M rmp_step "o_xo + {3'd0, xpp && o_bmp, xpp && !o_bmp, 2'd0, !xpp}" "o_xo + {4'd0, xpp, 2'd0, !xpp}"
      M rmp_look "pf_cb = RMP ? t_cur : pf_cblk" "pf_cb = RMP ? t_ablk : pf_cblk"
      M rmp_mask "(p0_a & (RMP ? o_mask_n : o_mask))" "(p0_a & (RMP ? 18'h3FFFF : o_mask))"
      M rmp_flip "o_xo <= 8'd0; o_xflip <= 1'b0; o_aff <= 1'b0;" "o_xo <= 8'd0; o_aff <= 1'b0;"
      M rmp_aff "o_xo <= 8'd0; o_xflip <= 1'b0; o_aff <= 1'b0;" "o_xo <= 8'd0; o_xflip <= 1'b0;"
      M rmp_col "o_bpp8 <= a0[13]; o_xo <= 8'd0; o_xflip" "o_bpp8 <= a0[13]; o_xflip"
      FEW="--few " M rmp_base "if (RMP && !ORW) o_base <= e_base;" "if (RMP && !ORW && !p_last) o_base <= e_base;"
      M rmp_clear "if (RMP) o_sx <= 8'd0;" "if (RMP && !eng) o_sx <= 8'd0;"
      continue
    fi
    if [ $p = mut7 ]; then      # ORW: O NAME OLD NEW. (orw_order and orw_block ask for other blocks and leave the picture right)
      O() { m $1 self "$O +define+G2D_RMP_NOCHECK" "$2" "$3" "--rst 400000" rtl/gpu2d/gpu2d_obj.sv "$C"; }
      O orw_flip "\$signed({7'd0, yp, 8'd0})" "\$signed({7'd0, e_ypos, 8'd0})"
      O orw_row "(ORW || o_aff ? arow : 18'd0)" "(o_aff ? arow : 18'd0)"
      O orw_line8 "p0_off = {12'd0, o_ry[10:8], 3'd0} | {7'd0, xq[7:3], 6'd0}" "p0_off = {13'd0, o_ry[9:8], 3'd0} | {7'd0, xq[7:3], 6'd0}"
      O orw_line4 "p0_off = {13'd0, o_ry[10:8], 2'd0} | {8'd0, xq[7:3], 5'd0}" "p0_off = {14'd0, o_ry[9:8], 2'd0} | {8'd0, xq[7:3], 5'd0}"
      O orw_order "o_xflip <= os == O_SCAN && !e_type[0] && a1[12];" "o_xflip <= !e_type[0] && a1[12];"
      O orw_block ": p0_a[4] ? o_w[6:4] :" ": p0_a[4] && !o_w[4] ? o_w[6:4] :"
      O orw_bmp1d "o_ysh <= e_bmp ? (st.dispcnt[6] ? 3'({1'b0, wl[1:0]} + 3'd2)" "o_ysh <= e_bmp ? (st.dispcnt[6] ? 3'({1'b0, wl[1:0]} + 3'd1)"
      O orw_bmp2d "(st.dispcnt[5] ? 3'd7 : 3'd6))
                               :" "3'd6)
                               :"
      O orw_base "o_base <= e_bmp ? bb : tb << 5;" "o_base <= e_bmp ? bb : {tb[17:1], 1'b0} << 5;"
      O orw_left "o_xo <= os == O_SCAN && e_xpos[9] ? e_xneg : 8'd0;" "o_xo <= e_xpos[9] ? e_xneg : 8'd0;"
      continue
    fi
    if [ $p = mut8 ]; then      # OBW: Q NAME OLD NEW
      Q() { m $1 self "$Q +define+G2D_RMP_NOCHECK" "$2" "$3" "${CROWD---crowd} --rst 400000" rtl/gpu2d/gpu2d_obj.sv "$C"; }
      Q obw_ten "{5'd0, b_k0, 3'd2}" "{5'd0, b_k0, 3'd0}"
      Q obw_field "b_k1 ? {o_xend, 1'b0}" "b_k1 ? {1'b0, o_xend}"
      Q obw_pix ": {1'b0, work_left[11:1]};" ": work_left;"
      Q obw_cut "!(b_pix[4] && |o_xend[4:3])" "!(b_pix[4] && o_xend[3])"
      CROWD= Q obw_edge "&& !(OBW && o_sx8);" ";"
      CROWD= Q obw_dbl "o_dbl <= e_type[1];" "o_dbl <= 1'b0;"
      CROWD= Q obw_half "!(|(m_v[6:2] & m_hb))" "!(|(m_v[6:3] & m_hb[6:3]))"
      CROWD= Q obw_center "(OBW && o_k == 3'd4 ?" "(OBW && o_k == 3'd4 && !o_dbl ?"
      Q obw_two "(os == O_SCAN && e_type == 2'd2 || os == O_BASE" "(os == O_BASE"
      Q obw_sat "work_left <= b_left[12] ? 12'd0 : b_left[11:0];" "work_left <= b_left[11:0];"
      continue
    fi
    if [ $p = mut5 ]; then
      s() { m "$1" self "$H" "$2" "$3" "$A--rst 400000" rtl/gpu2d/$4.sv "$P"; }
      s pl_half "pal_rh    = palidx[0];" "pal_rh    = 1'b0;" gpu2d_obj
      s pl_back "pal_rh    = js != J_INIT && s2_palh[0];" "pal_rh    = s2_palh[0];" gpu2d_bg
      s pl_above "(s3.pal_hi && !PALH ? pal_rdata[31:16]" "(s3.pal_hi ? pal_rdata[31:16]" gpu2d_bg
      s pl_swap "rdata <= ra[0] ? mem[ra[AW:1]][3:2] : mem[ra[AW:1]][1:0];" "rdata <= ra[0] ? mem[ra[AW:1]][1:0] : mem[ra[AW:1]][3:2];" gpu2d_ram
      s pl_stall "wire  [AW:0]     ra = astall ? ra_h : raddr;" "wire  [AW:0]     ra = raddr;" gpu2d_ram
      A="--palhit " s pl_new "        if (we) mem[waddr] <= w;" "        if (we) mem[waddr] = w;" gpu2d_ram
      s pl_cpu "        wq <= w;" "        wq <= mem[waddr];" gpu2d_ram
      continue
    fi
    if [ $p = mut4 ]; then
      s() { m "$1" self "$P" "$2" "$3" "--prhit --rst 400000"; }
      s pd_step "RP ? !sw_h && !cr :" "RP ? !sw_h :"
      s pd_twice "RP && c_n != 4'd0 && !cr_q && (" "RP && c_n != 4'd0 && ("
      s pd_param "else if (pk_ph && !cr_q) ph" "else if (pk_ph) ph"
      s pd_new "!c_n[3] && !sw_h && !cr) nw" "!c_n[3] && !sw_h) nw"
      s pd_wins "!cl_v && !cr && (" "!cl_v && ("
      s pd_load "Q_LOAD: if (!cr) begin" "Q_LOAD: begin"
      s pd_first "end else if (!cr) begin
                    c_n <= 4'd1;" "end else begin
                    c_n <= 4'd1;"
      s pd_phase "if (!(RP && sw_h) && !cr) pk_ph" "if (!(RP && sw_h)) pk_ph"
      s pd_next "if (pk_ph && !cr) begin" "if (pk_ph) begin"
      s pd_addr "if (cr) pr_ra = {1'b1, ar_wa};" "if (cr) pr_ra = {1'b0, ar_wa};"
      s pd_carry "if (c_n == 4'd0 && pk_ph && !cr)" "if (c_n == 4'd0 && pk_ph)"
      continue
    fi
    if [ $p = mut3 ]; then
      s() { m "$1" self "$L" "$2" "$3" "${4:---aff --rst 400000}" rtl/gpu2d/gpu2d_bg.sv "$X"; }
      go="js == J_RUN && !issue && !c_comp"
      s la_step "if (!(LAD && c_comp)) begin" "if (1'b1) begin"
      s la_stall "$go" "js == J_RUN && (c_pf ? x >= 9'd256 : x >= 9'd255) && !c_comp"
      s la_again "$go" "js == J_RUN && !issue && !c_comp && !c_pf"
      s la_late "$go" "(js == J_RUN && !issue && c_pf || js == J_DRAIN && s3.v && !c_comp && !c_pf)"
      s la_text "rf_raddr = 5'd3 + {3'd0, la_k[1:0]};" "rf_raddr = 5'd3 + {4'd0, la_k[0]};"
      s la_step_word "else rf_raddr = 5'd11 + {4'd0, la_k[0]};" "else rf_raddr = 5'd11;"
      s la_blend "rf_raddr = f_s[1] ? 5'd18 : 5'd19;" "rf_raddr = f_s[1] ? 5'd19 : 5'd18;"
      s la_bright "mbm <= rf_rdata[31:30];" "mbm <= rf_rdata[30:29];"
      s la_y "if (f_s == 2'd2) ry <= rf_rdata[27:0];" "if (f_s == 2'd1) ry <= rf_rdata[27:0];"
      s la_start "if (pre) begin la_on <= 1'b1; la_k <= 5'd15; f_st <= 1'b1; end" "if (pre) begin la_on <= 1'b1; la_k <= 5'd15; end"
      s la_port "f_x <= LAD && rf_free && !la_on" "f_x <= LAD && !la_on"
      s la_engine "wire         la_3d = (LAE || LAD) && js == J_IDLE ? !eng && st.dispcnt[3] : bg0_3d;" "wire         la_3d = bg0_3d;"
      continue
    fi
    if [ $p = mut2 ]; then
      s() { m "$1" self "$S" "$2" "$3" "${5:---rst 400000}" "$4" "$R $W"; }
      G=rtl/gpu2d/gpu2d.sv
      s sw_lanes "pr_we = {1'b0, ms_l[1], ms_l[0], ms_l[0]};" "pr_we = {1'b0, 3'b111};"
      s sw_engine "pk_b[2] || ms_c && ms_e" "pk_b[2]"
      s sw_lost "if (SW && ms_c && !wr && !pw_v && !cl_v) begin" "if (SW && ms_c && !cl_v) begin"
      EQ_CYCLES=$((2 * EQ_CYCLES)) s sw_cap31 "ar_m = 32'h6F3F1F1F;" "ar_m = 32'hEF3F1F1F;" "" --cap
      s sw_capb "else if (SW && w == 5'h19) ar_we = e ? 4'd0 : io_be;" "else if (SW && w == 5'h19) ar_we = io_be;"
      s sw_rb "pr_we & {4{pr_wa[5]}}" "pr_we"
      s sw_word20 "5'd20:   ar_ra = SW ? {q_eng, 4'd10}" "5'd20:   ar_ra = SW ? {q_eng, 4'd11}"
      s st_flags "r.w0act = d[25:24]; r.w1act = d[27:26];" "r.w0act = d[27:26]; r.w1act = d[25:24];" $G
      s st_win1 "STW ? {16'd0, d[23:16], d[31:24]} : d" "STW ? {16'd0, d[7:0], d[15:8]} : d" $G
      s st_bgmos "r.bg_mos_w = d[3:0]; r.obj_mos_w" "r.bg_mos_w = d[7:4]; r.obj_mos_w" $G
      s st_objmos "r.obj_mos_w = d[11:8];" "r.obj_mos_w = d[15:12];" $G
      s st_lcdc "STW ? st_data[19:16] : st_data[3:0]" "STW ? st_data[3:0] : st_data[3:0]" $G --cap
      s st_capen "STW ? st_data[20] : st_data[4]" "STW ? st_data[4] : st_data[4]" $G --cap
      s st_oen "STW ? st_data[18] : st_data[2]" "STW ? st_data[17] : st_data[2]" $G
      m wx_engine rule "$X" "w0x[ld_eng] <= pr_q[15:8] > pr_q[7:0];" "w0x[!ld_eng] <= pr_q[15:8] > pr_q[7:0];"
      m wx_equal rule "$X" "w1x[ld_eng] <= pr_q[31:24] > pr_q[23:16];" "w1x[ld_eng] <= pr_q[31:24] >= pr_q[23:16];"
      continue
    fi
    m clear_wins rule "$R" "            if (ref_cwe) nw[{e, w[2], w[0]}] <= 1'b1; " "            if (ref_cwe && !(q == Q_PRE && c_n == {1'b0, e, w[2], w[0]})) nw[{e, w[2], w[0]}] <= 1'b1; "
    m no_hold rule "$R" ".re(!(RP && sw_h))" ".re(1'b1)"
    m off_steps rule "$R" "else if (pk_ph && !cr_q) ph <= !sp_en || q_reset ?" "else if (pk_ph && !cr_q) ph <= q_reset ?"
    m from_run rule "$R" "wire         sp_in = pc_m[c_n[2:1]] && !sp_rl;" "wire         sp_in = 1'b0;"
    m half_all rule "$R" "pr_we = RP ? {hw_hi, hw_hi, hw_lo, hw_lo} " "pr_we = RP ? 4'hF "
    m no_reload rule "$R" "wire         sp_rl = q_reset && sp_en;" "wire         sp_rl = 1'b0;"
    m lost_write rule "$R" "assign sw_h = sw_v && (cl_v || pw_v || wr);" "assign sw_h = sw_v && (cl_v || pw_v);"
    m lnc_eng eq "+define+TB_LNC" "LNC ? jobs_left == 2'd0 :" "LNC ? jobs_left == 2'd1 :" ""
    m lnc_line eq "+define+TB_LNC" "assign l3d_line = LNC ? draw_line :" "assign l3d_line = LNC ? bg_line :" ""
    m wy_engine rule "$W" "pr_ra = {1'b1, wv_x, 4'd9};" "pr_ra = {1'b1, 1'b0, 4'd9};"
    m wy_reset rule "$W" "wv[0] && !cl_v && !cr && (q" "wv[0] && !cr && (q"
    m wy_lanes rule "$W" "5'h11: if (WR) ar_we = io_be;" "5'h11: if (WR) ar_we = 4'hF;"
    m wy_swap eq "$W" "if (vc[7:0] == pr_q[7:0]) w0act[wv_e][0] <= 1'b0;
                    else if (vc[7:0] == pr_q[15:8])" "if (vc[7:0] == pr_q[15:8]) w0act[wv_e][0] <= 1'b0;
                    else if (vc[7:0] == pr_q[7:0])" --wyr ;;
esac; done
exit $bad
