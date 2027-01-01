#import "PlinkCapture.h"
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>

#include <math.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "StreamRing.h"

typedef struct {
    float a1, a2, a3;
    float lp1a, lp1b, m1hp, m1lp, m2hp, m2lp, hp3a, hp3b;
    _Atomic uint32_t bands[5];
} CaptureBandMeter;

static inline uint32_t floatBits(float v) {
    uint32_t bits = 0;
    memcpy(&bits, &v, sizeof(bits));
    return bits;
}

static inline float bitsFloat(uint32_t bits) {
    float v = 0;
    memcpy(&v, &bits, sizeof(v));
    return v;
}

static void bandMeterInit(CaptureBandMeter *m, double sampleRate) {
    memset(m, 0, sizeof(*m));
    double fs = sampleRate < 8000.0 ? 8000.0 : sampleRate;
    double f1 = 220.0 < fs * 0.42 ? 220.0 : fs * 0.42;
    double f2 = 900.0 < fs * 0.42 ? 900.0 : fs * 0.42;
    double f3 = 3400.0 < fs * 0.42 ? 3400.0 : fs * 0.42;
    m->a1 = (float)(1.0 - exp(-2.0 * M_PI * f1 / fs));
    m->a2 = (float)(1.0 - exp(-2.0 * M_PI * f2 / fs));
    m->a3 = (float)(1.0 - exp(-2.0 * M_PI * f3 / fs));
    for (int i = 0; i < 5; ++i) atomic_init(&m->bands[i], 0);
}

static inline float bandMapDB(float rms, float tiltDB) {
    if (!isfinite(rms) || rms <= 1e-6f) return 0.0f;
    float norm = (20.0f * log10f(rms) + tiltDB + 52.0f) / 48.0f;
    return norm < 0.0f ? 0.0f : (norm > 1.0f ? 1.0f : norm);
}

static CaptureBandMeter * _Atomic activeMeterPtr = NULL;

static void meterTapPush(const float *samples, uint32_t count) {
    CaptureBandMeter *m = atomic_load_explicit(&activeMeterPtr, memory_order_acquire);
    if (!m || count == 0) return;
    float sum0 = 0, sum1 = 0, sum2 = 0, sum3 = 0, sumAll = 0;
    float a1 = m->a1, a2 = m->a2, a3 = m->a3;
    float lp1a = m->lp1a, lp1b = m->lp1b;
    float m1hp = m->m1hp, m1lp = m->m1lp;
    float m2hp = m->m2hp, m2lp = m->m2lp;
    float hp3a = m->hp3a, hp3b = m->hp3b;
    for (uint32_t i = 0; i < count; ++i) {
        float x = 0.5f * (samples[i * 2] + samples[i * 2 + 1]);
        sumAll += x * x;

        lp1a += a1 * (x - lp1a);
        lp1b += a1 * (lp1a - lp1b);
        sum0 += lp1b * lp1b;

        m1hp += a1 * (x - m1hp);
        float b1In = x - m1hp;
        m1lp += a2 * (b1In - m1lp);
        sum1 += m1lp * m1lp;

        m2hp += a2 * (x - m2hp);
        float b2In = x - m2hp;
        m2lp += a3 * (b2In - m2lp);
        sum2 += m2lp * m2lp;

        hp3a += a3 * (x - hp3a);
        float h1 = x - hp3a;
        hp3b += a3 * (h1 - hp3b);
        float h2 = h1 - hp3b;
        sum3 += h2 * h2;
    }
    m->lp1a = lp1a; m->lp1b = lp1b;
    m->m1hp = m1hp; m->m1lp = m1lp;
    m->m2hp = m2hp; m->m2lp = m2lp;
    m->hp3a = hp3a; m->hp3b = hp3b;
    float invN = 1.0f / (float)count;
    atomic_store_explicit(&m->bands[0], floatBits(bandMapDB(sqrtf(sum0 * invN), 0.0f)), memory_order_relaxed);
    atomic_store_explicit(&m->bands[1], floatBits(bandMapDB(sqrtf(sum1 * invN), 3.0f)), memory_order_relaxed);
    atomic_store_explicit(&m->bands[2], floatBits(bandMapDB(sqrtf(sum2 * invN), 6.0f)), memory_order_relaxed);
    atomic_store_explicit(&m->bands[3], floatBits(bandMapDB(sqrtf(sum3 * invN), 9.0f)), memory_order_relaxed);
    atomic_store_explicit(&m->bands[4], floatBits(bandMapDB(sqrtf(sumAll * invN), 0.0f)), memory_order_relaxed);
}

static atomic_uint captureRate;
#define STREAM_TAP(samples, count) stream_push(samples, count, atomic_load(&captureRate))
#define METER_TAP(samples, count) meterTapPush(samples, count)
#define AEQ_BLIND_HOST
#include "StereoBuffers.h"
#include "StreamRing.inc"

_Static_assert(ATOMIC_INT_LOCK_FREE == 2, "Audio thread requires lock-free counters");

typedef struct {
    PlinkDSP *engine;
    BlindMix *mix;
    CaptureBandMeter meter;
    float scratch[2 * ChunkFrames];
    atomic_uint callbacks, valid;
} RenderState;

struct PlinkCapture {
    AudioObjectID tap;
    AudioDeviceID aggregate;
    AudioDeviceIOProcID io;
    RenderState *render;
    bool started, stopPending;
    double rate, lastProgress;
    unsigned lastValid;
    char error[256];
};

// HAL callback. No property queries, Foundation, allocation, locks, or logging.
// Heartbeat measures valid buffers, including all-zero buffers during pauses.
static OSStatus renderAudio(AudioObjectID device, const AudioTimeStamp *now,
                            const AudioBufferList *input, const AudioTimeStamp *inputTime,
                            AudioBufferList *output, const AudioTimeStamp *outputTime,
                            void *context) {
    (void)device; (void)now; (void)inputTime; (void)outputTime;
    RenderState *r = context;
    atomic_store_explicit(&activeMeterPtr, &r->meter, memory_order_release);
    bool ok = processStereo(r->engine, r->mix, r->scratch, input, output);
    atomic_store_explicit(&activeMeterPtr, NULL, memory_order_release);
    atomic_fetch_add_explicit(&r->callbacks, 1, memory_order_relaxed);
    if (ok) atomic_fetch_add_explicit(&r->valid, 1, memory_order_relaxed);
    return noErr;
}

PlinkCapture *pc_create(void) {
    return calloc(1, sizeof(PlinkCapture));
}

bool pc_stop(PlinkCapture *c) {
    if (!c) return true;
    if (c->started || c->stopPending)
        c->stopPending = AudioDeviceStop(c->aggregate, c->io) != noErr;
    c->started = false;
    if (c->io && AudioDeviceDestroyIOProcID(c->aggregate, c->io) == noErr)
        c->io = NULL;
    if (c->aggregate && AudioHardwareDestroyAggregateDevice(c->aggregate) == noErr) {
        c->aggregate = kAudioObjectUnknown;
        c->io = NULL;
    }
    if (!c->io) c->stopPending = false;
    if (c->tap && AudioHardwareDestroyProcessTap(c->tap) == noErr)
        c->tap = kAudioObjectUnknown;

    // A surviving IOProc can still call back. Keep its context and handles
    // for a retry, even if the device stop call appeared to succeed.
    if (c->render && !c->io) {
        blind_free(c->render->mix);
        pa_destroy(c->render->engine);
        free(c->render);
        c->render = NULL;
    }
    c->rate = 0;
    if (c->aggregate || c->tap || c->io) {
        snprintf(c->error, sizeof(c->error), "Could not release the audio route. Quit AEQ and check playback.");
        return false;
    }
    return true;
}

void pc_destroy(PlinkCapture *c) {
    pc_stop(c);
    free(c);
}

const char *pc_error(PlinkCapture *c) {
    return c ? c->error : "Could not allocate the audio session.";
}

BlindMix *pc_mix(PlinkCapture *c) { return c && c->started ? c->render->mix : NULL; }

double pc_rate(PlinkCapture *c) { return c ? c->rate : 0; }

PlinkDSP *pc_dsp(PlinkCapture *c) {
    return c && c->started ? c->render->engine : NULL;
}

static bool fail(PlinkCapture *c, const char *reason, OSStatus status) {
    if (status) snprintf(c->error, sizeof(c->error), "%s (Core Audio %d)", reason, (int)status);
    else snprintf(c->error, sizeof(c->error), "%s", reason);
    pc_stop(c);
    return false;
}

static OSStatus readGlobal(AudioObjectID object, AudioObjectPropertySelector key,
                           void *value, UInt32 bytes) {
    AudioObjectPropertyAddress addr = {key, kAudioObjectPropertyScopeGlobal,
                                        kAudioObjectPropertyElementMain};
    UInt32 size = bytes;
    OSStatus status = AudioObjectGetPropertyData(object, &addr, 0, NULL, &size, value);
    if (status == noErr && size != bytes) return kAudioHardwareBadPropertySizeError;
    return status;
}

enum { MaxStreams = 32 };

static int streamIDs(AudioDeviceID device, AudioObjectPropertyScope scope,
                     AudioStreamID streams[MaxStreams]) {
    AudioObjectPropertyAddress addr = {kAudioDevicePropertyStreams, scope,
                                        kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(device, &addr, 0, NULL, &size) != noErr ||
        size > MaxStreams * sizeof(AudioStreamID)) return -1;
    if (!size) return 0;
    if (AudioObjectGetPropertyData(device, &addr, 0, NULL, &size, streams) != noErr)
        return -1;
    return (int)(size / sizeof(AudioStreamID));
}

static bool stereoFloat(const AudioStreamBasicDescription *f, double rate) {
    UInt32 channels = (f->mFormatFlags & kAudioFormatFlagIsNonInterleaved) ? 1 : 2;
    return f->mFormatID == kAudioFormatLinearPCM &&
           (f->mFormatFlags & kAudioFormatFlagIsFloat) &&
           !(f->mFormatFlags & kAudioFormatFlagIsBigEndian) &&
           f->mChannelsPerFrame == 2 && f->mBitsPerChannel == 32 &&
           f->mBytesPerFrame == channels * sizeof(float) &&
           isfinite(f->mSampleRate) && fabs(rate - f->mSampleRate) < 0.5;
}

static bool stereoStream(AudioStreamID stream, double rate) {
    AudioStreamBasicDescription f = {0};
    return readGlobal(stream, kAudioStreamPropertyVirtualFormat, &f, sizeof(f)) == noErr &&
           stereoFloat(&f, rate);
}

static bool aggregateReady(PlinkCapture *c) {
    AudioStreamID streams[MaxStreams];
    return streamIDs(c->aggregate, kAudioObjectPropertyScopeOutput, streams) == 1 &&
           stereoStream(streams[0], c->rate) &&
           streamIDs(c->aggregate, kAudioObjectPropertyScopeInput, streams) == 1 &&
           stereoStream(streams[0], c->rate);
}

bool pc_start(PlinkCapture *c, uint32_t expectedDevice,
              void (^configure)(PlinkDSP *), bool (^stillWanted)(void)) {
    if (!c) return false;
    if (!pc_stop(c)) return false;
    c->error[0] = 0;

    AudioDeviceID device = kAudioObjectUnknown;
    OSStatus status = readGlobal(kAudioObjectSystemObject,
        kAudioHardwarePropertyDefaultOutputDevice, &device, sizeof(device));
    if (status || !device) return fail(c, "No default output device.", status);
    if (device != expectedDevice || !stillWanted())
        return fail(c, "Output changed or start cancelled.", 0);
    CFStringRef uid = NULL;
    status = readGlobal(device, kAudioDevicePropertyDeviceUID, &uid, sizeof(uid));
    NSString *outputUID = CFBridgingRelease(uid);
    if (status || !outputUID.length) return fail(c, "Cannot identify this output.", status);
    status = readGlobal(device, kAudioDevicePropertyNominalSampleRate, &c->rate, sizeof(c->rate));
    if (status || !isfinite(c->rate) || c->rate < 8000 || c->rate > 384000)
        return fail(c, "Unsupported device sample rate.", status);

    AudioStreamID streams[MaxStreams];
    if (streamIDs(device, kAudioObjectPropertyScopeOutput, streams) != 1 ||
        !stereoStream(streams[0], c->rate))
        return fail(c, "Choose a stereo Float32 output in Audio MIDI Setup.", 0);
    int physicalInputs = streamIDs(device, kAudioObjectPropertyScopeInput, streams);
    // Never infer tap identity from ordering among physical inputs.
    if (physicalInputs != 0)
        return fail(c, "Choose an output-only stereo device. Duplex inputs cannot be safely isolated.", 0);

    // Refuse to start if the HAL cannot exclude this renderer from its own tap.
    pid_t pid = getpid();
    AudioObjectID own = kAudioObjectUnknown;
    AudioObjectPropertyAddress translate = {kAudioHardwarePropertyTranslatePIDToProcessObject,
        kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 size = sizeof(own);
    status = AudioObjectGetPropertyData(kAudioObjectSystemObject, &translate,
                                         sizeof(pid), &pid, &size, &own);
    if (status || !own) return fail(c, "Cannot exclude AEQ from capture. Try again.", status);

    CATapDescription *description = [[CATapDescription alloc]
        initExcludingProcesses:@[@(own)] andDeviceUID:outputUID withStream:0];
    if (!description) return fail(c, "Could not describe this output stream.", 0);
    description.name = @"AEQ";
    description.UUID = NSUUID.UUID;
    description.privateTap = YES;
    description.muteBehavior = CATapMutedWhenTapped;
    status = AudioHardwareCreateProcessTap(description, &c->tap);
    if (status || !c->tap)
        return fail(c, "Cannot create tap. Check System Audio Recording permission.", status);
    AudioStreamBasicDescription format = {0};
    status = readGlobal(c->tap, kAudioTapPropertyFormat, &format, sizeof(format));
    if (status || !stereoFloat(&format, c->rate))
        return fail(c, "Tap and output formats must be matching stereo Float32.", status);

    // One callback for input and output, clocked by the actual playback device.
    // Never set the system default or the device volume. With tap auto-start
    // disabled the callback runs even when all other apps have paused.
    NSDictionary *config = @{
        @kAudioAggregateDeviceNameKey: @"AEQ",
        @kAudioAggregateDeviceUIDKey: NSUUID.UUID.UUIDString,
        @kAudioAggregateDeviceIsPrivateKey: @YES,
        @kAudioAggregateDeviceIsStackedKey: @NO,
        @kAudioAggregateDeviceMainSubDeviceKey: outputUID,
        @kAudioAggregateDeviceSubDeviceListKey: @[@{ @kAudioSubDeviceUIDKey: outputUID }],
        @kAudioAggregateDeviceTapAutoStartKey: @NO,
        @kAudioAggregateDeviceTapListKey: @[@{
            @kAudioSubTapUIDKey: description.UUID.UUIDString,
            @kAudioSubTapDriftCompensationKey: @YES,
            @kAudioSubTapDriftCompensationQualityKey: @(kAudioAggregateDriftCompensationMaxQuality)
        }]
    };
    status = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)config, &c->aggregate);
    if (status || !c->aggregate) return fail(c, "Cannot attach this output to the tap.", status);

    // Some drivers publish aggregate streams asynchronously. Only the control
    // thread waits, for up to 200 ms. No audio has been muted at this point.
    for (int attempt = 0; !aggregateReady(c); ++attempt) {
        if (attempt == 20)
            return fail(c, "The output did not expose a compatible stereo route.", 0);
        usleep(10000);
    }

    c->render = calloc(1, sizeof(RenderState));
    if (!c->render) return fail(c, "Cannot allocate audio buffers.", 0);
    atomic_init(&c->render->callbacks, 0);
    atomic_init(&c->render->valid, 0);
    bandMeterInit(&c->render->meter, c->rate);
    c->render->engine = pa_create(c->rate);
    c->render->mix = blind_create(c->rate);
    if (!c->render->mix || !c->render->engine) return fail(c, "Could not initialize the audio engine.", 0);
    atomic_store(&captureRate, (unsigned)c->rate);
    configure(c->render->engine);
    status = AudioDeviceCreateIOProcID(c->aggregate, renderAudio, c->render, &c->io);
    if (status || !c->io) return fail(c, "Could not register the audio callback.", status);
    AudioDeviceID current = 0;
    status = readGlobal(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice,
                        &current, sizeof(current));
    if (status || current != device || !stillWanted()) return fail(c, "Output changed. Retry on the new device.", status);
    status = AudioDeviceStart(c->aggregate, c->io);
    if (status)
        return fail(c, "Cannot start. Allow System Audio Recording in Privacy & Security.", status);
    c->started = true;
    if (!stillWanted()) return fail(c, "Output changed or start cancelled.", 0);
    c->lastValid = 0;
    c->lastProgress = NSProcessInfo.processInfo.systemUptime;
    return true;
}

bool pc_healthy(PlinkCapture *c) {
    if (!c || !c->started) return false;
    double now = NSProcessInfo.processInfo.systemUptime;
    unsigned valid = atomic_load_explicit(&c->render->valid, memory_order_relaxed);
    if (valid != c->lastValid) {
        c->lastValid = valid;
        c->lastProgress = now;
    }
    if (now - c->lastProgress < 2.0) return true;
    unsigned total = atomic_load_explicit(&c->render->callbacks, memory_order_relaxed);
    return fail(c, total != valid ? "The device stopped delivering valid stereo buffers."
                                 : "Audio callback stalled. Check System Audio Recording access.", 0);
}

void pc_bands(PlinkCapture *c, float *out) {
    if (!out) return;
    if (!c || !c->started || !c->render) {
        for (int i = 0; i < 5; ++i) out[i] = 0.0f;
        return;
    }
    for (int i = 0; i < 5; ++i) {
        out[i] = bitsFloat(atomic_load_explicit(&c->render->meter.bands[i], memory_order_relaxed));
    }
}
