// gxtime's bounded GX waits (gx_wait, gx_put, the engine recovery), unchanged: gxtime/run.itcm.c built again with
// its sample buffers cut to the minimum, because the speed-trip hwref.nds shares ITCM with gxtest and gxlatency
// (each has its own copy of the 1,024-sample buffer). gxread uses only gx_wait and gx_put.
#undef MAX_SAMPLES
#define MAX_SAMPLES 2
#include "../gxtime/run.itcm.c"
