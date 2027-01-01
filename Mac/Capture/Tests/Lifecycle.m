// Exercise production capture setup and cleanup with every HAL operation stubbed.
// No devices are enumerated, created or started. The real DSP runs on test memory.
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#include <assert.h>

static int inputs, taps, aggregates, callbacks, starts, stops;
static bool rejectStart, rejectDetach, rejectStop, rejectTapDestroy, prepared;
static OSStatus get(AudioObjectID object, const AudioObjectPropertyAddress *addr,
                    UInt32 *bytes, void *data) {
    switch (addr->mSelector) {
        case kAudioHardwarePropertyDefaultOutputDevice: *(UInt32 *)data = 42; break;
        case kAudioHardwarePropertyTranslatePIDToProcessObject: *(UInt32 *)data = 43; break;
        case kAudioDevicePropertyDeviceUID: *(CFStringRef *)data = CFRetain(CFSTR("test.device")); break;
        case kAudioDevicePropertyNominalSampleRate: *(Float64 *)data = 48000; break;
        case kAudioDevicePropertyStreams: *(UInt32 *)data = 99; break;
        case kAudioStreamPropertyVirtualFormat:
        case kAudioTapPropertyFormat:
            *(AudioStreamBasicDescription *)data = (AudioStreamBasicDescription){
                .mFormatID=kAudioFormatLinearPCM, .mFormatFlags=kAudioFormatFlagIsFloat,
                .mSampleRate=48000, .mBitsPerChannel=32, .mBytesPerFrame=8, .mChannelsPerFrame=2 };
            break;
        default: abort();
    }
    return noErr;
}

static OSStatus sizeFor(AudioObjectID object, const AudioObjectPropertyAddress *addr, UInt32 *bytes) {
    assert(addr->mSelector == kAudioDevicePropertyStreams);
    *bytes = sizeof(AudioStreamID);
    if (object == 42 && addr->mScope == kAudioObjectPropertyScopeInput) {
        if (inputs < 0) return -1;
        *bytes *= inputs;
    }
    return noErr;
}

#define AudioObjectGetPropertyData(obj,addr,q,x,n,d) get(obj,addr,n,d)
#define AudioObjectGetPropertyDataSize(obj,addr,q,x,n) sizeFor(obj,addr,n)
#define AudioHardwareCreateProcessTap(desc,out) (++taps, *(out)=10, noErr)
#define AudioHardwareCreateAggregateDevice(config,out) ((void)(config), ++aggregates, *(out)=11, noErr)
#define AudioDeviceCreateIOProcID(dev,fn,ctx,out) (++callbacks, *(out)=(fn), noErr)
#define AudioDeviceStart(dev,io) (assert(prepared), rejectStart ? -1 : (++starts, noErr))
#define AudioDeviceStop(dev,io) (++stops, rejectStop ? -1 : noErr)
#define AudioDeviceDestroyIOProcID(dev,io) (rejectDetach ? -1 : (--callbacks, noErr))
#define AudioHardwareDestroyAggregateDevice(dev) (rejectDetach ? -1 : (--aggregates, noErr))
#define AudioHardwareDestroyProcessTap(tap) (rejectTapDestroy ? -1 : (--taps, noErr))
#import "../PlinkCapture.m"

int main(void) {
    @autoreleasepool {
        PlinkCapture *capture = pc_create();
        void (^configure)(PlinkDSP *) = ^(PlinkDSP *dsp) {
            pa_configure(dsp, 1, 0, 0, 0, 1, 0, 0);
            prepared = true;
        };
        bool (^allowed)(void) = ^bool{ return true; };
        for (inputs = -1; inputs <= 1; inputs += 2) {
            assert(!pc_start(capture, 42, configure, allowed));
            assert(!taps && !aggregates && !callbacks && !starts && !prepared);
        }
        inputs = 0;
        assert(!pc_start(capture, 41, configure, allowed));
        __block int checks = 0;
        assert(!pc_start(capture, 42, configure, ^bool{ return ++checks == 1; }));
        assert(prepared && !taps && !aggregates && !callbacks && !starts);
        rejectStart = true;
        assert(!pc_start(capture, 42, configure, allowed));
        assert(!taps && !aggregates && !callbacks && !starts);
        rejectStart = false;
        assert(pc_start(capture, 42, configure, allowed));
        assert(taps == 1 && callbacks == 1 && aggregates == 1 && starts == 1);
        float src[2048], out[2048], post[1024];
        for (int i = 0; i < 2048; ++i) src[i] = 0.1f * sinf(0.06f * i);
        AudioBufferList input = {1, {{2, sizeof(src), src}}};
        AudioBufferList output = {1, {{2, sizeof(out), out}}};
        uint32_t rate = 0;
        stream_mode(1, true);
        renderAudio(42, NULL, &input, NULL, &output, NULL, capture->render);
        for (int i = 0; i < 2048; ++i) assert(out[i] == 0);
        float liveBands[5] = {0};
        pc_bands(capture, liveBands);
        assert(liveBands[4] > 0.05f && (liveBands[0] > 0.05f || liveBands[1] > 0.05f || liveBands[2] > 0.05f));
        assert(stream_pop(post, &rate, 1) == 512 && rate == 48000);
        assert(fabsf(post[400]) > 1e-5f && post[400] != src[400]);
        stream_mode(2, false);
        renderAudio(42, NULL, &input, NULL, &output, NULL, capture->render);
        // Old generation still has a block in the ring. It must not be delivered.
        assert(stream_pop(post, &rate, 2) == 512 && !memcmp(post, out, sizeof(post)));
        assert(stream_pop(post, &rate, 2) == 512 && !memcmp(post, out + 1024, sizeof(post)));
        assert(!stream_pop(post, &rate, 2));
        for (int n = 0; n < Slots + 3; ++n) stream_push(post, 512, 48000);
        for (int n = 0; n < Slots; ++n) assert(stream_pop(post, &rate, 2) == 512);
        assert(!stream_pop(post, &rate, 2));
        stream_mode(0,false);
        puts("PASS post-DSP HAL render, speaker mute, generation flush and bounded overflow");
        rejectDetach = true;
        assert(!pc_stop(capture) && capture->render && !pc_dsp(capture));
        assert(!pc_start(capture, 42, configure, allowed) && starts == 1);
        rejectDetach = false;
        assert(pc_stop(capture) && !capture->render && stops == 1);
        assert(!taps && !aggregates && !callbacks);
        assert(pc_start(capture, 42, configure, allowed));
        rejectTapDestroy = true;
        assert(!pc_stop(capture) && taps == 1 && !callbacks && !aggregates);
        assert(!pc_start(capture, 42, configure, allowed) && starts == 2);
        rejectTapDestroy = false;
        assert(pc_stop(capture) && !taps);
        checks = 0;
        assert(!pc_start(capture, 42, configure, ^bool{ return ++checks <= 2; }));
        assert(checks == 3 && starts == 3 && stops == 3 && !taps && !callbacks && !aggregates);
        assert(pc_start(capture, 42, configure, allowed));
        rejectStop = rejectDetach = true;
        assert(!pc_stop(capture) && capture->stopPending && !pc_dsp(capture));
        rejectStop = rejectDetach = false;
        assert(pc_stop(capture) && !capture->stopPending && stops == 5 && !callbacks && !aggregates);
        pc_destroy(capture);
        puts("PASS stub HAL rejects duplex, unknown inputs, stale route, cancellation, start failure and failed detach");
    }
}
