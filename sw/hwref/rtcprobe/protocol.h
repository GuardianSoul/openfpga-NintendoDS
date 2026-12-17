// rtcprobe v1: ARM9 <-> ARM7 messages (PXI user channel 0).
#pragma once
#define RP_CH   PxiChannel_User0
#define RP_PING 0x90u   // ARM7 answers with its log's offset in main RAM
#define RP_RUN  0x91u   // ARM7 runs the probe, then sends RP_DONE
#define RP_DONE 0x92u
