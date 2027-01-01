#ifndef PLINK_DSP_H
#define PLINK_DSP_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct PlinkDSP PlinkDSP;

/* An engine belongs to one stereo stream with an immutable rate (8-384 kHz).
   New instances start flat. Stop rendering and control calls before destroying.
   All pointer-taking functions tolerate NULL. */
PlinkDSP *pa_create(double sample_rate);
void pa_destroy(PlinkDSP *engine);

/* Publish an immutable update from ONE serialized control thread. Rapid edits
   coalesce during a 25 ms crossfade. The first update before rendering applies
   immediately. Presets: 0 = Studio Flat, 1 = Aventho Clarity, 2 = Aventho Deep,
   3 = AirPods Pro, 4 = Sony WH-1000XM.
   EQ trims [-6,+6] dB. Width [0.5,1.5], neutral 1. Crossfeed [0,1], neutral 0.
   A nonzero bypass selects a dry path; only invalid/out-of-range input is guarded. */
void pa_configure(PlinkDSP *engine, int preset, float bass_db, float presence_db,
                  float air_db, float width, float crossfeed, int bypass);

/* Absolute Space and Boost amounts in [0,1]. Boost adds up to 1.6x gain at
   low levels, tapering with stereo RMS. Both configuration APIs use a linked
   4x peak guard for active filters, non-neutral width, crossfeed, Space or
   Boost. They share one pa_effect_delay (32 frames), even at zero Boost.
   Neutral Flat, bypass and trim-only reference have zero steady delay. */
void pa_effects(PlinkDSP *, int preset, float bass, float presence, float air,
                float width, float crossfeed, float space, float boost);
int pa_effect_delay(double sample_rate);

/* A/B comparison with the same static preamp trim as the tuned signal.
   This dry path skips filters and spatial processing. It is not LUFS matching.
   pa_reference has the same control-thread requirements as pa_configure. */
void pa_reference(PlinkDSP *engine, int preset, float bass_db, float presence_db, float air_db);
double pa_trim_db(double sample_rate, int preset, float bass_db, float presence_db, float air_db);

/* ONE audio thread. In-place, interleaved Float32 stereo, no locks, allocation
   or I/O. A frame is one L+R pair. pa_peak is safe to poll from other threads.
   It returns post-guard sample amplitude in [0,1], decaying with a 300 ms time
   constant while the stream renders. For a finite wet stream, process and
   retain at least pa_effect_delay(rate) silent input frames after EOF. More
   silence may be needed for filter or room decay. Cutting rendered output
   abruptly can introduce a new peak beyond the limiter. */
void pa_process(PlinkDSP *engine, float *interleaved_stereo, uint32_t frames);
float pa_peak(PlinkDSP *engine);
/* Render thread only. Stable latency, or -1 during a pending edit/fade. */
int pa_render_delay(const PlinkDSP *engine);

/* UI helper in dB. Includes the active static EQ and preamp, excludes width,
   crossfeed and peak protection. Returns 0 for an invalid rate or frequency. */
double pa_response(double sample_rate, int preset, float bass_db,
                   float presence_db, float air_db, double frequency_hz);

#ifdef __cplusplus
}
#endif
#endif
