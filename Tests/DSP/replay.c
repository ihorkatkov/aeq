#include "PlinkDSP.h"
#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    if (argc != 2) return 1;
    PlinkDSP *d = pa_create(48000);
    if (!d) return 2;
    fprintf(stderr,"%d\n",pa_effect_delay(48000));
    pa_effects(d, 0, 0, 0, 0, 1, 0, atoi(argv[1]), 1);
    float block[512];
    size_t n;
    while ((n = fread(block, 8, 256, stdin))) {
        pa_process(d, block, (uint32_t)n);
        if (fwrite(block, 8, n, stdout) != n) break;
    }
    pa_destroy(d);
    return ferror(stdin) || ferror(stdout);
}
