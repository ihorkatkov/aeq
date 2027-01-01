#ifndef PLINK_STEREO_BUFFERS_H
#define PLINK_STEREO_BUFFERS_H

// AudioBufferList and PlinkDSP are declared by the including translation unit.
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

enum { ChunkFrames = 512 };
typedef struct {
    float *left, *right;
    uint32_t stride, frames;
} StereoView;

// Capture rejects physical input streams before creating the tap. The adapter
// tolerates leading null buffers but never reads an additional live stream.
static bool stereoView(const AudioBufferList *list, bool input, StereoView *view) {
    if (!list || !list->mNumberBuffers) return false;
    uint32_t n = list->mNumberBuffers;
    const AudioBuffer *end = &list->mBuffers[n - 1];
    if (!end->mData || !end->mDataByteSize) return false;
    if (end->mNumberChannels == 2) {
        if ((!input && n != 1) || end->mDataByteSize % (2 * sizeof(float))) return false;
        view->left = end->mData;
        view->right = view->left + 1;
        view->stride = 2;
    } else {
        if (n < 2 || (!input && n != 2) || end->mNumberChannels != 1 ||
            end->mDataByteSize % sizeof(float)) return false;
        const AudioBuffer *first = &list->mBuffers[n - 2];
        if (!first->mData || first->mNumberChannels != 1 ||
            first->mDataByteSize != end->mDataByteSize) return false;
        view->left = first->mData;
        view->right = end->mData;
        view->stride = 1;
    }
    if (input) {
        // Reject any additional live input if the driver layout changes.
        uint32_t firstTap = n - (view->stride == 2 ? 1u : 2u);
        for (uint32_t i = 0; i < firstTap; ++i) {
            if (list->mBuffers[i].mData) return false;
        }
    }
    view->frames = (uint32_t)(end->mDataByteSize / (view->stride * sizeof(float)));
    return true;
}

static void clearOutput(AudioBufferList *out) {
    if (!out) return;
    for (uint32_t i = 0; i < out->mNumberBuffers; ++i) {
        AudioBuffer *b = &out->mBuffers[i];
        if (b->mData) memset(b->mData, 0, b->mDataByteSize);
    }
}

#ifndef STREAM_TAP
#define STREAM_TAP(samples, count) false
#endif
#ifndef METER_TAP
#define METER_TAP(samples, count) ((void)0)
#endif
static bool processStereo(PlinkDSP *engine,
#ifdef AEQ_BLIND_HOST
                          BlindMix *mix,
#endif
                          float *scratch,
                          const AudioBufferList *input, AudioBufferList *output) {
    StereoView src, dst;
    if (!stereoView(input, true, &src) || !stereoView(output, false, &dst) ||
        src.frames != dst.frames) {
        clearOutput(output);
        return false;
    }
    for (uint32_t offset = 0; offset < src.frames; ) {
        uint32_t count = src.frames - offset;
        if (count > ChunkFrames) count = ChunkFrames;
        for (uint32_t i = 0; i < count; ++i) {
            uint32_t k = (offset + i) * src.stride;
            scratch[i * 2] = src.left[k];
            scratch[i * 2 + 1] = src.right[k];
        }
#ifdef AEQ_BLIND_HOST
        blind_render(mix, engine, scratch, count);
#else
        pa_process(engine, scratch, count);
#endif
        METER_TAP(scratch, count);
        if (STREAM_TAP(scratch, count)) memset(scratch, 0, count * 2 * sizeof(float));
        for (uint32_t i = 0; i < count; ++i) {
            uint32_t k = (offset + i) * dst.stride;
            dst.left[k] = scratch[i * 2];
            dst.right[k] = scratch[i * 2 + 1];
        }
        offset += count;
    }
    return true;
}
#endif
