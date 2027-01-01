#include "../Shared/BlindMix.h"
#include <assert.h>
#include <stdio.h>
#define CHECK(condition) do { if (!(condition)) { fprintf(stderr, "Failed at %d\n", __LINE__); return 1; } } while (0)

static int pair_swap(void) {
    enum { rate=48000, block=480 };
    double energy[2][4]={{0}};
    for (unsigned side=0;side<2;side++) {
        BlindMix *m=blind_create(rate);
        PlinkDSP *normal=pa_create(rate);
        CHECK(m && normal);
        pa_effects(m->a,4,0,0,0,1,0,0,.35);
        pa_effects(m->b,4,0,0,0,1,0,0,0);
        blind_select(m,101);
        int start=-1;
        for (int k=0;k<630;k++) {
            if (k==200) blind_select(m,106);
            if (k==400) {
                pa_effects(m->a,4,0,0,0,1,0,0,0);
                pa_effects(m->b,4,0,0,0,1,0,0,.35);
                blind_select(m,109+side);
            }
            float x[2*block];
            for (int j=0;j<block;j++) {
                double t=6.283185307179586*(block*k+j)/rate;
                x[2*j]=.1*sin(997*t);
                x[2*j+1]=.1*sin(1103*t);
            }
            int open=m->mix==1;
            blind_render(m,normal,x,block);
            if (k==200) CHECK(m->powerA>0 && m->powerB>0);
            if (k==400) CHECK(!m->powerA && !m->powerB);
            if (k<=400 || !open || m->mix!=1) continue;
            if (start<0) start=k;
            int ms=(k-start)*10;
            if (ms<50 || ms>=2000) continue;
            int window=ms<250?0:ms<500?1:ms<1000?2:3;
            for (int j=0;j<2*block;j++) energy[side][window]+=(double)x[j]*x[j];
        }
        CHECK(start>400 && start<=430);
        blind_free(m);
        pa_destroy(normal);
    }
    for (int i=0;i<4;i++) {
        double db=10*log10(energy[1][i]/energy[0][i]);
        printf("Open Sony Boost window %d: %+.6f dB\n",i,db);
        CHECK(fabs(db)<=.2);
    }
    return 0;
}

static int aligned_exit(void) {
    BlindMix *m=blind_create(48000);
    PlinkDSP *normal=pa_create(48000);
    CHECK(m && normal);
    pa_effects(m->b,0,0,0,0,1.15,0,0,0);
    blind_select(m,101);
    float x[960];
    for (int k=0;k<30;k++) {
        for (int i=0;i<480;i++) x[2*i]=x[2*i+1]=.1*sin(.13*(k*480+i));
        blind_render(m,normal,x,480);
    }
    CHECK(m->mix==1 && m->delayedSide==1);
    pa_effects(m->a,0,0,0,0,1,0,0,0);
    pa_effects(m->b,0,0,0,0,1,0,0,.35);
    blind_select(m,105);
    memset(x,0,sizeof(x));
    blind_render(m,normal,x,480);
    CHECK(fabs(x[0]-.1*sin(.13*(30*480-32))*(1-m->step))<1e-6);
    blind_free(m);
    pa_destroy(normal);
    return 0;
}

static int changing_clip(void) {
    BlindMix *m=blind_create(48000);
    PlinkDSP *normal=pa_create(48000);
    CHECK(m && normal);
    pa_effects(m->a,4,0,0,0,1,0,0,0);
    pa_effects(m->b,4,0,0,0,1.15,0,0,0);
    blind_select(m,101);
    for (int k=0;k<700;k++) {
        float x[960];
        for (int i=0;i<480;i++) {
            double t=6.283185307179586*(480*k+i)/48000;
            x[2*i]=.1*sin(997*t);
            x[2*i+1]=k>=200 && k<500 ? x[2*i] : .1*sin(1103*t);
        }
        blind_render(m,normal,x,480);
        if (k==199) CHECK((unsigned)blind_progress(m)>84000);
        if (k==699) CHECK((unsigned)blind_progress(m)>168000);
        if (k==238) CHECK((unsigned)blind_progress(m)>84000);
        if (k==499) CHECK((unsigned)blind_progress(m)==blind_equivalent);
    }
    blind_free(m);
    pa_destroy(normal);
    return 0;
}

static int control(void) {
    BlindMix *m=blind_create(48000);
    PlinkDSP *normal=pa_create(48000);
    CHECK(m && normal);
    for (unsigned forced=0;forced<2;forced++) {
        blind_select(m,101|(forced<<31));
        for (int k=0;k<200;k++) {
            float x[960];
            for (int j=0;j<960;j++) x[j]=.1*sin(.1*(k*960+j));
            blind_render(m,normal,x,480);
        }
        unsigned heard=(unsigned)blind_progress(m);
        CHECK(forced ? heard>84000 : heard==blind_equivalent);
    }
    blind_free(m);
    pa_destroy(normal);
    return 0;
}

int main(void) {
    CHECK(!pair_swap() && !control() && !aligned_exit() && !changing_clip());
    for (int rate = 44100; rate <= 48000; rate += 3900) {
        BlindMix *m = blind_create(rate);
        PlinkDSP *normal = pa_create(rate);
        CHECK(m && normal);
        pa_effects(m->a, 2, 1.5, 0, 0, 1.15, 0, .35, .35);
        pa_effects(m->b, 1, -1.5, 0, 1, 1, 0, 0, 0);
        float samples[1024] = {0};
        blind_select(m, 101);
        for (int k = 0; k < 5; k++) blind_render(m,normal,samples,512);
        CHECK(blind_progress(m) == (101ULL << 32));
        for (int k = 0; k < 400; k++) {
            for (int i = 0; i < 1024; i++) samples[i] = .07*sin((k*1024+i)*.03);
            if (k == 15) samples[0] = 1;
            unsigned request = k < 180 ? 101 : k < 380 ? 106 : 0;
            blind_select(m,request);
            blind_render(m,normal,samples,512);
            for (int i = 0; i < 1024; i++) CHECK(isfinite(samples[i]) && fabs(samples[i]) <= 1);
            CHECK(m->levelA > 0 && m->levelB > 0);
            if (k == 180) CHECK(blind_progress(m) == (106ULL << 32));
            if (k == 179 || k == 379) {
                CHECK(m->selected == (request & 3) && m->mix == 1);
                CHECK((uint32_t)blind_progress(m) > rate*1.5);
                double a = m->powerA*m->levelA*m->levelA;
                double b = m->powerB*m->levelB*m->levelB;
                CHECK(a > 0 && fabs(a-b) < 1e-9);
                double expected = request == 101 ? m->left[1023]*m->levelA : m->right[1023]*m->levelB;
                CHECK(fabs(samples[1023]-expected) < 1e-7);
            }
        }
        CHECK(!m->selected && m->mix == 1);
        float dry[1024];
        memcpy(dry,samples,sizeof(dry));
        blind_render(m,normal,samples,512);
        CHECK(!memcmp(dry,samples,sizeof(dry)));
        blind_free(m);
        pa_destroy(normal);
    }
    puts("PASS Blind mix • rolling RMS, selected DSP output, silence, request, transition and bypass");
}
