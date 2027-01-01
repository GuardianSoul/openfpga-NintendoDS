#!/usr/bin/env python3
"""The programs of the ARM7 main RAM code bench: gen.py OUT time | rand SEED [vram] | data SEED | hold SEED | fill CLOCKS | io SEED [main] | self 0 [vram] | r295"""
import random, subprocess, sys
from pathlib import Path
out = Path(sys.argv[1]); mode = sys.argv[2]; out.mkdir(parents=True, exist_ok=True)
name = mode if mode in ('time', 'r295') else (f'{mode}{sys.argv[3]}' if mode in ('rand', 'data', 'hold', 'fill', 'io', 'far') else 'self') + ('v' if len(sys.argv) > 4 else '')
END = 'ldr r12,=0x0380FF00\n str r0,[r12]\n b .\n'
def mark(n): return f' ldr r12,=0x0380F000+{4*n}\n str r0,[r12]\n'
if mode == 'time':
    # (WRAM code calls each kernel three times and marks before and after the third)
    main, wram, n = '', ' mov r11,#0\n ldr sp,=0x0380E000\n ldr r8,=0x02008000\n', 0
    K = [('ALU', ' add r1,r1,#1\n' * 256 + ' bx lr\n'),
         ('B stride 4', ''.join(' b .+4\n' for _ in range(256)) + ' bx lr\n'),
         ('B stride 16', ''.join(' b .+16\n nop\n nop\n nop\n' for _ in range(128)) + ' bx lr\n'),
         ('B stride 32', ''.join(' b .+32\n' + ' nop\n' * 7 for _ in range(128)) + ' bx lr\n'),
         ('loop of 4', ' mov r2,#64\n1: add r1,r1,#1\n nop\n subs r2,r2,#1\n bne 1b\n bx lr\n'),
         ('loop of 12 over two lines', ' nop\n' * 4 + ' mov r2,#64\n1:' + ' add r1,r1,#1\n' * 10 + ' subs r2,r2,#1\n bne 1b\n bx lr\n'),
         ('Thumb ALU', ' adr r3,1f+1\n bx r3\n .thumb\n1:' + ' adds r1,#1\n' * 256 + ' bx lr\n .arm\n'),
         ('LDR WRAM', ' ldr r1,[sp]\n' * 128 + ' bx lr\n'),
         ('shift by a register', ' mov r5,#2\n' + ' add r1,r1,r2,lsl r5\n' * 128 + ' bx lr\n'), ('MUL 32', ' mvn r5,#0x80000000\n mov r2,#3\n' + ' mul r3,r2,r5\n' * 128 + ' bx lr\n'), ('STR WRAM', ' str r1,[sp,#-64]\n' * 128 + ' bx lr\n')]
    W = [('W LDR main', ' ldr r1,[r8]\n' * 64), ('W STM4 main', ' stmia r8,{r0-r3}\n' * 64), ('W SWP main', ' swp r1,r2,[r8]\n' * 64), ('W LDM4 main', ' ldmia r8,{r0-r3}\n' * 64),
         ('W LDR main, new line', ' ldr r1,[r9],#32\n' * 64), ('W LDR VRAM', ' ldr r1,[r10]\n' * 64), ('W ALU', ' add r1,r1,#1\n' * 64),
         ('W STR main', ' str r1,[r8]\n' * 64), ('W STR main, new line', ' str r1,[r9],#32\n' * 64), ('W LDRH main', ' ldrh r1,[r8]\n' * 64), ('W STRH main', ' strh r1,[r8]\n' * 64), ('W LDM8 main', ' ldmia r8,{r0-r3,r5-r7,r12}\n' * 16),
         ('W STM8 main', ' stmia r8,{r0-r3,r5-r7,r12}\n' * 16), ('W STR VRAM', ' str r1,[r10,#64]\n' * 64), ('W STRH VRAM', ' strh r1,[r10,#64]\n' * 64), ('W LDRH VRAM', ' ldrh r1,[r10]\n' * 64),
         ('W LDM4 VRAM', ' ldmia r10,{r0-r3}\n' * 64), ('W STM4 VRAM', ' add r5,r10,#64\n' + ' stmia r5,{r0-r3}\n' * 64), ('W STR LDR main', ' str r1,[r8]\n ldr r2,[r8]\n' * 32),
         # skipped (the condition fails): 1S each by ARM's manual, whatever it is; 'then a use': two instructions
         ] + [('skip ' + t, ' cmp r0,r0\n' + k * 64) for t, k in (('LDR WRAM', ' ldrne r1,[sp]\n'), ('LDR, then a use', ' ldrne r1,[sp]\n add r2,r1,#1\n'), ('STR', ' strne r1,[sp]\n'),
          ('LDM8', ' ldmiane sp,{r0-r3,r5-r7,r12}\n'), ('STM8', ' stmiane sp,{r0-r3,r5-r7,r12}\n'), ('LDM8 with PC', ' ldmiane sp,{r0-r3,r5-r7,pc}\n'), ('LDR PC', ' ldrne pc,[sp]\n'),
          ('MUL', ' mulne r1,r2,r3\n'), ('SMULL', ' smullne r1,r2,r3,r5\n'), ('SWP', ' swpne r1,r2,[sp]\n'), ('shift by a register', ' addne r1,r2,r3,lsl r5\n'), ('B', ' bne .+8\n'), ('ADD', ' addne r1,r1,#1\n'),
          ('LDR main', ' ldrne r1,[r8]\n'), ('MRS', ' mrsne r1,cpsr\n'), ('MSR', ' msrne cpsr_f,r1\n'), ('SWI', ' swine 0\n'), ('MUL, then a use', ' mulne r1,r2,r3\n add r2,r1,#1\n'))] + [('run LDM8 WRAM', ' ldmia sp,{r0-r3,r5-r7,r12}\n' * 64), ('run SMULL', ' smull r1,r2,r3,r5\n' * 64), ('LDRH IO', ' ldr r5,=0x040001C0\n' + ' ldrh r1,[r5]\n' * 64)] + [
          # dsunits' SPI loops: 32 bytes; then a wake out of halt (rows.py: from WAKE to the mark)
          (f'SPI {n} {t}', f' ldr r1,=0x040001C0\n mov r2,#0x8800\n orr r2,r2,#{b}\n strh r2,[r1]\n mov r3,#32\n mov r2,#0\n' + (
              '1: strh r2,[r1,#2]\n2: ldrh r2,[r1]\n tst r2,#0x80\n bne 2b\n ldrh r2,[r1,#2]\n mov r2,#0\n subs r3,r3,#1\n bne 1b\n' if t == 'arm' else
              ' mov r5,#0x80\n adr r7,8f+1\n bx r7\n .thumb\n8:\n1: strh r2,[r1,#2]\n2: ldrh r7,[r1]\n tst r7,r5\n bne 2b\n ldrh r7,[r1,#2]\n subs r3,#1\n bne 1b\n adr r7,9f\n bx r7\n .balign 4\n .arm\n9:\n'))
          for n, b in (('4 MHz', 0), ('2 MHz', 1), ('1 MHz', 2)) for t in ('arm', 'thumb')] + [('halt', ' ldr r5,=0x0380F200\n str r5,[r5]\n ldr r5,=0x04000300\n mov r1,#0x8000\n strh r1,[r5]\n')]
    W += [('W LDR timer', ' mov r5,#0x04000000\n' + ' ldr r1,[r5,#0x100]\n' * 64), ('W LDRH SPICNT', ' ldr r5,=0x040001C0\n' + ' ldrh r1,[r5]\n' * 64), ('W STR I/O', ' mov r5,#0x04000000\n mov r1,#0\n' + ' str r1,[r5,#0x110]\n' * 64),
          ('W timer loop', ' mov r5,#0x04000000\n' + (' ldr r1,[r5,#0x100]\n' + ' add r2,r2,#1\n' * 7) * 16)]
    names = []
    for i, (t, k) in enumerate(K + [('VRAM ALU', None)]):
        a = f'k{i}' if k is not None else 'k0 + 0x04000000'
        if k is not None: main += f' .balign 64\nk{i}:\n{k}'
        wram += f' ldr r7,={a}\n mov lr,pc\n bx r7\n mov lr,pc\n bx r7\n' + mark(n) + ' mov lr,pc\n bx r7\n' + mark(n + 1) + ' .ltorg\n b 9f\n 9:\n'.replace(' .ltorg\n b 9f\n', ' b 9f\n .ltorg\n')
        names.append(t); n += 2
    for i, (t, k) in enumerate(W):
        wram += f' mov r4,#3\n5: ldr r9,=0x02004000\n ldr r10,=0x06000000\n' + mark(n) + k + mark(n + 1) + ' subs r4,r4,#1\n bne 5b\n b 9f\n .ltorg\n9:\n'
        names.append(t); n += 2
    (out / 'time.names').write_text('\n'.join(names) + '\n')
    counts = [256, 256, 128, 128, 64, 64, 256, 128, 128, 128, 128, 256] + [64] * 11 + [16] * 2 + [64] * 5 + [32] + [64] * 21 + [32] * 6 + [1] + [64] * 3 + [128]
    (out / 'time.counts').write_text(' '.join(map(str, counts)))
    wram += END
elif mode == 'r295':
    # the DS probe's own 18 loops (sw/hwref/arm7fetch): 4 and 16 rounds, each behind a warm one
    import json
    C = json.loads(Path('sw/hwref/arm7fetch/cases.json').read_text()); C = C if isinstance(C, list) else C['cases']
    main = Path('sw/hwref/arm7fetch/kernels.S').read_text().replace('.syntax unified', '').replace('.text\n', '\n')
    wram = ' ldr sp,=0x0380E000\n'; n = 0
    for c in C:
        for k in (4, 16):
            wram += f" ldr r7,=af_{c['name']}\n mov r0,#1\n mov lr,pc\n bx r7\n" + mark(n).replace('str r0', 'str r7') + f" mov r0,#{k}\n mov lr,pc\n bx r7\n" + mark(n + 1) + ' b 9f\n .ltorg\n9:\n'; n += 2
    (out / 'r295.names').write_text('\n'.join(c['name'] for c in C) + '\n'); wram += END
elif mode == 'data':
    # code in WRAM, so nothing but the port keeps the ARM7's loads and stores in main RAM and VRAM in order: runs of them on a few lines
    r = random.Random(int(sys.argv[3])); wram = ' ldr sp,=0x0380E000\n ldr r8,=0x02008000\n ldr r11,=0x06008000\n mov r6,#12\n b 1f\n .ltorg\n1:\n'
    for _ in range(700):
        bs = r.choice(('r8', 'r11')); o = 4 * r.randrange(24); c = r.randrange(10); q = r.randrange(4); L = '{' + ','.join(('r0', 'r1', 'r2', 'r3', 'r5', 'r7')[:r.randrange(2, 7)]) + '}\n'; z = r.choice(('', '', '', 'h', 'b'))
        wram += (f' str{z} r{q},[{bs},#{o}]\n ldr{z} r5,[{bs},#{o ^ r.choice((0, 0, 0, 4))}]\n' if c < 4 else f' ldr{z} r5,[{bs},#{o}]\n' if c < 6 else f' add r4,{bs},#{o}\n' + (' ldmia r4,' + L if c == 6 else ' stmia r4,' + L if c == 7 else ' swp r5,r2,[r4]\n') if c < 9 else
                 f' add r{q},r{q},#{r.randrange(1, 256)}\n')
        if _ % 60 == 59: wram += ' nop\n' * r.randrange(8)
    wram += ' subs r6,r6,#1\n beq 2f\n ldr r7,=1b\n bx r7\n2:\n' + END; main = ' nop\n'
elif mode == 'io':
    # loads and stores of IME, IE, IF, SPICNT and SPIDATA of every size between loads and stores of main RAM, VRAM and WRAM (nds_arm7_port QR); code in WRAM, or main RAM
    r = random.Random(int(sys.argv[3])); mn = len(sys.argv) > 4
    code = ' ldr r8,=0x02008000\n ldr r11,=0x06008000\n ldr r9,=0x04000200\n ldr r10,=0x040001C0\n ldr sp,=0x0380E000\n mov r6,#8\n b 1f\n .ltorg\n1:\n'
    for _ in range(600):
        c = r.randrange(16); q = r.randrange(4); d = r.choice(('r0', 'r1', 'r2', 'r3')); o = 4 * r.randrange(24); g = r.choice((8, 16, 20, 20)); z = r.choice(('', '', 'h', 'b')); y = r.choice((0, 0, 2 if z else 0, {'': 0, 'h': 2, 'b': 3}[z]))
        code += (f' str{z} r{q},[r9,#{g + y}]\n' + ' nop\n' * r.choice((0, 0, 0, 1, 2)) + f' ldr{z} {d},[r9,#{g + y}]\n' if c < 3 else f' ldr{z} {d},[r9,#{g + y}]\n' if c < 6 else
                 f' mov r5,#0x8800\n orr r5,r5,#{r.randrange(4)}\n strh r5,[r10]\n' if c == 6 else f' strh r{q},[r10,#2]\n' + ' nop\n' * r.choice((0, 0, 1)) + f' ldr{r.choice(("h", ""))} {d},[r10]\n' if c < 9 else
                 f' ldrh {d},[r10,#{r.choice((0, 0, 2))}]\n' if c < 11 else f' swp {d},r{q},[r12]\n'.replace('r12', 'r7').join((f' add r7,r9,#{g}\n', '')) if c == 11 else f' add r7,r9,#8\n ldmia r7,{{r0-r3}}\n' if c == 12 else
                 f' str{z} r{q},[{r.choice(("r8", "r11", "sp"))},#{o}]\n' if c == 13 else f' ldr{z} {d},[{r.choice(("r8", "r11", "sp"))},#{o}]\n' if c == 14 else f' add r{q},r{q},{d},lsl #{r.randrange(1, 9)}\n eor r{q},r{q},#{r.randrange(256)}\n')
    code += ' subs r6,r6,#1\n beq 2f\n ldr r7,=1b\n bx r7\n2:\n' + END
    wram, main = (' ldr r7,=0x02000000\n bx r7\n', code + ' .ltorg\n') if mn else (code, ' nop\n')
elif mode == 'far':
    # loads and stores of every size where the ARM7 has nothing (R125): 0x10000000 up at main RAM's, VRAM's, WRAM's and I/O's low bits, 0x4000 to
    # 0xFFFFFF, between loads and stores of the real words there; at the end a jump to a line of main RAM and from it to its mirror at 0x12000000
    r = random.Random(int(sys.argv[3])); wram = ' ldr sp,=0x0380E000\n ldr r8,=0x02008000\n ldr r11,=0x06008000\n mov r6,#4\n b 1f\n .ltorg\n1:\n'
    for i in range(400):
        c = r.randrange(12); o = 4 * r.randrange(24); z = r.choice(('', '', 'h', 'b')); q = r.randrange(4); lo = r.choice((0x02008000, 0x02008000, 0x06008000, 0x0380C000, 0x04000100, 0x05000000, 0x00000000))
        f = r.choice((0x4000, 0x7FC0, 0x10000, 0x17FC0, 0x18000, 0x8000, 0x1C000, 0x20000, 0x808000, 0xFF0100)) if c in (4, 5) else lo + (r.randrange(1, 16) << 28)
        L = '{' + ','.join(('r0', 'r1', 'r2', 'r3', 'r5', 'r7')[:r.randrange(2, 7)]) + '}\n'; w = r.choice(('r8', 'r11'))
        wram += f' ldr r9,=0x{f:08X}\n'
        wram += (f' ldr{z} r5,[r9,#{o}]\n' if c < 6 else f' str{z} r{q},[r9,#{o}]\n ldr r5,[r9,#{o}]\n' if c < 8 else f' ldmia r9,{L}' if c == 8 else f' stmia r9,{L}' if c == 9 else f' swp r5,r{q},[r9]\n' if c == 10 else f' str{z} r{q},[{w},#{o}]\n')
        wram += f' ldr{z} r7,[{w},#{o}]\n' * r.randrange(3) + f' add r{q},r{q},#{r.randrange(1, 256)}\n'
        if i % 40 == 39: wram += ' b 9f\n .ltorg\n9:\n'
    wram += ' subs r6,r6,#1\n beq 2f\n ldr r7,=1b\n bx r7\n2: ldr r0,=0x02000000\n ldr r1,=0x12000000\n bx r0\n .ltorg\n'; main = ' nop\n nop\n nop\n bx r1\n nop\n nop\n nop\n nop\n'
elif mode == 'hold':
    # a block store that a load of its own line sends off early, then a long time without another one: the ARM9 must go on (nds_fabric A7_BH)
    r = random.Random(int(sys.argv[3])); wram = ' ldr sp,=0x0380E000\n ldr r8,=0x02008000\n mov r6,#4\n b 1f\n .ltorg\n1:\n'
    for _ in range(60):
        o = 16 * r.randrange(6); L = ('{r0,r1}', '{r0-r2}', '{r0-r3}', '{r0-r3,r5}')[r.randrange(4)]
        wram += f' add r4,r8,#{o}\n stmia r4,{L}\n' + ' nop\n' * r.randrange(3) + (f' ldr r7,[r4,#{4 * r.randrange(4)}]\n' if r.randrange(3) else f' str r7,[r8,#{4 * r.randrange(24)}]\n') + f' mov r7,#{r.choice((200, 800))}\n2: subs r7,r7,#1\n bne 2b\n'
    wram += ' subs r6,r6,#1\n beq 2f\n ldr r7,=1b\n bx r7\n2:\n' + END; main = ' nop\n'
elif mode == 'fill':
    # the ARM7 fills main RAM with STM4 to the lower half of a line, SEED clocks of its own between two: beside +line9 (nds_fabric h9)
    wram = ' ldr sp,=0x0380E000\n ldr r8,=0x02008000\n ldr r7,=3000\n b 1f\n .ltorg\n1:\n stmia r8,{r0-r3}\n' + ' nop\n' * int(sys.argv[3]) + ' subs r7,r7,#1\n bne 1b\n' + END; main = ' nop\n'
elif mode == 'self':
    # short loops that rewrite a word of their own line, before or after it, while the line may still be coming in
    VR = ' + 0x04000000' if len(sys.argv) > 4 else ''; main = ''; n = 0
    for size in (3, 4, 8):                  # with the turn's own words: a loop the lines hold whole with the two words fetched behind it, and longer ones
        for at in range(size):
            for st in range(size):
                if st == at: continue
                for pad in (0, 4):
                    n += 1; body = [' nop\n'] * size; body[at] = f'f{n}: .word 0xE3A07001\n'; body[st] = f' str r9,f{n}\n'
                    main += ' .balign 32\n' + ' nop\n' * 7 + ' mov r2,#5\n' + ' nop\n' * pad + '1:' + ''.join(body) + (' eor r9,r9,#3\n' if size == 3 else ' add r9,r9,#1\n bic r9,r9,#0x80\n') + ' subs r2,r2,#1\n bne 1b\n'
    main = 'b0:\n' + main + ' ldr r12,=0x0380FF00\n str r0,[r12]\n b .\n .ltorg\n'
    wram = f' ldr sp,=0x0380E000\n ldr r8,=0x02008000\n ldr r9,=0xE3A07002\n ldr r7,=b0{VR}\n bx r7\n .ltorg\n'
else:
    r = random.Random(int(sys.argv[3])); N = 96
    main = ''
    for b in range(N):
        main += f'b{b}:\n'
        n = r.randrange(1, 16)          # stores into its own words, ahead of it and behind
        main += f' str r9,f{b}\n' + ' nop\n' * r.randrange(n) + f'f{b}: .word 0xE3A07001\n' + (f' str r10,f{b}\n' if r.randrange(2) else '')
        for _ in range(r.randrange(1, 22)):
            c = r.randrange(20); bs, o = r.choice(('r8', 'r8', 'r11')), 4 * r.randrange(64); L = ',{' + ','.join(('r0', 'r1', 'r2', 'r3', 'r5', 'r12')[:r.randrange(2, 7)]) + '}\n'
            main += (f' ldr r5,[{bs},#{o | 16}]\n ldr r5,[{bs},#{o & ~16}]\n' if c == 18 else f' ldr{r.choice(("", "", "h", "b"))} r5,[{bs},#{o + 0}]\n' if c > 17 else f' str{r.choice(("", "", "h", "b"))} r{r.randrange(4)},[{bs},#{o}]\n' if c == 17 else
                     f' ldr r5,[{bs},#{o}]\n add r{(o >> 2) % 4},r5,#{r.randrange(1, 256)}\n str r{(o >> 2) % 4},[{bs},#{o}]\n ldr r5,[{bs},#{o ^ r.choice((0, 0, 4, 32))}]\n' if c == 16 else f' add r4,{bs},#{o}\n ldmia r4{L}' if c in (14, 15) else
                     f' add r4,{bs},#{o}\n stmia r4{L}' if c == 13 else f' add r4,{bs},#{o}\n swp r5,r2,[r4]\n' if c == 12 else f' .word {0xE3A07000 | r.randrange(256):#x}\n' if c < 5 else f' add r{r.randrange(4)},r{r.randrange(4)},#{r.randrange(256)}\n' if c < 9 else
                     f' ldr r5,[r8,#{4*r.randrange(64)}]\n' if c == 9 else f' str r{r.randrange(4)},[r8,#{4*r.randrange(64)}]\n' if c == 10 else f' ldmia sp,{{r1-r{r.randrange(2,4)}}}\n')
        t = r.randrange(N) if r.randrange(3) else min(b + 1, N - 1)
        main += f' subs r6,r6,#1\n beq done\n tst r6,#{1 << r.randrange(4)}\n bne b{t}\n b b{r.randrange(N)}\n'
    main += 'done: ldr r12,=0x0380FF00\n str r0,[r12]\n b .\n .ltorg\n'
    VR = ' + 0x04000000' if len(sys.argv) > 4 else ''
    wram = f' ldr sp,=0x0380E000\n ldr r8,=0x02008000\n ldr r11,=0x06008000\n ldr r6,=1500\n ldr r9,=0xE3A07055\n ldr r10,=0xE3A07066\n ldr r7,=b0{VR}\n bx r7\n .ltorg\n'
s = out / f'{name}.s'
s.write_text(f'.syntax unified\n.arm\n.section .wram,"ax"\n.globl _start\n_start:\n{wram}\n .ltorg\n.section .main,"ax"\n{main}\n')
subprocess.run(['clang', '--target=arm-none-eabi', '-march=armv4t', '-fuse-ld=lld', '-nostdlib', '-Wl,--section-start=.wram=0x03800000', '-Wl,--section-start=.main=0x02000000', s, '-o', out / f'{name}.elf'], check=True)
for sec in ('wram', 'main'):
    subprocess.run(['llvm-objcopy', '-O', 'binary', '-j', '.' + sec, out / f'{name}.elf', out / f'{name}.{sec}'], check=True)
    b = (out / f'{name}.{sec}').read_bytes(); b += bytes(-len(b) % 4)
    (out / f'{name}.{sec}.hex').write_text(''.join(f'{int.from_bytes(b[i:i+4], "little"):08x}\n' for i in range(0, len(b), 4)))
