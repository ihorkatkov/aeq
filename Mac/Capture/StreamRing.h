#ifndef AEQ_RING_H
#define AEQ_RING_H
#include <stdint.h>
#include <stdbool.h>

// One HAL producer and one encoder. Static storage outlives even failed HAL teardown.
void stream_mode(uint32_t generation, bool mute);
bool stream_push(const float *stereo, uint32_t frames, uint32_t rate);
uint32_t stream_pop(float *stereo, uint32_t *rate, uint32_t generation);
#endif
