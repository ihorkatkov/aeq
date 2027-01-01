#include "StreamRing.h"
enum { Slots = 128 };
static struct {
    unsigned generation, frames, rate;
    float samples[2 * ChunkFrames];
} blocks[Slots];
static atomic_uint producer, consumer, mode;

void stream_mode(uint32_t generation, bool mute) {
    atomic_store(&mode, (generation << 1) | mute);
}

bool stream_push(const float *stereo, uint32_t frames, uint32_t rate) {
    unsigned state = atomic_load_explicit(&mode, memory_order_acquire);
    if (state >> 1) {
        unsigned w = atomic_load_explicit(&producer, memory_order_relaxed);
        if (w - atomic_load_explicit(&consumer, memory_order_acquire) < Slots && frames <= ChunkFrames) {
            unsigned i = w % Slots;
            blocks[i].generation = state >> 1;
            blocks[i].frames = frames;
            blocks[i].rate = rate;
            memcpy(blocks[i].samples, stereo, frames * 2 * sizeof(float));
            atomic_store_explicit(&producer, w + 1, memory_order_release);
        }
    }
    return state & 1;
}

uint32_t stream_pop(float *stereo, uint32_t *rate, uint32_t generation) {
    unsigned r = atomic_load_explicit(&consumer, memory_order_relaxed);
    while (r != atomic_load_explicit(&producer, memory_order_acquire)) {
        unsigned i = r % Slots;
        unsigned n = blocks[i].generation == generation ? blocks[i].frames : 0;
        *rate = blocks[i].rate;
        if (n) memcpy(stereo, blocks[i].samples, n * 2 * sizeof(float));
        atomic_store_explicit(&consumer, ++r, memory_order_release);
        if (n) return n;
    }
    return 0;
}
