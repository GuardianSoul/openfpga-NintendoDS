/* SPDX-License-Identifier: MIT
 * The DS's clock in firmware (rtl/ds/nds_rtc_fw.sv, whose header has the memory and the port; the rules are
 * nds_rtc.sv's). rtc_step runs once a DS frame, between the cache's work. It counts frames into seconds, reads
 * what a game wrote, corrects it as the DS does (rtcprobe v1, R121), and publishes the next time in the copy games
 * don't use. A transfer in between makes the flip fail; the next frame tries again.
 * The includer defines RTC_OP(v) (write 13) and RTC_R() (fw_r) */
#define RT_ACT   0x100u
#define RT_BANK  2u              /* (these two not after a read) */
#define RT_DIRTY 1u
#define RT_W     0x8000u
#define RT_R     0x4000u
#define RT_CLR   0x2001u
#define RT_FLIP  0x2002u
#define RT_S1    24u
#define FRAME_CLKS 560190u       /* a DS frame and a second, in 33,513,982 Hz clocks */
#define SEC_CLKS   33513982u

/* year, month, day, day of week, hour (24-hour), minute, second: BCD, always valid (the second up to 79) */
static u32 rt[7], rt_hr, rt_s1, rt_acc, rt_due, rt_rd;   /* rt_hr: the hour last published */
static unsigned char rt_pub[7];                 /* the bytes last published: another one is a game's write */
#ifndef RTC_SEC_CLKS
#define RTC_SEC_CLKS SEC_CLKS
#endif
/* the fields' masks, lowest and highest values (the hour apart); the second keeps any valid BCD value, as the DS does */
static const unsigned char rt_f[7][3] = { { 0xFF, 0, 0x99 }, { 0x1F, 1, 0x12 }, { 0x3F, 1, 0x31 }, { 7, 0, 6 },
                                          { 0x3F, 0, 0x23 }, { 0x7F, 0, 0x59 }, { 0x7F, 0, 0x79 } };

static u32 rt_get(u32 a) { RTC_OP(RT_R | a << 8); return RTC_R() & 0xFFu; }
static void rt_put(u32 a, u32 v) { RTC_OP(RT_W | a << 8 | v); }
static u32 bad_bcd(u32 v) { return (v & 15) > 9 || v > 0x99; }
static u32 rt_inc(u32 v) { v++; return (v & 15) == 10 ? v + 6 : v; }
/* the month's last day */
static u32 rt_dim(void)
{
    u32 m = rt[1], y = rt[0];
    if (m == 2) return (y & 0x10 ? (y & 15) == 2 || (y & 15) == 6 : !(y & 3) && (y & 15) < 9) ? 0x29 : 0x28;
    return m == 4 || m == 6 || m == 9 || m == 0x11 ? 0x30 : 0x31;
}
static void rt_month(void)
{
    rt[2] = 1;
    if ((rt[1] = rt_inc(rt[1])) == 0x13) { rt[1] = 1; rt[0] = rt[0] == 0x99 ? 0 : rt_inc(rt[0]); }
}
/* a second later (melonDS's chain; a written second of 60 to 79 goes on to 80, as nds_rtc counts it) */
static void rt_count(void)
{
    if ((rt[6] = rt_inc(rt[6])) != 0x60) return;
    rt[6] = 0;
    if ((rt[5] = rt_inc(rt[5])) != 0x60) return;
    rt[5] = 0;
    if ((rt[4] = rt_inc(rt[4])) != 0x24) return;
    rt[4] = 0;
    if (++rt[3] == 7) rt[3] = 0;
    if ((rt[2] = rt_inc(rt[2])) > rt_dim()) rt_month();
}
static u32 rt_bank(void) { return RTC_R() >> 1 & 1; }
/* the registers as a game left them (the flip is refused if a transfer ran meanwhile). After the reset command a time field is its
 * first value unless the game wrote it again (known difference: a date written within a frame of the reset loses a byte that
 * happens to equal the one shown before) */
static void rt_read(u32 b)
{
    u32 k, v, r[7], s = rt_get(RT_S1);
    for (k = 0; k < 7; k++) r[k] = rt_get(b + k);
    for (k = 0; k < 7; k++) {
        v = r[k];
        if (v == rt_pub[k]) {
            if (s & 1) { rt[k] = rt_f[k][1]; continue; }
            rt[k] = k == 4 ? rt_hr : v; continue;         /* (the hour's form may be the other mode's) */
        } else if (k == 4 && !(s & 2)) {        /* 12-hour: 0-11 and the PM bit; an invalid hour is 00 without it */
            u32 pm = v & 0x40;
            v &= 0x3F;
            if (bad_bcd(v) || v > 0x11) v = 0;
            else if (pm) v += (v & 15) >= 8 ? 0x18 : 0x12;
        }
        v &= rt_f[k][0];
        rt[k] = bad_bcd(v) || v < rt_f[k][1] || v > rt_f[k][2] ? rt_f[k][1] : v;
    }
    if (rt[2] > rt_dim()) rt_month();           /* a day past the month's end */
    rt_s1 = s;
}
static void rtc_init(void)
{
    for (u32 k = 0; k < 32; k++) rt_put(k, 0);
    for (u32 k = 0; k < 7; k++) { u32 v = rt_f[k][1]; rt[k] = v; rt_pub[k] = v; rt_put(k, v); rt_put(8 + k, v); }
    rt_s1 = 2; rt_put(RT_S1, 2);
    rt_hr = 0; rt_acc = 0; rt_due = 0; rt_rd = 0;
    RTC_OP(RT_CLR); RTC_OP(RT_FLIP);
}
static __attribute__((noinline)) void rtc_step(void)
{
    if ((rt_acc += FRAME_CLKS) >= RTC_SEC_CLKS) { rt_acc -= RTC_SEC_CLKS; rt_due++; }
    if (!(rt_due || rt_rd || RTC_R() & RT_DIRTY)) return;
    RTC_OP(RT_CLR);
    u32 f = RTC_R();
    if (f & RT_ACT) return;                          /* a transfer runs: next frame */
    if (f & RT_DIRTY) rt_rd = 1;
    u32 b = (f >> 1 & 1) ^ 1;                     /* (bank; a read would hide it) */
    if (rt_rd) rt_read((b ^ 1) << 3);
    for (u32 n = rt_due; n; n--) rt_count();
    u32 h = rt[4], pm = h >= 0x12 ? 0x40 : 0;
    if (pm && !(rt_s1 & 2)) h -= (h & 15) < 2 ? 0x18 : 0x12;
    u32 hb = h | pm;
    for (u32 k = 0; k < 7; k++) rt_put((b << 3) + k, k == 4 ? hb : rt[k]);
    RTC_OP(RT_FLIP | b << 2);
    if (rt_bank() != b) { rt_rd = 1; return; }  /* a transfer began: all of it again from what the memory holds */
    for (u32 k = 0; k < 7; k++) rt_pub[k] = k == 4 ? hb : rt[k];
    rt_hr = rt[4]; rt_due = 0;
    if (rt_rd) {
        if (rt_s1 & 1) for (u32 k = 16; k < 28; k++) if (k != RT_S1) rt_put(k, 0);
        if (rt_s1 & ~0x0Eu) rt_put(RT_S1, rt_s1 &= 0x0E);
        rt_rd = 0;
    }
}
