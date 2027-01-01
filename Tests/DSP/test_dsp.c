#include "PlinkDSP.h"

#include <float.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define CHECK(expr) do { if (!(expr)) { \
    fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #expr); abort(); \
} } while (0)
#define NEAR(x,y,tol) CHECK(fabs((x)-(y)) <= (tol))

static const double tau = 6.2831853071795864769;
static unsigned seed = 73;

static float noise(void) {
    seed = seed * 1664525u + 1013904223u;
    return (float)(seed >> 8) * (1.0f / 8388608.0f) - 1.0f;
}

static void check_audio(float *buf, unsigned frames) {
    for (unsigned i = 0; i < frames * 2; ++i) {
        CHECK(isfinite(buf[i]));
        CHECK(fabs(buf[i]) <= 1.0);
    }
}

static void test_contract(void) {
    CHECK(pa_create(0) == NULL && pa_create(384001) == NULL);
    CHECK(pa_create(NAN) == NULL && pa_create(INFINITY) == NULL);
    CHECK(pa_response(0, 0, 0, 0, 0, 20) == 0);
    CHECK(pa_response(44100, 2, 0, 0, 0, -1) == 0);
    CHECK(pa_response(44100, 2, 0, 0, 0, NAN) == 0);
    CHECK(pa_response(44100, 2, 0, 0, 0, 30000) == 0);
    pa_configure(NULL, 0, 0, 0, 0, 1, 0, 0);
    pa_process(NULL, NULL, 0);
    pa_destroy(NULL);
    CHECK(pa_peak(NULL) == 0);
    for (int mode = 0; mode < 4; ++mode) {
        PlinkDSP *d = pa_create(48000);
        CHECK(d && pa_peak(d) == 0);
        float input[516], x[516];
        for (int i = 0; i < 516; ++i) input[i] = noise();
        input[0] = 1;
        input[1] = -1;
        memcpy(x, input, sizeof x);
        if (mode == 1) pa_configure(d, 1, 6, 6, 6, 1.5f, 1, 1);
        if (mode == 2) pa_configure(d, -1, NAN, NAN, NAN, NAN, NAN, 0);
        if (mode == 3) {
            pa_configure(d, 2, 0, 0, 0, 1, 0, 0);
            pa_process(d, NULL, 1);
            pa_process(d, x, 0);
            pa_configure(d, 0, 0, 0, 0, 1, 0, 0);
        }
        pa_process(d, x, 257);
        CHECK(memcmp(x, input, sizeof x) == 0);
        CHECK(pa_peak(d) > 0.96f && pa_peak(d) <= 1.0f);
        pa_destroy(d);
    }
}

/* Reference magnitudes evaluated independently using SciPy freqz_sos from
   the Aventho-Clarity and Aventho-Deep preset filter lists. */
static void test_reference(void) {
    const double frequencies[] = {20,55,150,1150,2450,3850,8450,19000};
    const double expected[4][8] = {
        {-4.5241986928,-4.7079158529,-6.1041099285,-4.7761789358,-1.9790895570,-2.3440421998,-5.1859532676,-4.5012169163},
        {-4.5241986912,-4.7079160985,-6.1040937414,-4.7744396890,-1.9777945911,-2.3405091460,-5.1759333104,-4.5023649617},
        {-3.8725942938,-1.7079158529,-5.4414803616,-4.7652829256,-1.9767283706,-2.3431149224,-5.1857977563,-4.5012133391},
        {-3.8725933769,-1.7079160985,-5.4414572707,-4.7635360652,-1.9754258203,-2.3395743481,-5.1757707237,-4.5023578225}
    };
    for (int i = 0; i < 4; ++i)
        for (int j = 0; j < 8; ++j)
            NEAR(pa_response(i%2 ? 48000 : 44100, i/2+1, 0, 0, 0, frequencies[j]),
                 expected[i][j], 1e-7);
    NEAR(pa_response(48000, 0, -6, 0, 0, 0), -6, 1e-8);
    NEAR(pa_response(48000, 0, 0, 0, -6, 24000), -6, 1e-8);
    NEAR(pa_response(48000, 0, 0, -6, 0, 2600), -6, 1e-8);
    NEAR(pa_response(48000, 0, 6, 0, 0, 0), 0, 1e-8);
    NEAR(pa_response(48000, 0, 100, -100, 100, 812),
         pa_response(48000, 0, 6, -6, 6, 812), 1e-10);
}

/* Calculate the DFT of a rendered left impulse independently of pa_response.
   Also check channel isolation, odd buffer sizes, and block invariance. */
static void test_render(double rate, int preset, float bass, float presence, float air) {
    const double frequencies[] = {0,20,55,120,150,1150,2450,2600,3850,8450,10000,16000,20000};
    unsigned n = (unsigned)(rate * 0.16);
    float *x = calloc(2*n, sizeof *x), *y = calloc(2*n, sizeof *y);
    PlinkDSP *a = pa_create(rate), *b = pa_create(rate);
    CHECK(a && b && x && y);
    x[0] = y[0] = 0.25f;
    pa_configure(a, preset, bass, presence, air, 1, 0, 0);
    pa_configure(b, preset, bass, presence, air, 1, 0, 0);
    pa_process(a, x, n);
    for (unsigned k = 0; k < n; ) {
        unsigned count = k % 257 + 1;
        if (k + count > n) count = n - k;
        pa_process(b, y + 2*k, count);
        k += count;
    }
    check_audio(x, n);
    for (unsigned i = 0; i < n; ++i) {
        NEAR(x[2*i], y[2*i], 1e-8);
        CHECK(x[2*i+1] == 0 && y[2*i+1] == 0);
    }
    for (unsigned j = 0; j < sizeof frequencies/sizeof *frequencies; ++j) {
        double f = frequencies[j];
        if (f > rate/2) continue;
        double re = 0, im = 0;
        for (unsigned i = 0; i < n; ++i) {
            double phase = tau*f*i/rate;
            re += x[2*i] * cos(phase);
            im -= x[2*i] * sin(phase);
        }
        double target = pa_response(rate, preset, bass, presence, air, f);
        CHECK(target <= 0.01);
        NEAR(20.0 * log10(4.0 * hypot(re, im)), target, 0.0001);
    }
    pa_destroy(a);
    pa_destroy(b);
    free(x);
    free(y);
}

static void test_spatial_and_guard(void) {
    PlinkDSP *d = pa_create(48000);
    CHECK(d);
    float stereo[2048];
    pa_configure(d, 0, 0, 0, 0, 1.5f, 1, 0);
    for (int i = 0; i < 1024; ++i) stereo[2*i] = stereo[2*i+1] = 0.2f;
    pa_process(d, stereo, 1024);
    int first = 2*pa_effect_delay(48000);
    for (int i = 0; i < 2048; ++i) CHECK(stereo[i] == (i<first ? 0 : 0.2f));
    pa_destroy(d);
    d = pa_create(48000);
    pa_configure(d, 0, 0, 0, 0, 1, 1, 0);
    for (int i = 0; i < 1024; ++i) {
        stereo[2*i] = 0.5f;
        stereo[2*i+1] = 0.0f;
    }
    pa_process(d, stereo, 1024);
    CHECK(stereo[first+1] > 0 && stereo[first+1] < 0.1);
    NEAR(stereo[2046], .5/1.55, 1e-6);
    NEAR(stereo[2047], .5*.55/1.55, 1e-6);
    pa_destroy(d);
    d = pa_create(48000);
    float bad[] = {2, -1, NAN, INFINITY, -FLT_MAX, -8, 0.01f, -0.02f};
    pa_process(d, bad, 4);
    check_audio(bad, 4);
    NEAR(bad[0], 1, 1e-6);
    NEAR(bad[1], -0.5, 1e-6);
    CHECK(bad[2] == 0 && bad[3] == 0);
    NEAR(bad[4], -1, 1e-6);
    CHECK(pa_peak(d) > 0.99);
    for (int i = 0; i < 100; ++i) {
        memset(stereo, 0, sizeof stereo);
        pa_process(d, stereo, 1024);
    }
    CHECK(pa_peak(d) < 0.001f);
    pa_destroy(d);
}

static void test_transitions(void) {
    PlinkDSP *d = pa_create(48000);
    float samples[4800], prior = 0.2f;
    CHECK(d);
    for (int step = 0; step < 6; ++step) {
        for (int i = 0; i < 4800; ++i) samples[i] = 0.2f;
        pa_configure(d, 2, -6, 5, 2, 1.2f, 1, step % 2 == 0);
        pa_process(d, samples, 2400);
        for (int i = 0; i < 2400; ++i) {
            CHECK(fabs(samples[2*i] - prior) < 0.001f);
            CHECK(samples[2*i] == samples[2*i+1]);
            prior = samples[2*i];
        }
        if (step % 2 == 0) CHECK(prior == 0.2f);
        else CHECK(prior < 0.08f);
    }
    pa_destroy(d);
}

typedef struct {
    PlinkDSP *d;
    atomic_int phase;
} Stress;

static void *writer(void *arg) {
    Stress *s = arg;
    while (!atomic_load(&s->phase)) {}
    for (int i = 0; i < 5000; ++i) {
        float x = i % 13 - 6;
        pa_configure(s->d, i%3, x, -x, x, i%2 ? 1.5f : 0.5f, 0.2f*(i%6), i%7 == 0);
        float peak = pa_peak(s->d);
        CHECK(peak >= 0 && peak <= 1);
    }
    pa_configure(s->d, 2, 0, 0, 0, 1, 0, 0);
    atomic_store(&s->phase, 2);
    return NULL;
}

static void test_realtime_mailbox(void) {
    Stress s;
    s.d = pa_create(44100);
    CHECK(s.d);
    atomic_init(&s.phase, 0);
    pthread_t thread;
    CHECK(pthread_create(&thread, NULL, writer, &s) == 0);
    float x[254];
    atomic_store(&s.phase, 1);
    for (unsigned i = 0; i < 500 || atomic_load(&s.phase) != 2; ++i) {
        for (unsigned j = 0; j < 254; ++j) x[j] = 0.25f * noise();
        pa_process(s.d, x, 127);
        check_audio(x, 127);
    }
    CHECK(pthread_join(thread, NULL) == 0);
    /* Last update wins, even if it arrived mid-crossfade. */
    for (int i = 0; i < 200; ++i) {
        for (int j = 0; j < 254; ++j) x[j] = 0.2f;
        pa_process(s.d, x, 127);
    }
    NEAR(x[253], 0.2 * pow(10.0, -4.5 / 20.0), 0.0001);
    pa_destroy(s.d);
}

static void test_trim_reference(void) {
    PlinkDSP *d = pa_create(48000);
    CHECK(d);
    NEAR(pa_trim_db(48000, 1, 0, 0, 0), -4.5, 1e-10);
    CHECK(pa_trim_db(48000, 1, 0, 6, 0) < -7.5);
    float v[] = {0.5f,-0.25f,0,0};
    pa_reference(d,1,0,0,0);
    pa_process(d,v,2);
    NEAR(v[0],0.5 * pow(10.0,-4.5/20.0),1e-6);
    NEAR(v[1],-0.25 * pow(10.0,-4.5/20.0),1e-6);
    CHECK(v[2]==0 && v[3]==0);
    pa_destroy(d);
}

// Studio plots response relative to the dry trim with a fixed ±9 dB axis.
static void test_plot_range(double rate) {
    for (int p = 0; p < 3; p++)
    for (int b = -6; b <= 6; b += 6)
    for (int m = -6; m <= 6; m += 6)
    for (int a = -6; a <= 6; a += 6) {
        const double trim = pa_trim_db(rate, p, b, m, a);
        for (int i = 0; i <= 300; i++) {
            double hz = 20 * pow(fmin(rate * .49, 20000) / 20, i / 300.0);
            CHECK(fabs(pa_response(rate, p, b, m, a, hz) - trim) < 9);
        }
    }
}

int main(void) {
    test_trim_reference();
    test_contract();
    test_reference();
    const double rates[] = {8000,16000,22050,44100,48000,88200,96000,192000,384000};
    for (unsigned i = 0; i < sizeof rates/sizeof *rates; ++i) {
        test_plot_range(rates[i]);
        test_render(rates[i], 1, 0, 0, 0);
        test_render(rates[i], 2, 0, 0, 0);
        test_render(rates[i], 3, 0, 0, 0);
        test_render(rates[i], 4, 0, 0, 0);
        test_render(rates[i], 3, -6, 6, 6);
        test_render(rates[i], 4, 6, -6, 6);
        test_render(rates[i], 0, -6, 6, -3);
        test_render(rates[i], 2, 6, 6, 6);
    }
    test_spatial_and_guard();
    test_transitions();
    test_realtime_mailbox();
    puts("PlinkDSP OK: reference EQ, 9 rates, rendered responses, bypass, spatial, guard, transitions and SPSC.");
    return 0;
}
