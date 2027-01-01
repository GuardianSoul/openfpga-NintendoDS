/* The two CPUs take one lock with SWP, as the DS's system library does for the card and shared memory: whoever reads 0 has it.
   Inside, each writes its name and looks a little later whether it still stands, and adds one to a shared count. */
#define LOCK   R32(0x02300000)
#define OWNER  R32(0x02300004)
#define COUNT  R32(0x02300008)
#define GO     R32(0x0230000C)
#define MINE(c) R32(0x02300010 + 8 * (c))
#define BAD(c)  R32(0x02300014 + 8 * (c))
static inline u32 swp(u32 v) { u32 o; __asm__ volatile("swp %0, %1, [%2]" : "=&r"(o) : "r"(v), "r"(0x02300000) : "memory"); return o; }
static inline void turn(int c, u32 seed)
{
    while (swp(1)) {}
    u32 n = COUNT; OWNER = c + 1;
    for (volatile u32 i = seed & 3; i; i--) {}
    if (OWNER != (u32)c + 1) BAD(c)++;
    COUNT = n + 1; MINE(c)++;
    LOCK = 0;
}
