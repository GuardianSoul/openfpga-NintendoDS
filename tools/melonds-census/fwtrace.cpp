// Firmware boot reference trace (docs/results/fw-boot-20261219): melonDS from
// power-on with the real BIOS and firmware (no SetupDirectBoot), logging what
// the firmware does that the core's direct boot never did:
//   - every cartridge command with its length; KEY1 commands decrypted with a
//     KEY1 implementation of our own (the card side's, as sw/scpu will run it),
//     checked against melonDS's: --key1-check prints the reference vectors
//   - the ARM7's SPI transactions (power manager, firmware flash, touchscreen)
//   - RTC, POWCNT, sound-bias and lid writes, counted per frame
//   - screenshots (PPM, both screens) at --shots f1,f2,...
// Input: --press F1-F2:KEYS (A B SEL STA R L U D R1 L1 X Y as in melonDS's
// mask bits), --touch F1-F2:X,Y; several of each, comma-free in one argument
// each (repeat the option).
// Build: tools/melonds-census/fwtrace_build.sh (links the census libcore).
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>
#include <map>
#include <algorithm>
#include <array>
#include <memory>
#include <optional>
#include <functional>
#include <sstream>
#include <filesystem>
#include <iomanip>
#include <variant>
#include <deque>
#include <list>
#include <unordered_map>
#include <set>
#include <mutex>
#include <atomic>
#include <thread>
#include <fstream>
#include <span>
#include <bitset>
#include <cmath>
#include "../../sim/ds/key1_model.h"
// melonDS's KEY1 routines are private members of NDSCartSlot: the reference check calls them
#define private public
#include "NDS.h"
#include "NDSCart.h"
#include "SPI.h"
#include "GPU.h"
#include "RTC.h"
#include "Platform.h"
#include "Census.h"
#undef private
#ifdef FWTRACE_STOCK
// stock melonDS (no census hooks): only frames, input and screenshots
namespace melonDS::Census { Hooks* Active; }
#endif

namespace melonDS::Platform { extern std::string SavePath; }

using namespace melonDS;

static std::vector<u8> ReadFile(const std::string& p)
{
    FILE* f = fopen(p.c_str(), "rb");
    if (!f) { fprintf(stderr, "cannot read %s\n", p.c_str()); exit(1); }
    fseek(f, 0, SEEK_END); long n = ftell(f); fseek(f, 0, SEEK_SET);
    std::vector<u8> v(n);
    if (fread(v.data(), 1, n, f) != (size_t)n) exit(1);
    fclose(f);
    return v;
}

// ---------------------------------------------------------------- KEY1 (GBATEK / melonDS NDSCart order)
// (sim/ds/key1_model.h: the same Key1 as tb_ds and the SERV bench use)

static NDS* nds;
static const u8* bios7;
static std::vector<u8> rom;
static u32 frame, encMode;
static Key1 k1;
static Key1Card kcard;      // SERV's answers (key1_model.h): logged beside each command until the data mode
static FILE* tlog;

static void OnCart(const u8* cmd, u32 len)
{
    fprintf(tlog, "F%05u L%03u CART mode%u cmd %02X%02X%02X%02X%02X%02X%02X%02X len %u",
            frame, nds->GPU.VCount, encMode, cmd[0], cmd[1], cmd[2], cmd[3], cmd[4], cmd[5], cmd[6], cmd[7], len);
    if (kcard.mode < 2)
    {
        kcard.bios7 = bios7; kcard.id = *(u32*)&rom[0xC];
        fprintf(tlog, " serv %08X", kcard.answer(cmd));
    }
    if (encMode == 0)
    {
        if (cmd[0] == 0x3C) { encMode = 1; k1.Init(bios7, *(u32*)&rom[0xC], 2, 2); }
    }
    else if (encMode == 1)
    {
        u8 d[8];
        k1.DecCmd(cmd, d);
        fprintf(tlog, " dec %02X%02X%02X%02X%02X%02X%02X%02X", d[0], d[1], d[2], d[3], d[4], d[5], d[6], d[7]);
        if ((d[0] & 0xF0) == 0x20) fprintf(tlog, " (secure block %04X)", (d[2] & 0xF0) << 8);
        if ((d[0] & 0xF0) == 0xA0) encMode = 2;
    }
    fprintf(tlog, "\n");
}

// SPI transactions on the ARM7: SPICNT writes set the device/hold; each SPIDATA write is one byte
static int spiDev = -1, spiN;
static u8 spiBytes[8];
static u32 spiTotal;
static std::map<std::string, u32> ioCount;
static void SpiFlush()
{
    if (spiDev < 0 || spiN == 0) return;
    static const char* dn[4] = {"pm", "fw", "tsc", "?"};
    fprintf(tlog, "F%05u SPI %s", frame, dn[spiDev & 3]);
    for (int i = 0; i < std::min(spiN, 8); i++) fprintf(tlog, " %02X", spiBytes[i]);
    fprintf(tlog, " (%u bytes)\n", spiTotal);
    spiN = 0; spiTotal = 0;
}
static u16 spiCnt;
static void OnWrite(int cpu, u32 src, u32 addr, u32 val, u32 bytes)
{
    if (addr < 0x04000000 || addr >= 0x05000000) return;
    u32 a = addr & ~1u;
    if (cpu == 1 && a == 0x040001C0)
    {
        u16 nc = val & 0xFFFF;
        int dev = (nc >> 8) & 3;
        if (!(nc & 0x8000) || dev != spiDev) SpiFlush();
        spiDev = (nc & 0x8000) ? dev : -1;
        spiCnt = nc;
        return;
    }
    if (cpu == 1 && a == 0x040001C2)
    {
        if (spiN < 8) spiBytes[spiN] = val & 0xFF;
        spiN++; spiTotal++;
        if (!(spiCnt & 0x0800)) SpiFlush();   // chip select released after this byte
        return;
    }
    const char* k = nullptr;
    if (a == 0x04000138) k = "rtc";
    else if (a == 0x04000304) k = cpu ? "powcnt2" : "powcnt1";
    else if (a == 0x04000300) k = "postflg";
    else if (a == 0x04000504) k = "soundbias";
    else if (a >= 0x04000400 && a < 0x04000520) k = "sound";
    else if (a >= 0x04800000) k = "wifi";
    else if (a == 0x04000180 || a == 0x04000188) k = "ipc";
    else if (a == 0x04000208) k = "ime";
    else if (a == 0x04000204) k = "exmemcnt";
    else if (a == 0x040001A0 || a == 0x040001A2) k = "auxspi";
    else if (a == 0x04000308) k = "biosprot";
    else if (a == 0x04000247) k = "wramcnt";
    if (k) ioCount[std::string(cpu ? "7:" : "9:") + k]++;
    if (a == 0x04000300 || a == 0x04000304 || a == 0x04000308 || a == 0x04000204 || a == 0x04000247)
        fprintf(tlog, "F%05u IO%d %08X <- %08X (%u)\n", frame, cpu ? 7 : 9, addr, val, bytes);
}

static void Shot(const std::string& out)
{
    void *top, *bottom;
    if (!nds->GPU.GetFramebuffers(&top, &bottom)) return;
    FILE* f = fopen((out + "/f" + std::to_string(frame) + ".ppm").c_str(), "wb");
    fprintf(f, "P6\n256 384\n255\n");
    for (int s = 0; s < 2; s++)
    {
        const u32* fb = (const u32*)(s ? bottom : top);
        for (int i = 0; i < 256 * 192; i++)
        {
            u32 c = fb[i];
            u8 px[3] = {(u8)((c >> 16) & 0xFF), (u8)((c >> 8) & 0xFF), (u8)(c & 0xFF)};
            fwrite(px, 1, 3, f);
        }
    }
    fclose(f);
}

// --jumps7 F: from frame F, the ARM7's non-sequential PCs (the last 400 before it first runs at --bad-pc)
static u32 jumpsFrom = ~0u, badPc = 0, lastPc7;
static std::deque<std::string> jumps;
static bool badSeen;
static void OnRetire(int cpu, u32 pc, const u32* r, u32 cpsr)
{
    if (cpu != 1 || frame < jumpsFrom || badSeen) return;
    u32 step = (cpsr & 0x20) ? 2 : 4;
    if (pc != lastPc7 + step && pc != lastPc7)
    {
        char b[160];
        snprintf(b, sizeof b, "F%05u L%03u %08X -> %08X cpsr %08X r0 %08X lr %08X sp %08X", frame, nds->GPU.VCount, lastPc7, pc, cpsr, r[0], r[14], r[13]);
        jumps.push_back(b);
        if (jumps.size() > 400) jumps.pop_front();
    }
    lastPc7 = pc;
    if (badPc && pc == badPc)
    {
        badSeen = true;
        for (auto& j : jumps) fprintf(tlog, "J7 %s\n", j.c_str());
    }
}

struct Press { u32 a, b, keys; int tx, ty; };

int main(int argc, char** argv)
{
    std::map<std::string, std::string> opt;
    std::vector<Press> presses;
    for (int i = 1; i + 1 < argc; i += 2)
    {
        std::string k = argv[i] + 2, v = argv[i + 1];
        if (k == "press" || k == "touch")
        {
            Press p{0, 0, 0, -1, -1};
            sscanf(v.c_str(), "%u-%u", &p.a, &p.b);
            const char* c = strchr(v.c_str(), ':') + 1;
            if (k == "touch") sscanf(c, "%d,%d", &p.tx, &p.ty);
            else
            {
                static const char* names[] = {"A", "B", "SEL", "STA", "R", "L", "U", "D", "R1", "L1", "X", "Y"};
                for (int b = 0; b < 12; b++) if (!strcmp(c, names[b])) p.keys = 1u << b;
            }
            presses.push_back(p);
        }
        else opt[k] = v;
    }
    for (const char* r : {"bios9", "bios7", "firmware", "rom", "out"})
        if (!opt.count(r)) { fprintf(stderr, "fwtrace --bios9 F --bios7 F --firmware F --rom F --out DIR [--frames N] [--shots a,b] [--press F-F:KEY] [--touch F-F:X,Y] [--key1-check 1] [--direct 1]\n"); return 1; }
    std::string out = opt["out"];
    if (system(("mkdir -p '" + out + "'").c_str()) != 0) return 1;
    tlog = fopen((out + "/trace.txt").c_str(), "w");

    auto b9 = ReadFile(opt["bios9"]), b7 = ReadFile(opt["bios7"]), fw = ReadFile(opt["firmware"]);
    rom = ReadFile(opt["rom"]);
    bios7 = b7.data();

    NDSArgs args;
    args.ARM9BIOS = std::make_unique<ARM9BIOSImage>();
    args.ARM7BIOS = std::make_unique<ARM7BIOSImage>();
    memcpy(args.ARM9BIOS->data(), b9.data(), b9.size());
    memcpy(args.ARM7BIOS->data(), b7.data(), b7.size());
    args.Firmware = Firmware(fw.data(), fw.size());
    args.JIT = std::nullopt;
    nds = new NDS(std::move(args));
    NDSCart::NDSCartArgs cartargs;
    Platform::SavePath = out + "/game.sav";
    auto cart = NDSCart::ParseROM(rom.data(), rom.size(), nullptr, std::move(cartargs));
    if (!cart) { fprintf(stderr, "ROM not recognised\n"); return 1; }
    nds->SetNDSCart(std::move(cart));
    if (opt.count("key1-check"))
    {
        // reference vectors for the soft CPU's KEY1 (sw/scpu): this implementation against melonDS's own
        // (NDSCartSlot::Key1_*), for the gamecode of --rom
        u32 gc = *(u32*)&rom[0xC];
        auto& ref = *nds;
        for (u32 level : {2u, 3u})
        {
            k1.Init(bios7, gc, level, 2);
            ref.NDSCartSlot.Key1_InitKeycode(false, gc, level, 2);
            u32 h = 0x811C9DC5, hr = 0x811C9DC5;
            for (u32 i = 0; i < 0x412; i++) { h = (h ^ k1.kb[i]) * 16777619u; }
            // melonDS's buffer is private: compare by encrypting a sweep instead
            u32 mism = 0;
            for (u32 i = 0; i < 4096; i++)
            {
                u32 d[2] = {i * 0x9E3779B9u, i ^ 0xA5A5A5A5u}, e[2] = {d[0], d[1]};
                k1.Enc(d); ref.NDSCartSlot.Key1_Encrypt(e);
                if (d[0] != e[0] || d[1] != e[1]) mism++;
                hr = (hr ^ d[0]) * 16777619u; hr = (hr ^ d[1]) * 16777619u;
                k1.Dec(d);
                if (d[0] != i * 0x9E3779B9u || d[1] != (i ^ 0xA5A5A5A5u)) mism++;
            }
            u32 v[2] = {0x01234567, 0x89ABCDEF};
            k1.Enc(v);
            printf("level %u: table fnv %08X, sweep fnv %08X, enc(01234567,89ABCDEF) = %08X %08X, mismatches vs melonDS %u\n",
                   level, h, hr, v[0], v[1], mism);
        }
        // the secure area encrypted back (key1_model.h, as tb_ds and SERV do) against the cart melonDS inserted
        std::vector<u8> mine(rom.begin(), rom.end());
        u32 sa = key1_reencrypt(mine, bios7);
        const u8* theirs = nds->NDSCartSlot.GetCart()->GetROM();
        u32 diff = 0;
        for (u32 i = 0; i < 0x8000 && i < mine.size(); i++) diff += mine[i] != theirs[i];
        printf("secure area at %05X re-encrypted: %u bytes differ from melonDS's inserted cart (0x0000-0x7FFF)\n", sa, diff);
        return 0;
    }

    nds->Reset();
    nds->RTC.SetDateTime(2026, 12, 19, 12, 0, 0);
    if (opt.count("direct")) nds->SetupDirectBoot(opt["rom"]);
    nds->Start();

    Census::Hooks hooks;
    hooks.CartCommand = OnCart;
    hooks.DataWrite = OnWrite;
    if (opt.count("jumps7")) { jumpsFrom = atoi(opt["jumps7"].c_str()); badPc = strtoul(opt["bad-pc"].c_str(), nullptr, 16); hooks.Retire = OnRetire; }
    Census::Active = &hooks;

    u32 frames = opt.count("frames") ? atoi(opt["frames"].c_str()) : 600;
    std::vector<u32> shots;
    if (opt.count("shots"))
        for (const char* p = opt["shots"].c_str(); *p; ) { shots.push_back(strtoul(p, (char**)&p, 10)); if (*p == ',') p++; }
    for (frame = 0; frame < frames; frame++)
    {
        u32 keys = 0; int tx = -1, ty = -1;
        for (auto& p : presses) if (frame >= p.a && frame <= p.b) { keys |= p.keys; if (p.tx >= 0) { tx = p.tx; ty = p.ty; } }
        nds->SetKeyMask(~keys & 0xFFF);
        if (tx >= 0)
        {
            const auto& ud = nds->GetFirmware().GetEffectiveUserData();
            auto adc = [&](int px, int i) {
                int a1 = ud.TouchCalibrationADC1[i], a2 = ud.TouchCalibrationADC2[i];
                int p1 = ud.TouchCalibrationPixel1[i], p2 = ud.TouchCalibrationPixel2[i];
                int a = p2 != p1 ? a1 + (px - p1) * (a2 - a1) / (p2 - p1) : px << 4;
                return (u16)std::clamp(a >> 4, 0, 255);
            };
            nds->TouchScreen(adc(tx, 0), adc(ty, 1));
        }
        else nds->ReleaseScreen();
        nds->RunFrame();
        if (std::find(shots.begin(), shots.end(), frame) != shots.end()) Shot(out);
        if (frame % 60 == 59)
        {
            fprintf(tlog, "F%05u COUNTS", frame);
            for (auto& [k, v] : ioCount) fprintf(tlog, " %s=%u", k.c_str(), v);
            fprintf(tlog, " arm9pc=%08X arm7pc=%08X\n", nds->ARM9.R[15], nds->ARM7.R[15]);
            ioCount.clear();
        }
    }
    SpiFlush();
    fclose(tlog);
    Census::Active = nullptr;
    return 0;
}
