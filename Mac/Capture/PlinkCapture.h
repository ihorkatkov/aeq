#ifndef PLINK_CAPTURE_H
#define PLINK_CAPTURE_H

#import <Foundation/Foundation.h>
#include <stdbool.h>
#include "../../Shared/BlindMix.h"

#ifdef __cplusplus
extern "C" {
#endif

/// Call the control API from one serial thread. The HAL owns the render thread.
/// Capture pointers may be NULL. After failure, pc_stop retries any incomplete teardown.
typedef struct PlinkCapture PlinkCapture;
PlinkCapture * _Nullable pc_create(void);
void pc_destroy(PlinkCapture * _Nullable capture);
/// Prepare the expected output and configure its DSP before playback. The
/// control thread checks stillWanted during setup and around AudioDeviceStart.
/// Neither block runs on the render thread.
bool pc_start(PlinkCapture * _Nullable capture, uint32_t expectedDevice,
              void (^ _Nonnull configure)(PlinkDSP * _Nonnull),
              bool (^ _Nonnull stillWanted)(void));
/// False means a HAL handle is still retained. Check pc_error and retry.
bool pc_stop(PlinkCapture * _Nullable capture);

/// Borrowed until stop, restart, or a failed health check. Never call pa_destroy
/// or pa_process on this engine from the UI.
PlinkDSP * _Nullable pc_dsp(PlinkCapture * _Nullable capture);
BlindMix * _Nullable pc_mix(PlinkCapture * _Nullable capture);
double pc_rate(PlinkCapture * _Nullable capture);
const char * _Nonnull pc_error(PlinkCapture * _Nullable capture);

/// Poll periodically while running. Automatically stops on a stalled or invalid
/// stream. Complete silence is valid audio and does not indicate a fault.
bool pc_healthy(PlinkCapture * _Nullable capture);

/// Read the latest lock-free normalized post-DSP audio spectrum bands:
/// out[0..3] = Bass, Low-Mid, Presence, Air; out[4] = overall RMS (all 0.0..1.0).
void pc_bands(PlinkCapture * _Nullable capture, float * _Nonnull out);

#ifdef __cplusplus
}
#endif
#endif
