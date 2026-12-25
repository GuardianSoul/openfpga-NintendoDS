// Reference data for tb_k1.sv (the card's KEY1 start on SERV, sw/scpu/cache.c card()), from sim/ds/key1_model.h:
//   k1_ref BIOS7 ROM TRACE OUTDIR
// TRACE: a tools/melonds-census/fwtrace trace.txt of the same ROM (the BIOS's own KEY1 commands, "CART mode1 cmd").
// Writes bios7.hex (4096 words), rom.hex (the first 32 KiB, words), sa.hex (0x4000-0x7FFF as the card serves them:
// the secure area encrypted back for a decrypted dump), cmds.hex ("CMD64 ANSWER32" a line: the unencrypted start,
// the BIOS's KEY1 commands with more of our own spliced in before its A: every secure block again, a chip ID, a
// command of no kind), info.txt (rom size, game code); keys2.hex and csa.hex, VRAM bank C as the boot program
// leaves it (the level-2 keys, the secure area as the card sends it).
#include <cstdio>
#include <cstdlib>
#include <string>
#include <vector>
#include "../ds/key1_model.h"

static std::vector<uint8_t> rd(const char* p)
{
    FILE* f = fopen(p, "rb");
    if (!f) { fprintf(stderr, "cannot read %s\n", p); exit(1); }
    std::vector<uint8_t> v;
    uint8_t b[65536];
    size_t n;
    while ((n = fread(b, 1, sizeof b, f)) > 0) v.insert(v.end(), b, b + n);
    fclose(f);
    return v;
}
static void words(const std::string& p, const std::vector<uint8_t>& v, uint32_t a, uint32_t n)
{
    FILE* f = fopen(p.c_str(), "w");
    for (uint32_t i = 0; i < n; i++) fprintf(f, "%08x\n", k1_rd32(v, a + 4 * i));
    fclose(f);
}

int main(int argc, char** argv)
{
    if (argc != 5) { fprintf(stderr, "k1_ref BIOS7 ROM TRACE OUTDIR\n"); return 2; }
    std::vector<uint8_t> b7 = rd(argv[1]), rom = rd(argv[2]);
    std::string out = argv[4];
    uint32_t id = k1_rd32(rom, 0xC);
    words(out + "/bios7.hex", b7, 0, 4096);
    words(out + "/rom.hex", rom, 0, 8192);
    std::vector<uint8_t> enc = rom;
    uint32_t sa = key1_reencrypt(enc, b7.data());
    words(out + "/sa.hex", enc, 0x4000, 4096);
    {   // what the boot program's ARM7 leaves in VRAM bank C (sw/boot/key1.s key1_fw): the level-2 keys, then at
        // +0x2000 the secure area as the card sends it
        Key1 k2;
        k2.Init(b7.data(), id, 2, 2);
        FILE* f = fopen((out + "/keys2.hex").c_str(), "w");
        for (uint32_t i = 0; i < 0x412; i++) fprintf(f, "%08x\n", k2.kb[i]);
        fclose(f);
        uint32_t a9 = k1_rd32(rom, 0x20);
        words(out + "/csa.hex", enc, a9 + 0x800 <= enc.size() ? a9 : 0, 512);
    }

    // the BIOS's commands from the trace
    std::vector<std::vector<uint8_t>> bios;
    FILE* t = fopen(argv[3], "r");
    if (!t) { fprintf(stderr, "cannot read %s\n", argv[3]); return 1; }
    char line[512];
    while (fgets(line, sizeof line, t))
    {
        const char* p = strstr(line, "CART mode1 cmd ");
        if (!p) continue;
        std::vector<uint8_t> c(8);
        for (int k = 0; k < 8; k++) { unsigned x; sscanf(p + 15 + 2 * k, "%2x", &x); c[k] = x; }
        bios.push_back(c);
    }
    fclose(t);
    if (bios.size() < 2) { fprintf(stderr, "no KEY1 commands in %s\n", argv[3]); return 1; }

    // our own KEY1 commands, encrypted with the level-2 keys as the BIOS does
    Key1 k;
    k.Init(b7.data(), id, 2, 2);
    auto encrypt = [&](uint8_t p0, uint8_t p1, uint8_t p2, uint32_t r) {
        uint8_t p[8] = {p0, p1, p2, (uint8_t)r, (uint8_t)(r >> 8), (uint8_t)(r >> 16), (uint8_t)(r >> 24), (uint8_t)(r * 7)};
        uint32_t d[2] = {(uint32_t)p[4] << 24 | p[5] << 16 | p[6] << 8 | p[7], (uint32_t)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3]};
        k.Enc(d);
        std::vector<uint8_t> c(8);
        for (int i = 0; i < 4; i++) { c[i] = d[1] >> (24 - 8 * i); c[4 + i] = d[0] >> (24 - 8 * i); }
        return c;
    };
    std::vector<std::vector<uint8_t>> seq = {
        {0xF0, 0, 0, 0, 0, 0, 0, 0},                          // the boot program's: the BIOS7 key table to bank C
        {0x9F, 0, 0, 0, 0, 0, 0, 0}, {0, 0, 0, 0, 0, 0, 0, 0}, {0x90, 0, 0, 0, 0, 0, 0, 0},
        {0x3C, 0x7B, 0xC6, 0x27, 0x65, 0xD5, 0xB4, 0x05}};
    for (size_t i = 0; i + 1 < bios.size(); i++) seq.push_back(bios[i]);
    for (uint32_t b : {7u, 4u, 5u, 6u}) seq.push_back(encrypt(0x20, 0x31, (uint8_t)(b << 4 | 0x7), 0x1234567 * b));
    seq.push_back(encrypt(0x10, 0x55, 0xAA, 0xCAFEF00D));
    seq.push_back(encrypt(0x30, 0x00, 0x00, 0x13579BDF));     // (no such command: zeros)
    seq.push_back(bios.back());                               // the BIOS's A: the data mode
    Key1Card card;
    card.bios7 = b7.data(); card.id = id;
    FILE* f = fopen((out + "/cmds.hex").c_str(), "w");
    for (auto& c : seq)
    {
        uint32_t a = card.answer(c.data());
        for (int i = 0; i < 8; i++) fprintf(f, "%02x", c[i]);
        fprintf(f, " %08x\n", a);
    }
    fclose(f);
    if (card.mode != 2) { fprintf(stderr, "the trace's last KEY1 command is not A\n"); return 1; }
    f = fopen((out + "/info.txt").c_str(), "w");
    fprintf(f, "rom_size %zx id %08x sa %x commands %zu\n", rom.size(), id, sa, seq.size());
    fclose(f);
    printf("rom_size %zx id %08x secure area %x, %zu commands\n", rom.size(), id, sa, seq.size());
    return 0;
}
