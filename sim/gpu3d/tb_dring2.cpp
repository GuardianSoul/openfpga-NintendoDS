// tb_dring2: gpu3d_dring2 against the MLAB delay rings it stands for (gpu3d_dring's reference: each ring written at
// wp on every advance, read combinationally at wp - D_i), at random advance patterns. gpu3d_raster's u_dst
// parameters by default (W0 15, D0 15, W1 18, D1 16, C 13, AW 5: TXD = PXD = 5); its own simulation check (the read
// never meets the write) runs beside it. Build (from the tree's root):
//   tools/verilator-locked --cc --exe --build -j 4 --top-module gpu3d_dring2 -GW0=15 -GD0=15 -GW1=18 -GD1=16 -GC=13 \
//     -GAW=5 -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC --Mdir build/dring2 rtl/gpu3d/gpu3d_ram.sv sim/gpu3d/tb_dring2.cpp
//   build/dring2/Vgpu3d_dring2 [clocks] [seed]
// (mutant: add +define+GPU3D_DRING2_C0_MUT: the read at the write's address; the check fires, the rings differ)
#include "Vgpu3d_dring2.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstdint>

static const int W0 = 15, D0 = 15, W1 = 18, D1 = 16, AW = 5, N = 1 << AW;

int main(int argc, char** argv)
{
    Verilated::commandArgs(argc, argv);
    long clocks = argc > 1 ? atol(argv[1]) : 2000000;
    uint32_t seed = argc > 2 ? (uint32_t)atoi(argv[2]) : 1;
    auto rnd = [&]() { seed = seed * 1103515245u + 12345u; return seed >> 8; };
    Vgpu3d_dring2 m;
    uint32_t r0[N] = {0}, r1[N] = {0};   // the reference rings
    uint32_t wp = 0;
    long adv = 0, checked = 0, bad = 0;
    m.clk = 0; m.we = 0; m.en = 0; m.wp = 0; m.wdata0 = 0; m.wdata1 = 0;
    m.eval();
    for (long c = 0; c < clocks && !Verilated::gotFinish(); c++)
    {
        // an advance in most clocks, runs of stalls now and then (the raster's adv)
        bool en = (rnd() % 8) != 0 || (rnd() % 64) == 0;
        uint32_t d0 = rnd() & ((1u << W0) - 1), d1 = rnd() & ((1u << W1) - 1);
        m.we = en; m.en = en; m.wp = wp; m.wdata0 = d0; m.wdata1 = d1;
        m.clk = 0; m.eval();
        // the outputs before the edge: what the MLAB rings show now (the entry written D_i advances ago)
        if (adv >= 2 * N)
        {
            uint32_t e0 = r0[(wp - D0) & (N - 1)], e1 = r1[(wp - D1) & (N - 1)];
            checked++;
            if (m.rdata0 != e0 || m.rdata1 != e1)
            {
                if (bad++ < 10) printf("clock %ld (advance %ld): ring 0 %05x, the MLAB's %05x; ring 1 %05x, the MLAB's %05x\n",
                                       c, adv, (unsigned)m.rdata0, e0, (unsigned)m.rdata1, e1);
            }
        }
        m.clk = 1; m.eval();
        if (en) { r0[wp] = d0; r1[wp] = d1; wp = (wp + 1) & (N - 1); adv++; }
    }
    printf("tb_dring2: %ld clocks, %ld advances, %ld compared, %ld differ\n", clocks, adv, checked, bad);
    return bad ? 1 : 0;
}
