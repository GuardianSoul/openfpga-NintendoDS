// The card's KEY1 start in C++ (the firmware start-up, Core Setting "Skip Firmware" Off, docs/results/fw-boot-20261219): Blowfish as
// melonDS's NDSCartSlot::Key1_* (GBATEK order), the secure area encrypted back as melonDS does at insertion, and
// the answer the shell's SERV firmware gives a waiting command (sw/scpu/cache.c card(); nds_cart R_ASK: kind in
// [31:30], ROM address bits 15:2 in [29:16], 1 in [15:12], data mode in [11]). Used by tb_ds (--fw-boot), the SERV
// bench and tools/melonds-census/fwtrace.cpp (whose --key1-check compares Key1 with melonDS's own).
#pragma once
#include <cstdint>
#include <cstring>
#include <vector>

struct Key1
{
    uint32_t kb[0x412];
    void Enc(uint32_t* d) const
    {
        uint32_t y = d[0], x = d[1];
        for (int i = 0; i < 0x10; i++)
        {
            uint32_t z = kb[i] ^ x;
            x = kb[0x012 + (z >> 24)];
            x += kb[0x112 + ((z >> 16) & 0xFF)];
            x ^= kb[0x212 + ((z >> 8) & 0xFF)];
            x += kb[0x312 + (z & 0xFF)];
            x ^= y;
            y = z;
        }
        d[0] = x ^ kb[0x10];
        d[1] = y ^ kb[0x11];
    }
    void Dec(uint32_t* d) const
    {
        uint32_t y = d[0], x = d[1];
        for (int i = 0x11; i > 0x01; i--)
        {
            uint32_t z = kb[i] ^ x;
            x = kb[0x012 + (z >> 24)];
            x += kb[0x112 + ((z >> 16) & 0xFF)];
            x ^= kb[0x212 + ((z >> 8) & 0xFF)];
            x += kb[0x312 + (z & 0xFF)];
            x ^= y;
            y = z;
        }
        d[0] = x ^ kb[0x1];
        d[1] = y ^ kb[0x0];
    }
    static uint32_t bs(uint32_t v) { return __builtin_bswap32(v); }
    void Apply(uint32_t* kc, uint32_t mod)
    {
        Enc(&kc[1]);
        Enc(&kc[0]);
        uint32_t t[2] = {0, 0};
        for (uint32_t i = 0; i <= 0x11; i++) kb[i] ^= bs(kc[i % mod]);
        for (uint32_t i = 0; i <= 0x410; i += 2)
        {
            Enc(t);
            kb[i] = t[1];
            kb[i + 1] = t[0];
        }
    }
    void Init(const uint8_t* bios7, uint32_t idcode, uint32_t level, uint32_t mod)
    {
        memcpy(kb, bios7 + 0x30, sizeof(kb));
        uint32_t kc[3] = {idcode, idcode >> 1, idcode << 1};
        if (level >= 1) Apply(kc, mod);
        if (level >= 2) Apply(kc, mod);
        kc[1] <<= 1;
        kc[2] >>= 1;
        if (level >= 3) Apply(kc, mod);
    }
    // a KEY1 command as the card receives it (cmd[0] first on the bus) -> the plain command
    void DecCmd(const uint8_t* cmd, uint8_t* out) const
    {
        uint32_t d[2];
        d[0] = (uint32_t)cmd[4] << 24 | cmd[5] << 16 | cmd[6] << 8 | cmd[7];
        d[1] = (uint32_t)cmd[0] << 24 | cmd[1] << 16 | cmd[2] << 8 | cmd[3];
        Dec(d);
        for (int k = 0; k < 4; k++) { out[k] = d[1] >> (24 - 8 * k); out[4 + k] = d[0] >> (24 - 8 * k); }
    }
};

static inline uint32_t k1_rd32(const std::vector<uint8_t>& v, uint32_t a)
{
    return a + 4 <= v.size() ? (uint32_t)v[a] | v[a + 1] << 8 | v[a + 2] << 16 | (uint32_t)v[a + 3] << 24 : 0xFFFFFFFFu;
}
static inline void k1_wr32(std::vector<uint8_t>& v, uint32_t a, uint32_t x)
{
    for (int b = 0; b < 4; b++) v[a + b] = x >> (8 * b);
}

// melonDS NDSCartSlot::InsertROM: a decrypted dump's secure area encrypted back. Returns its offset (0: none)
static inline uint32_t key1_reencrypt(std::vector<uint8_t>& rom, const uint8_t* bios7)
{
    uint32_t a9 = k1_rd32(rom, 0x20), id = k1_rd32(rom, 0x0C);
    if (a9 < 0x4000 || a9 >= 0x8000 || k1_rd32(rom, a9) != 0xE7FFDEFFu || k1_rd32(rom, a9 + 0x10) == 0xE7FFDEFFu) return 0;
    k1_wr32(rom, a9, 0x72636E65u);          // "encryObj"
    k1_wr32(rom, a9 + 4, 0x6A624F79u);
    Key1 k;
    k.Init(bios7, id, 3, 2);
    for (uint32_t i = 0; i < 0x800; i += 8)
    {
        uint32_t d[2] = {k1_rd32(rom, a9 + i), k1_rd32(rom, a9 + i + 4)};
        k.Enc(d);
        k1_wr32(rom, a9 + i, d[0]); k1_wr32(rom, a9 + i + 4, d[1]);
    }
    k.Init(bios7, id, 2, 2);
    uint32_t d[2] = {k1_rd32(rom, a9), k1_rd32(rom, a9 + 4)};
    k.Enc(d);
    k1_wr32(rom, a9, d[0]); k1_wr32(rom, a9 + 4, d[1]);
    return a9;
}

// SERV's card() (sw/scpu/cache.c): the answer word to a waiting command's eight bytes
struct Key1Card
{
    Key1 k;
    const uint8_t* bios7 = nullptr;
    uint32_t id = 0, mode = 0;
    uint32_t answer(const uint8_t* c)
    {
        uint32_t kind = 2, a = 0, dm = 0;
        if (mode == 0)
        {
            if (c[0] == 0x9F) kind = 3;
            else if (c[0] == 0x00) kind = 0;
            else if (c[0] == 0x90) kind = 1;
            else if (c[0] == 0x3C) { mode = 1; k.Init(bios7, id, 2, 2); }
        }
        else
        {
            uint8_t p[8];
            k.DecCmd(c, p);
            switch (p[0] >> 4)
            {
            case 1: kind = 1; break;
            case 2: kind = 0; a = (p[2] & 0xF0u) << 8; break;
            case 0xA: dm = 1; mode = 2; break;
            default: break;
            }
        }
        return kind << 30 | (a >> 2 & 0x3FFFu) << 16 | 1u << 12 | dm << 11;
    }
};
