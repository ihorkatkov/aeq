/* Reference stream for the packaged WebAssembly renderer. Inputs are impulses
   and deterministic test noise. No files or access to audio devices required. */
#include "PlinkDSP.h"
#include <stdio.h>
#include <stdint.h>
int main(void) {
    for (unsigned r = 0; r < 2; r++) {
        PlinkDSP *d = pa_create(r ? 48000 : 44100);
        if (!d) return 1;
        uint32_t seed = 59;
        for (int n = 0; n < 128; n++) {
            float block[256];
            if (n == 0) pa_configure(d,1,0,0,0,1,0,0);
            if (n == 37) pa_configure(d,2,2,-1,0.5,1.12f,0.17f,0);
            if (n == 65) pa_reference(d,2,2,-1,0.5);
            if (n == 88) pa_configure(d,0,0,0,0,1,0,0);
            if (n == 100) pa_effects(d,3,2,0,0,1.15f,.25f,.75f,.5f);
            if (n == 115) pa_effects(d,4,0,0,0,1,0,1,1);
            for (int i = 0; i < 256; i++) {
                seed = seed * 1664525u + 1013904223u;
                block[i] = n ? ((int)(seed >> 16) - 32768) / 65536.f : (i == 0 ? 0.9f : 0);
            }
            pa_process(d, block, 128);
            if (fwrite(block,sizeof(float),256,stdout) != 256) return 2;
        }
        pa_destroy(d);
    }
    PlinkDSP *fx = pa_create(48000);
    if (!fx) return 1;
    pa_effects(fx,0,0,0,0,1,0,1,1);
    float pulse[8192]={.05f};
    pa_process(fx,pulse,4096);
    pa_destroy(fx);
    if (fwrite(pulse,sizeof(float),8192,stdout)!=8192) return 2;
    return 0;
}
