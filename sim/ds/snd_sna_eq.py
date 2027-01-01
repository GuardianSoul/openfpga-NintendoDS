#!/usr/bin/env python3
"""sim/ds/snd_sna_eq.py [CASE...]: the sound engine's memory address without a copy (nds_top, GL_CUT 16384), by ABC's pdr, unbounded: rtl/sound/sound.sv at the card's parameters with
nds_top's own lines around it (cut out of the source). In no clock in which its request is up, the answer's included, sn_addr is another address than the copy (sn_ar) holds.
Every other pin and what the RAMs and multipliers give may be anything; the fetch queue's head row stays while the fetch runs on it (the
request's write flag and data come straight from it with or without the copy). That the fabric reads the address in no other clock: sim/room_cuts/run.sh fab_snj.
  card      proven
  bug-ack   SND_SNA_MUT: the address moves in the answer's clock: a counterexample
Logs: build/snd_sna/."""
import os, re, subprocess, sys, time

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
OUT = ROOT + '/build/snd_sna'
BIN = os.path.expanduser('~/Git/openfpga-PlayStation/build/tools/oss-cad-suite/bin')
SRC = 'rtl/ds/nds_dsp_add.sv rtl/ds/nds_dsp_add2.sv rtl/sound/sound_ram.sv rtl/sound/sound.sv'.split()
CASES = {'card': ([], 0), 'bug-ack': (['SND_SNA_MUT'], 1)}


def harness():
    top = open(ROOT + '/rtl/pocket/core_top_ds.sv').read(); n = open(ROOT + '/rtl/ds/nds_top.sv').read()
    val = lambda p: int(re.search(r"parameter (?:integer|bit) *%s *= *(?:1'b)?(\d+)" % p, top)[1]); v = {'GL_CUT': val('GL_CUT') | 16384}
    i = n.index('        sound #(.TM(') + len('        sound #('); par = n[i:n.index(') u_snd (', i)]; r = []
    for name, e in re.findall(r'\.(\w+)\(((?:[^()]|\([^()]*\))*)\)', par):
        for p in re.findall(r'SND_\w+', e): v[p] = val(p)
        r.append('.%s(%d)' % (name, eval(e, {}, v)))
    i = n.index('        logic        mem_req, mem_we, m_pend;'); glue = n[i:n.index('        assign sn_wdata = mem_wdata;', i)]
    return ', '.join(r), """module h(input wire clk, rst_p, tick, power, reg_req, reg_we, sn_ack, input wire [1:0] reg_size, input wire [8:0] reg_addr, input wire [31:0] reg_wdata, sn_rdata, output wire bad_m);
  logic [1:0] k_rst = 2'd0; always_ff @(posedge clk) if (k_rst != 2'd3) k_rst <= k_rst + 2'd1;
  wire rst = rst_p || k_rst != 2'd3; wire [31:0] sn_addr; wire sn_req, sn_we; localparam int GL_CUT = %d;
%s
  sound #(%s) u_snd (.clk, .ce(1'b1), .rst, .tick, .power, .reg_req, .reg_we, .reg_size, .reg_addr, .reg_wdata, .reg_ack(), .reg_rdata(), .mem_req, .mem_we, .mem_addr, .mem_wdata, .mem_ack,
    .mem_rvalid, .mem_rdata(sn_rdata), .out_valid(), .out_pre(), .out_l(), .out_r(), .dac_l(), .dac_r(), .overrun(), .late());
  assign bad_m = !rst && m_pend && sn_addr != sn_ar;
endmodule
""" % (v['GL_CUT'], glue.replace('$error(', '$display('), ', '.join(r))


def run(case):
    defs, want = CASES[case]; d = OUT + '/' + case; os.makedirs(d, exist_ok=True); t0 = time.time(); par, h = harness(); open(d + '/h.sv', 'w').write(h)
    for f in SRC:
        s = open(ROOT + '/' + f).read().replace('$error(', '$display(').replace('$fatal(1, ', '$display(')
        if f.endswith('/sound.sv'):        # the fetch queue's head row: any row, but the same one while the fetch runs on it (sn_we and sn_wdata come from it, too)
            a = ", .q(q_word[38:0])\n`endif"; assert s.count(a) == 1; s = s.replace(a, ", .q(eq_x)\n`endif")
            i = s.rindex('endmodule'); s = s[:i] + '''  logic [38:0] eq_h; logic eq_r; always_ff @(posedge clk) begin eq_h <= q_word[38:0]; eq_r <= fs == F_RUN; end
  assign q_word[38:0] = fs == F_RUN && eq_r ? eq_h : eq_x;
endmodule
'''
            i = s.index('    logic        ff_we;\n'); s = s[:i] + '    logic [38:0] eq_x;\n' + s[i:]
        open(d + '/' + os.path.basename(f), 'w').write(s)
    y = ['plugin -i slang', 'read_slang -DSYNTHESIS %s --top h --allow-use-before-declare %s %s/h.sv' % (' '.join('-D' + x for x in defs), ' '.join(d + '/' + os.path.basename(f) for f in SRC), d),
         'hierarchy -top h', 'proc', 'delete */t:$print */t:$check', 'flatten', 'opt -full', 'memory -nomap', 'cutpoint h/t:$mem_v2 h/t:$mul h/t:$macc h/t:$macc_v2', 'memory_map', 'opt_clean -purge', 'opt -full', 'async2sync', 'dffunmap', 'opt_clean -purge',
         'techmap', 'opt -fast -nodffe -nosdff', 'dffunmap', 'simplemap', 'aigmap', 'opt_clean -purge', 'setundef -undriven -anyseq', 'stat', 'write_aiger -zinit -no-startoffset -symbols -map %s/p.map %s/p.aig' % (d, d)]
    open(d + '/p.ys', 'w').write('\n'.join(y) + '\n')
    r = subprocess.run([BIN + '/yosys', '-q', '-l', d + '/yosys.log', d + '/p.ys'], cwd=ROOT, capture_output=True, text=True)
    if r.returncode: return False, 'yosys: ' + (re.findall(r'ERROR.*', r.stdout + r.stderr) or [r.stderr[-300:]])[0]
    lim = os.environ.get('LIMIT', '900'); c = 'read_aiger %s/p.aig; strash; scleanup; scorr; print_stats; ' % d + 'pdr -T %s' % lim
    o = subprocess.run([BIN + '/yosys-abc', '-c', c], capture_output=True, text=True, cwd=ROOT).stdout; open(d + '/abc.log', 'w').write(o)
    got = 'proven' if 'Property proved' in o else 'counterexample' if 'was asserted' in o else 'open'
    return got == ('counterexample' if want else 'proven'), '%s, %.0f s; %s' % (got, time.time() - t0, ' '.join(re.findall(r'lat = *\d+ +and = *\d+', o)[-1:]))


if __name__ == '__main__':
    print('sound #(%s)' % harness()[0]); bad = 0
    for c in sys.argv[1:] or CASES:
        ok, t = run(c); bad |= not ok; print('%-9s %s  %s' % (c, 'ok' if ok else 'FAIL', t), flush=True)
    print('FAIL' if bad else 'PASS'); sys.exit(bad)
