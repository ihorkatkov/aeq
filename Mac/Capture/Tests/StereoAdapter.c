/*
 * Portable buffer test with a stand-in for the HAL's variable-size list.
 * From the project root:
 * cc -std=c11 -ICore Mac/Capture/Tests/StereoAdapter.c Core/PlinkDSP.c -lm -o /tmp/plink-adapter-test
 */
#include <assert.h>
#include <stdio.h>
#include "PlinkDSP.h"

typedef struct { uint32_t mNumberChannels, mDataByteSize; void *mData; } AudioBuffer;
typedef struct { uint32_t mNumberBuffers; AudioBuffer mBuffers[3]; } AudioBufferList;
#include "../StereoBuffers.h"

int main(void) {
    enum { Frames = 1901 };
    float scratch[2 * ChunkFrames], in[2 * Frames], channels[2][Frames];
    float out[2 * Frames], split[2][Frames];
    for (int j = 0; j < Frames; ++j) {
        in[2 * j] = channels[0][j] = ((float)j / Frames) * 0.4f;
        in[2 * j + 1] = channels[1][j] = -((float)j / Frames) * 0.7f;
    }
    PlinkDSP *e = pa_create(44100);
    assert(e);
    pa_configure(e, 0, 0, 0, 0, 1, 0, 1);
    AudioBufferList pair = {1, {{2, sizeof(in), in}}};
    AudioBufferList two = {3, {{1, sizeof(channels[0]), NULL},
                              {1, sizeof(channels[0]), channels[0]},
                              {1, sizeof(channels[1]), channels[1]}}};
    AudioBufferList planar = {2, {{1, sizeof(split[0]), split[0]},
                                 {1, sizeof(split[1]), split[1]}}};
    AudioBufferList packed = {1, {{2, sizeof(out), out}}};
    for (int j = 0; j < 2; ++j) {
        memset(out, 0, sizeof(out));
        memset(split, 0, sizeof(split));
        assert(processStereo(e, scratch, j ? &pair : &two, &packed));
        assert(processStereo(e, scratch, j ? &pair : &two, &planar));
        assert(!memcmp(out, in, sizeof(in)) && !memcmp(channels, split, sizeof(channels)));
    }
    pair.mBuffers[0].mDataByteSize -= 1;
    assert(!processStereo(e, scratch, &pair, &packed));
    for (int j = 0; j < 2 * Frames; ++j) assert(out[j] == 0);
    two.mBuffers[0].mData = in;
    assert(!processStereo(e, scratch, &two, &planar));
    two.mBuffers[0].mData = NULL;
    two.mBuffers[2].mData = NULL;
    assert(!processStereo(e, scratch, &two, &planar));
    for (int j = 0; j < Frames; ++j) assert(split[0][j] == 0 && split[1][j] == 0);
    assert(!processStereo(e, scratch, NULL, NULL));
    memset(in, 0, sizeof(in));
    pair.mBuffers[0].mDataByteSize = sizeof(in);
    assert(processStereo(e, scratch, &pair, &packed));
    assert(!memcmp(out, in, sizeof(in)));
    pa_destroy(e);
    puts("PASS stereo adapter, four layouts, four chunks, disabled streams, malformed data, silence");
}
