#ifndef AEQ_BLIND_MIX_H
#define AEQ_BLIND_MIX_H
#include "../Core/PlinkDSP.h"
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

// Host adapter. Keep the normal path warm and untouched during an audition.
// Control owns configuration and target. Only the renderer touches envelopes.
typedef struct {
    PlinkDSP *a, *b;
    atomic_uint target;
    atomic_ullong progress;
    unsigned current, heard;
    unsigned selected, primed, cursor, measured, equalFrames, delayedSide;
    float history[2][64];
    double difference, energy;
    double mix, levelA, levelB, step, rate;
    double powerA, powerB;
    float left[1024], right[1024];
} BlindMix;

static inline void blind_free(BlindMix *m) {
    if (!m) return;
    pa_destroy(m->a);
    pa_destroy(m->b);
    free(m);
}

static inline BlindMix *blind_create(double rate) {
    BlindMix *m = calloc(1, sizeof(*m));
    if (!m) return NULL;
    atomic_init(&m->target, 0);
    atomic_init(&m->progress, 0);
    m->rate = rate;
    m->step = 1.0 / (0.0125 * rate);
    m->mix = m->levelA = m->levelB = 1;
    m->a = pa_create(rate);
    m->b = pa_create(rate);
    if (!m->a || !m->b) { blind_free(m); return NULL; }
    return m;
}

static inline PlinkDSP *blind_first(BlindMix *m) { return m->a; }
static inline PlinkDSP *blind_second(BlindMix *m) { return m->b; }

// Low two bits identify the side. Swift reserves bit 31 for forced A/A.
// Progress low word 1 is the equivalent-output notice, 0 means no evidence.
enum { blind_equivalent = 1 };
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "Render progress must be lock free");
static inline unsigned long long blind_progress(BlindMix *m) {
    return m ? atomic_load(&m->progress) : 0;
}

static inline void blind_select(BlindMix *m, unsigned request) {
    if (m) atomic_store(&m->target, request);
}

static inline double blind_ramp(double from, double to, double step) {
    return from + fmax(-step, fmin(step, to - from));
}

// Exact attenuation for the common RMS target. Never amplify the quieter
// candidate. Hold previous gains during silence or an unprimed effects delay.
static inline double blind_match(double own, double other) {
    return own <= other ? 1 : sqrt(other / own);
}

static inline void blind_render(BlindMix *m, PlinkDSP *normal, float *samples, uint32_t frames) {
    unsigned request = m ? atomic_load(&m->target) : 0;
    unsigned target = request & 3;
    if (!m) { pa_process(normal, samples, frames); return; }
    if (!target && !m->selected && m->mix == 1) {
        m->current = 0;
        if (atomic_load(&m->progress)) atomic_store(&m->progress, 0);
        pa_process(normal, samples, frames);
        return;
    }
    if (m->current != request) {
        if (!m->current) m->primed = 0;
        m->equalFrames = m->measured = 0;
        m->difference = m->energy = 0;
        m->current = request;
        m->heard = 0;
    }
    while (frames) {
        uint32_t n = frames > 512 ? 512 : frames;
        memcpy(m->left, samples, 2*n*sizeof(float));
        memcpy(m->right, samples, 2*n*sizeof(float));
        pa_process(normal, samples, n);
        // A plan publication identifies a new pair even if the selected
        // side did not change. Side switches alone keep the RMS history.
        int da = pa_render_delay(m->a), db = pa_render_delay(m->b);
        pa_process(m->a, m->left, n);
        pa_process(m->b, m->right, n);
        if (da < 0 || db < 0 || da > 32 || db > 32) {
            m->primed = m->heard = m->equalFrames = m->measured = 0;
            m->difference = m->energy = 0;
        }
        // Exclude the DSP crossfade, refill the lookahead and collect
        // at least 40 ms of the new pair before opening either side.
        if (!m->primed) m->powerA = m->powerB = 0;
        unsigned warmup = (unsigned)ceil(.020*m->rate);
        int settled = m->primed >= warmup;
        // Keep the outgoing dry path delayed until its fade reaches zero.
        if (!m->mix && da >= 0 && db >= 0)
            m->delayedSide = da < db ? 1 : db < da ? 2 : 0;
        double a = 0, b = 0;
        for (unsigned i = 0; i < 2*n; i++) {
            unsigned pos = m->cursor++ % 64;
            float x = m->left[i], y = m->right[i];
            if (m->delayedSide == 1) m->left[i] = m->history[0][pos];
            if (m->delayedSide == 2) m->right[i] = m->history[1][pos];
            m->history[0][pos] = x;
            m->history[1][pos] = y;
            if (settled) {
                a += (double)m->left[i]*m->left[i];
                b += (double)m->right[i]*m->right[i];
            }
        }
        int opening = m->primed >= warmup + .040*m->rate;
        if (!opening && da >= 0 && db >= 0) {
            if (!settled) m->primed = (unsigned)fmin(warmup, m->primed+n);
            else if (fmin(a,b) > 2e-10*n) m->primed += n;
        }
        // Matched attenuation is applied to the same aligned samples we hear.
        double weight = 1 - exp(-(double)n / m->rate / 0.4);
        m->powerA += weight * (a/(2*n) - m->powerA);
        m->powerB += weight * (b/(2*n) - m->powerB);
        double ga = m->levelA, gb = m->levelB;
        if (m->powerA > 1e-10 && m->powerB > 1e-10) {
            ga = blind_match(m->powerA,m->powerB);
            gb = blind_match(m->powerB,m->powerA);
        }
        double error = 0, energy = 0;
        unsigned audible = 0;
        for (unsigned i = 0; i < 2*n; i+=2) {
            if (m->selected != target || (target && !opening)) {
                m->mix = blind_ramp(m->mix, 0, m->step);
                if (m->mix == 0) m->selected = target;
            } else {
                m->mix = blind_ramp(m->mix, 1, m->step);
            }
            if (!m->mix && settled) {
                m->levelA = ga;
                m->levelB = gb;
            }
            m->levelA = blind_ramp(m->levelA, ga, m->step/2);
            m->levelB = blind_ramp(m->levelB, gb, m->step/2);
            int open = target && m->selected == target && m->mix == 1;
            audible += open;
            for (unsigned j = i; j < i+2; j++) {
                if (open) {
                    double l = m->levelA*m->left[j], r = m->levelB*m->right[j];
                    error += (l-r)*(l-r);
                    energy += l*l+r*r;
                }
                double y = m->selected == 1 ? m->levelA*m->left[j] :
                           m->selected == 2 ? m->levelB*m->right[j] : samples[j];
                samples[j] = (float)(m->mix*y);
            }
        }
        if (audible && fmin(a,b) > 2e-10*n && energy > 4e-10*audible) {
            // Compare residual power over 100 ms, ignoring sub-percent
            // differences from limiter ripple and floating-point rounding.
            m->difference += error;
            m->energy += energy;
            m->measured += audible;
            if (m->measured >= .1*m->rate) {
                if ((request >> 31) || m->difference > .000009*m->energy) {
                    m->equalFrames = 0;
                    if (m->heard < 0x7fffffff) m->heard += m->measured;
                } else {
                    // A brief centred passage earns no time. Require half
                    // a second of consecutive evidence before pausing votes.
                    if (m->equalFrames < .5*m->rate) m->equalFrames += m->measured;
                }
                m->difference = m->energy = 0;
                m->measured = 0;
            }
        }
        samples += 2*n;
        frames -= n;
    }
    unsigned credit = m->equalFrames >= .5*m->rate ? blind_equivalent : m->heard;
    atomic_store(&m->progress, ((unsigned long long)request << 32) | credit);
}
#endif
