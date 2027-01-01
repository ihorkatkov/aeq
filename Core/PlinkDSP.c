#include "PlinkDSP.h"

#include <limits.h>
#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

/* The render path needs just a small mailbox index and a Float32 meter.
   Reject targets on which C11 would silently implement these with locks. */
_Static_assert(ATOMIC_INT_LOCK_FREE == 2, "PlinkDSP needs lock-free unsigned int");
_Static_assert(UINT_MAX == UINT32_MAX && sizeof(float) == sizeof(unsigned int),
               "PlinkDSP needs 32-bit float and unsigned int");

static const double tau = 6.283185307179586476925286766559;
enum { max_stages = 12, dirty = 4, slot_mask = 3 };

typedef struct {
    double b0, b1, b2, a1, a2;
} Biquad;

typedef struct {
    Biquad filters[max_stages];
    unsigned count;
    double gain, width, crossfeed, side_alpha, space, boost;
} Plan;

typedef struct {
    Plan plan;
    double z1[max_stages][2], z2[max_stages][2];
    double side_lp;
} Path;

static bool valid_rate(double rate) {
    return isfinite(rate) && rate >= 8000.0 && rate <= 384000.0;
}

static double bounded(double x, double lo, double hi, double fallback) {
    if (!isfinite(x)) return fallback;
    return x < lo ? lo : (x > hi ? hi : x);
}

static Biquad normalized(double b0, double b1, double b2, double a0,
                         double a1, double a2) {
    return (Biquad){ b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0 };
}

/* Bilinear-transform peaking and slope-1 shelving sections, in the
   conventional Audio EQ Cookbook parameterization. Keep all recursive
   arithmetic in double, even when the stream itself uses Float32. */
static void add_bell(Plan *p, double fs, double fc, double db, double q) {
    if (db == 0.0 || fc >= 0.495 * fs || p->count >= max_stages) return;
    double w = tau * fc / fs, a = pow(10.0, db / 40.0);
    double c = -2.0 * cos(w), alpha = sin(w) / (2.0 * q);
    p->filters[p->count++] = normalized(1 + alpha * a, c, 1 - alpha * a,
                                         1 + alpha / a, c, 1 - alpha / a);
}

static void add_shelf(Plan *p, double fs, double fc, double db, bool high) {
    if (db == 0.0 || fc >= 0.495 * fs || p->count >= max_stages) return;
    double w = tau * fc / fs, a = pow(10.0, db / 40.0);
    double c = cos(w), v = sqrt(2.0 * a) * sin(w);
    double x = a + 1.0, y = a - 1.0;
    if (high) {
        p->filters[p->count++] = normalized(
            a * (x + y * c + v), -2 * a * (y + x * c), a * (x + y * c - v),
            x - y * c + v, 2 * (y - x * c), x - y * c - v);
    } else {
        p->filters[p->count++] = normalized(
            a * (x - y * c + v), 2 * a * (y - x * c), a * (x - y * c - v),
            x + y * c + v, -2 * (y + x * c), x + y * c - v);
    }
}

static double power_at(const Plan *p, double w) {
    /* Evaluate on the unit circle after factoring out one sample of delay. */
    double c = cos(w), s = sin(w), ratio = 1.0;
    for (unsigned j = 0; j < p->count; ++j) {
        Biquad h = p->filters[j];
        double re = h.b1 + (h.b0 + h.b2) * c, im = (h.b0 - h.b2) * s;
        double dr = h.a1 + (1 + h.a2) * c, di = (1 - h.a2) * s;
        ratio *= (re * re + im * im) / (dr * dr + di * di);
    }
    return ratio;
}

static Plan make_plan(double rate, int preset, float bass, float presence,
                      float air, float width, float crossfeed) {
    Plan p = {0};
    p.width = bounded(width, 0.5, 1.5, 1.0);
    p.crossfeed = bounded(crossfeed, 0, 1, 0);
    // With Side reduced by 2b, hard-pan bleed/direct is b/(1-b).
    // Compensate the pole so this ratio has a 700 Hz corner at every mix.
    double bleed = .55 * p.crossfeed;
    double pole = tau * 700 / rate * (1 + bleed);
    p.side_alpha = pole / (2 + pole);
    p.crossfeed = 2 * bleed / (1 + bleed);
    p.gain = 1.0;
    if (preset == 1 || preset == 2) {
        p.gain = pow(10.0, -4.5 / 20.0);
        add_bell(&p, rate, 150, -1.6, 1.1);
        add_bell(&p, rate, 1150, -0.8, 1.1);
        add_bell(&p, rate, 2450, 2.4, 1.15);
        add_bell(&p, rate, 3850, 1.2, 1.7);
        add_bell(&p, rate, 8450, -0.9, 2.0);
        if (preset == 2) add_bell(&p, rate, 55, 3.0, 0.8);
    } else if (preset == 3) {
        add_shelf(&p, rate, 120, -.75, false);
        add_bell(&p, rate, 2600, .75, 1);
        add_shelf(&p, rate, 10000, .5, true);
    } else if (preset == 4) {
        add_bell(&p, rate, 175, -2.75, .85);
        add_bell(&p, rate, 3150, 1.75, 1);
        add_shelf(&p, rate, 10000, .5, true);
    }

    add_shelf(&p, rate, 120, bounded(bass, -6, 6, 0), false);
    add_bell(&p, rate, 2600, bounded(presence, -6, 6, 0), 1.0);
    add_shelf(&p, rate, 10000, bounded(air, -6, 6, 0), true);

    /* Preserve preset trim. If the combined curve needs more headroom, reduce
       gain only by the missing amount. Only boosts can use extra headroom.
       This sweep runs on the control thread, never the audio render thread. */
    if (preset == 3 || preset == 4 || bass > 0 || presence > 0 || air > 0) {
        double top = tau * 0.5, w = tau * 10 / rate;
        double peak = fmax(power_at(&p, 0), power_at(&p, top));
        for (; w < top; w *= 1.025) peak = fmax(peak, power_at(&p, w));
        p.gain = fmin(p.gain, 1.0 / sqrt(peak));
    }
    return p;
}

double pa_response(double fs, int preset, float bass, float presence, float air,
                   double hz) {
    if (!valid_rate(fs) || !isfinite(hz) || hz < 0 || hz > fs * 0.5) return 0;
    /* A graph requests many points on the same curve. Cache just this UI
       thread's coefficients to run the headroom sweep once per edit. No
       render path accesses thread-local storage. */
    typedef struct {
        double fs;
        int preset;
        float bass, presence, air;
        Plan plan;
    } Curve;
#if defined(__wasm__) && defined(PLINK_SINGLE_INSTANCE_THREAD)
    /* The offline lab creates one independent WASM instance per thread. */
    static Curve curve;
#else
    static _Thread_local Curve curve;
#endif
    if (curve.fs != fs || curve.preset != preset || curve.bass != bass ||
        curve.presence != presence || curve.air != air) {
        curve = (Curve){fs, preset, bass, presence, air,
                        make_plan(fs, preset, bass, presence, air, 1, 0)};
    }
    Plan *p = &curve.plan;
    return 10 * log10(p->gain * p->gain * power_at(p, tau * hz / fs));
}

typedef struct { double l, r; } Frame;

static inline Frame render(Path *path, Frame x) {
    Plan *p = &path->plan;
    for (unsigned j = 0; j < p->count; ++j) {
        Biquad b = p->filters[j];
        double yl = b.b0*x.l + path->z1[j][0];
        double yr = b.b0*x.r + path->z1[j][1];
        path->z1[j][0] = b.b1*x.l - b.a1*yl + path->z2[j][0];
        path->z1[j][1] = b.b1*x.r - b.a1*yr + path->z2[j][1];
        path->z2[j][0] = b.b2*x.l - b.a2*yl;
        path->z2[j][1] = b.b2*x.r - b.a2*yr;
        x = (Frame){yl, yr};
    }
    /* A low-passed fraction of the opposite channel, with complementary
       subtraction from this channel, leaves centered material untouched. */
    if (p->width != 1.0 || p->crossfeed != 0.0) {
        double mid = 0.5 * (x.l + x.r), side = 0.5 * (x.l - x.r);
        // Trapezoidal integrator gives ~227 us LF phase delay and a Nyquist zero.
        double low = path->side_lp + p->side_alpha * (side - path->side_lp);
        path->side_lp = 2 * low - path->side_lp;
        side = p->width * (side - p->crossfeed * low);
        x = (Frame){mid + side, mid - side};
    }
    return (Frame){x.l * p->gain, x.r * p->gain};
}

#include "Effects.inc"

// The short 4x detector loses precision near Nyquist. For steep edges
// check a longer reconstruction too, still inside the 32-frame lookahead.
enum { edge_taps=48, edge_attack=lookahead-edge_taps/2 };
typedef struct {
    Frame history[2*edge_taps];
    double phase[3][edge_taps], gain, reduction[edge_attack], sum;
    unsigned cursor, remaining, hold;
} EdgeGuard;

struct PlinkDSP {
    EdgeGuard edge;
    Effects *fx;
    double rate, release, decay;
    unsigned hold, hold_frames;
    double rms_alpha, power[2], envelope, detector_peak;
    double reduction[16], reduction_sum, margins[lookahead];
    unsigned fade_frames;

    /* SPSC triple buffer. Writer, reader and mailbox each own one slot.
       Only the owner accesses a slot; atomic exchange transfers ownership. */
    Plan slots[3];
    atomic_uint inbox;
    unsigned writer, reader;

    /* Everything below except the published meter belongs to the audio thread. */
    Path paths[2];
    unsigned current, progress;
    bool started;
    double safety_gain, peak;
    atomic_uint peak_bits;
};

PlinkDSP *pa_create(double rate) {
    if (!valid_rate(rate)) return NULL;
    PlinkDSP *d = calloc(1, sizeof(*d));
    if (!d) return NULL;
    d->fx=effects_create(rate);
    if (!d->fx) { free(d); return NULL; }
    d->edge.gain=1;
    for (int j=0;j<3;j++) {
        double sum=0;
        for (int i=0;i<edge_taps;i++) {
            double x=tau*.5*(i-(edge_taps/2-1)-.25*(j+1));
            double w=x/(edge_taps/2);
            sum+=d->edge.phase[j][i]=sin(x)/x*sin(w)/w;
        }
        for (int i=0;i<edge_taps;i++) d->edge.phase[j][i]/=sum;
    }
    d->rate = rate;
    d->rms_alpha = 1 - exp(-1 / (.018 * rate));
    d->hold_frames = (unsigned)(rate * .025);
    d->release = 1.0 - exp(-1.0 / (0.080 * rate));
    d->decay = exp(-1.0 / (0.300 * rate));
    d->fade_frames = (unsigned)(rate * 0.025 + 0.5);
    d->safety_gain = 1.0;
    d->paths[0].plan = make_plan(rate, 0, 0, 0, 0, 1, 0);
    d->writer = 2;
    d->reader = 0;
    atomic_init(&d->inbox, 1);
    atomic_init(&d->peak_bits, 0);
    return d;
}

void pa_destroy(PlinkDSP *d) {
    if (!d) return;
    free(d->fx);
    free(d);
}

static void publish(PlinkDSP *d, Plan plan) {
    d->slots[d->writer] = plan;
    unsigned old = atomic_exchange_explicit(&d->inbox, d->writer | dirty,
                                            memory_order_acq_rel);
    d->writer = old & slot_mask;
}

void pa_configure(PlinkDSP *d, int preset, float bass, float presence, float air,
                  float width, float crossfeed, int bypass) {
    if (!d) return;
    Plan plan = bypass
        ? make_plan(d->rate, 0, 0, 0, 0, 1, 0)
        : make_plan(d->rate, preset, bass, presence, air, width, crossfeed);
    publish(d, plan);
}

void pa_effects(PlinkDSP *d, int preset, float bass, float presence, float air,
                float width, float crossfeed, float space, float boost) {
    if (!d) return;
    Plan p=make_plan(d->rate,preset,bass,presence,air,width,crossfeed);
    p.space=bounded(space,0,1,0);
    p.boost=bounded(boost,0,1,0);
    publish(d,p);
}

double pa_trim_db(double rate, int preset, float bass, float presence, float air) {
    if (!valid_rate(rate)) return 0;
    return 20.0 * log10(make_plan(rate, preset, bass, presence, air, 1, 0).gain);
}

void pa_reference(PlinkDSP *d, int preset, float bass, float presence, float air) {
    if (!d) return;
    Plan dry = make_plan(d->rate, 0, 0, 0, 0, 1, 0);
    dry.gain = make_plan(d->rate, preset, bass, presence, air, 1, 0).gain;
    publish(d, dry);
}

/* Once a fade completes, pick up the newest queued plan. Reuse state only
   along the unchanged prefix of the cascade. Later stages warm up inside the
   fade so a pole never moves discontinuously while a filter is audible. */
static void accept_plan(PlinkDSP *d) {
    if (d->progress || !(atomic_load_explicit(&d->inbox, memory_order_relaxed) & dirty)) return;
    unsigned old = atomic_exchange_explicit(&d->inbox, d->reader, memory_order_acq_rel);
    d->reader = old & slot_mask;
    Plan *plan = &d->slots[d->reader];
    Path *cur = &d->paths[d->current];
    if (!d->started) {
        cur->plan = *plan;
        return;
    }
    Path *next = &d->paths[1 - d->current];
    *next = (Path){0};
    next->plan = *plan;
    unsigned n = 0;
    while (n < plan->count && n < cur->plan.count &&
           memcmp(&plan->filters[n], &cur->plan.filters[n], sizeof(Biquad)) == 0) {
        memcpy(next->z1[n], cur->z1[n], sizeof(next->z1[n]));
        memcpy(next->z2[n], cur->z2[n], sizeof(next->z2[n]));
        ++n;
    }
    if (n == cur->plan.count && n == plan->count) {
        next->side_lp = cur->side_lp;
        if (cur->plan.gain == plan->gain && cur->plan.width == plan->width &&
            cur->plan.crossfeed == plan->crossfeed &&
            cur->plan.space == plan->space && cur->plan.boost == plan->boost) return;
    }
    d->progress = 1;
}

static inline double clean(float x) {
    /* Some hosts supply super-unity floats. Preserve them up to +24 dB,
       then let the linked output guard set a common scale for both sides. */
    return bounded(x, -16.0, 16.0, 0.0);
}

static void clear_tiny_state(Path *p) {
    if (fabs(p->side_lp) < 1e-25) p->side_lp = 0;
    for (unsigned j = 0; j < p->plan.count; ++j) {
        for (int ch = 0; ch < 2; ++ch) {
            if (fabs(p->z1[j][ch]) < 1e-25) p->z1[j][ch] = 0;
            if (fabs(p->z2[j][ch]) < 1e-25) p->z2[j][ch] = 0;
        }
    }
}

// Two cascaded power averages reject the rectified bass fundamental.
// Link channels before computing gain so a hard pan keeps its position.
static inline double boost_gain(PlinkDSP *d, Frame x, double amount) {
    double a=d->rms_alpha;
    d->power[0]+=a*(x.l*x.l-d->power[0]);
    d->power[1]+=a*(x.r*x.r-d->power[1]);
    double power=2*fmax(d->power[0],d->power[1]);
    d->envelope+=a*(power-d->envelope);
    double level=sqrt(d->envelope);
    // Interpolate toward a sine-calibrated ceiling instead of running all
    // knob positions into the same limiter. Round the knee over 0.12 FS.
    double ceiling=bounded(.58+.345*level,.78,.87,.78);
    double excess=1.6*level-ceiling;
    if (excess<=-.06) return 1+.6*amount;
    double reduction=excess>=.06 ? excess : (excess+.06)*(excess+.06)/.24;
    double full=1.6-reduction/level;
    // A sine already at the true-peak limit cannot gain cleanly. Leave
    // a small progressive range below the ceiling even on overload.
    double start=fmin(1,.86/level);
    return start+amount*(full-start);
}

static inline Frame punch(Frame y, double gain) {
    double top=fmax(fabs(y.l),fabs(y.r))*gain;
    // Continuous slope at the knee. Reserve the oversampled guard for
    // intersample peaks rather than attenuating a whole beat for one kick.
    if (top>.872) {
        double over=top-.872;
        gain*=(.872+.006*over/(.006+over))/top;
    }
    return (Frame){y.l*gain,y.r*gain};
}

static inline double edge_gain(PlinkDSP *d, Frame in) {
    EdgeGuard *e=&d->edge;
    unsigned n=e->cursor;
    Frame prev=e->history[n+edge_taps-1];
    e->history[n]=e->history[n+edge_taps]=in;
    e->cursor=(n+1)%edge_taps;
    if (fmax(fabs(in.l-prev.l),fabs(in.r-prev.r))>.48) e->remaining=edge_taps;
    if (e->hold) --e->hold;
    else e->gain+=(1-e->gain)*d->release;
    if (e->remaining) {
        --e->remaining;
        double peak=0;
        const Frame *w=e->history+n+1;
        for (int j=0;j<3;j++) {
            double l=0,r=0;
            for (int i=0;i<edge_taps;i++) {
                l+=w[i].l*e->phase[j][i];
                r+=w[i].r*e->phase[j][i];
            }
            peak=fmax(peak,fmax(fabs(l),fabs(r)));
        }
        // Cover phase spacing error between the three fractional taps.
        if (peak*e->gain>.77) {
            e->gain=.77/peak;
            e->hold=d->hold_frames;
        }
    }
    unsigned slot=n%edge_attack;
    double reduction=1-e->gain;
    e->sum+=reduction-e->reduction[slot];
    e->reduction[slot]=reduction;
    return 1-e->sum/edge_attack;
}

// All processed paths share the same lookahead. Static trim alone is
// the dry reference, so it remains immediate like neutral Flat and bypass.
static inline bool needs_guard(const Plan *p) {
    return p->count || p->width!=1 || p->crossfeed || p->space || p->boost;
}

int pa_render_delay(const PlinkDSP *d) {
    if (!d || d->progress || (atomic_load(&d->inbox) & dirty)) return -1;
    return needs_guard(&d->paths[d->current].plan) ? lookahead : 0;
}

void pa_process(PlinkDSP *d, float *samples, uint32_t frames) {
    if (!d || !samples || !frames) return;
    accept_plan(d);
    d->started = true;
    for (uint32_t i = 0; i < frames; ++i, samples += 2) {
        Frame x = {clean(samples[0]), clean(samples[1])};
        Frame y = render(&d->paths[d->current], x);
        Plan *p=&d->paths[d->current].plan;
        double space=p->space, boost=p->boost, mix=needs_guard(p);
        if (d->progress) {
            Frame alt = render(&d->paths[1 - d->current], x);
            double t = (double)d->progress / d->fade_frames;
            double blend = t*t*(3 - 2*t);
            Plan *q=&d->paths[1-d->current].plan;
            space+=(q->space-space)*blend;
            boost+=(q->boost-boost)*blend;
            mix+=(needs_guard(q)-mix)*blend;
            y.l += (alt.l - y.l) * blend;
            y.r += (alt.r - y.r) * blend;
            if (++d->progress > d->fade_frames) {
                d->current = 1 - d->current;
                d->progress = 0;
            }
        }
        if (mix>0 || d->fx->flush) {
            if (mix>0) d->fx->flush=(unsigned)d->rate;
            else --d->fx->flush;
            // Broaden the direct image before the room. Keep low Side energy
            // on pink material while centering the lowest octave.
            double spread=.5 * .29 * space * (y.l-y.r);
            double trim=1-.04*space;
            y.l=(y.l+spread)*trim;
            y.r=(y.r-spread)*trim;
            // Hold linked attenuation across bass cycles. Releasing between
            // adjacent crests otherwise modulates steady low notes.
            double previous=d->fx->gain;
            double release=d->hold ? 0 : d->release;
            Frame input=mix>0 ? y : (Frame){0,0};
            double gain=boost_gain(d,input,boost);
            // Scale the linked detector from .76 to .874. Follow hot
            // attacks immediately and let the extra headroom decay slowly.
            double top=fmax(fabs(input.l),fabs(input.r));
            d->detector_peak=fmax(top,d->detector_peak*(1-d->release));
            double knee=fmin(1,boost*4);
            // Boost alone must have the full ceiling even at 1%. When
            // leaving Space-only mode, open that headroom progressively.
            double headroom=boost>0 ? fmin(1,4*boost/fmax(boost,space)) : 0;
            double margin=1+.15*bounded((d->detector_peak-.4)*4,0,1,0)*headroom;
            if (boost>0) {
                // Both the overload attenuation and saturation must enter
                // continuously when Space already owns the delay line.
                Frame shaped=punch(input,gain);
                input.l+=knee*(shaped.l-input.l);
                input.r+=knee*(shaped.r-input.r);
            }
            unsigned pos=d->fx->cursor%lookahead;
            double delayed_margin=d->margins[pos];
            d->margins[pos]=margin;
            input.l/=margin;
            input.r/=margin;
            Frame wet=effect_sample(d->fx,input,space,0,release,mix);
            Frame queued=d->fx->window[pos];
            double edge=edge_gain(d,(Frame){queued.l*margin,queued.r*margin});
            // The 4x detector sees each peak at least 24 frames ahead.
            // Slew gain over 16 frames, only with the full 32-frame delay.
            unsigned slot=(d->fx->cursor-1)%16;
            double attenuation=1-d->fx->gain;
            d->reduction_sum+=attenuation-d->reduction[slot];
            d->reduction[slot]=attenuation;
            if (mix==1) margin=delayed_margin*fmin(edge,1-d->reduction_sum/16)/d->fx->gain;
            else {
                // Both guards stay linked during the delay slew. Fade their
                // attenuation out before the last frame of zero-delay dry.
                double limited=fmin(edge,d->fx->gain);
                margin*=(1-fmin(1,4*mix)*(1-limited))/d->fx->gain;
            }
            wet.l*=margin;
            wet.r*=margin;
            if (d->fx->gain < previous) d->hold=d->hold_frames;
            else if (d->hold) --d->hold;
            if (mix>0) y=wet;
        }
        /* Stereo-linked sample-peak guard. Zero lookahead, no added block
           latency. This is not a true-peak or acoustic SPL limiter. */
        double level = fmax(fabs(y.l), fabs(y.r));
        d->safety_gain += (1.0 - d->safety_gain) * d->release;
        if (level * d->safety_gain > 1.0) d->safety_gain = 1.0 / level;
        samples[0] = (float)(y.l * d->safety_gain);
        samples[1] = (float)(y.r * d->safety_gain);
        d->peak = fmax(d->peak * d->decay, level * d->safety_gain);
    }
    clear_tiny_state(&d->paths[d->current]);
    if (d->progress) clear_tiny_state(&d->paths[1 - d->current]);
    for (int c=0;c<2;c++) if (d->power[c]<1e-50) d->power[c]=0;
    if (d->envelope<1e-50) d->envelope=0;
    if (d->detector_peak<1e-25) d->detector_peak=0;
    if (d->peak < 1e-25) d->peak = 0;
    float peak = (float)d->peak;
    unsigned bits;
    memcpy(&bits, &peak, sizeof(bits));
    atomic_store_explicit(&d->peak_bits, bits, memory_order_relaxed);
}

float pa_peak(PlinkDSP *d) {
    if (!d) return 0;
    unsigned bits = atomic_load_explicit(&d->peak_bits, memory_order_relaxed);
    float peak;
    memcpy(&peak, &bits, sizeof(peak));
    return peak;
}
