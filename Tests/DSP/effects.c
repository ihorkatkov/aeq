// Compile the production translation unit with allocation probes.
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
static int realtime;
static void *checked(size_t n,size_t size) { assert(!realtime); return calloc(n,size); }
static void *checked_malloc(size_t size) { assert(!realtime); return malloc(size); }
static void checked_free(void *p) { assert(!realtime); free(p); }
#define calloc checked
#define malloc checked_malloc
#define free checked_free
#include "../../Core/PlinkDSP.c"
#include "../../Shared/BlindMix.h"
#undef calloc
#undef malloc
#undef free

enum { N=48000 };
static float buf[2*N], ref[2*N];
static void run(PlinkDSP *d,int n) {
    realtime=1;
    for (int i=0;i<n;i+=113) pa_process(d,buf+2*i,(unsigned)fmin(n-i,113));
    realtime=0;
    for (int i=0;i<2*n;i++) assert(isfinite(buf[i]) && fabs(buf[i])<=1);
}
static PlinkDSP *make(float space,float boost) {
    PlinkDSP *d=pa_create(N);
    assert(d);
    pa_effects(d,0,0,0,0,1,0,space,boost);
    return d;
}
static double tone(double hz,int sign,int space) {
    PlinkDSP *d=make(space,1);
    for (int i=0;i<N;i++) {
        buf[2*i]=.01f*sin(tau*hz*i/N);
        buf[2*i+1]=sign*buf[2*i];
    }
    run(d,N);
    double sum=0;
    for (int i=N/2;i<N;i++) {
        double y=(buf[2*i]+sign*buf[2*i+1])*.5;
        sum+=y*y;
    }
    pa_destroy(d);
    return 10*log10(sum*4/N/.0001);
}
static void impulses(void) {
    for (int c=0;c<2;c++) {
        PlinkDSP *d=make(1,1);
        memset(buf,0,sizeof buf);
        buf[c]=.1f;
        run(d,N);
        int p[2]={0};
        for (int i=0;i<N;i++) for (int j=0;j<2;j++)
            if (fabs(buf[2*i+j])>fabs(buf[2*p[j]+j])) p[j]=i;
        printf("direct %d, cross %d samples\n",p[c],p[1-c]);
        assert(p[c]==pa_effect_delay(N));
        double early=0,tail=0,late=0;
        for (int i=0;i<N;i++) {
            double v=fabs(buf[2*i+c]);
            if (i>=550 && i<1600) early=fmax(early,v);
            if (i>=4500 && i<8000) tail=fmax(tail,v);
            if (i>=N/2) late=fmax(late,v);
        }
        assert(early>.0005 && tail>.00001 && late<.000001);
        pa_destroy(d);
    }
}
// Independent 8x Lanczos reconstruction with a longer support than the detector.
static double peak(void) {
    double max=0;
    for (int phase=0;phase<8;phase++) {
        double w[48],norm=0;
        for (int j=0;j<48;j++) {
            double t=tau*.5*(j-23-phase/8.);
            norm+=w[j]=t==0?1:sin(t)/t*sin(t/24)/(t/24);
        }
        for (int i=-24;i<N+24;i++) for (int c=0;c<2;c++) {
            double y=0;
            for (int j=0;j<48;j++) {
                int k=i+j-23;
                if (k>=0 && k<N) y+=w[j]*buf[2*k+c];
            }
            max=fmax(max,fabs(y/norm));
        }
    }
    return 20*log10(max);
}
static void hot(int space,int pink) {
    unsigned seed=149;
    double b0=0,b1=0,b2=0,m=0;
    for (int i=0;i<N;i++) {
        seed=1664525u*seed+1013904223u;
        double x=seed/2147483648.-1;
        b0=.99765*b0+x*.099046; b1=.963*b1+x*.296516; b2=.57*b2+x*1.05269;
        double v=pink?b0+b1+b2+.1848*x:sin(tau*1000*i/N);
        buf[2*i]=buf[2*i+1]=(float)v;
        m=fmax(m,fabs(v));
    }
    for (int i=0;i<2*N;i++) buf[i]*=.70794578/m;
    PlinkDSP *d=make(space,1);
    clock_t start=clock();
    run(d,N);
    double ms=(clock()-start)*1000./CLOCKS_PER_SEC;
    double tp=peak();
    printf("Space %d %s %.3f dBTP %.2f ms CPU/s\n",space,pink?"pink":"sine",tp,ms);
    assert(tp<=-1);
    pa_destroy(d);
}
static void rates(void) {
    const int rates[]={8000,44100,48000,96000,192000,384000};
    for (unsigned j=0;j<sizeof rates/sizeof *rates;j++) {
        int fs=rates[j];
        PlinkDSP *d=pa_create(fs);
        assert(d);
        pa_effects(d,0,0,0,0,1,0,1,1);
        memset(buf,0,sizeof buf);
        buf[0]=.1f;
        run(d,4096);
        int p=0;
        for (int i=1;i<4096;i++) if (fabs(buf[2*i])>fabs(buf[2*p])) p=i;
        printf("%d Hz impulse peak %d expected %d level %.4f\n",fs,p,pa_effect_delay(fs),buf[2*p]);
        assert(abs(p-pa_effect_delay(fs))<=fs/4000+1 && fabs(buf[2*p])>.005);
        for (int i=0;i<8192;i++) buf[i]=.708*sin(tau*997*(i/2)/fs);
        clock_t begin=clock();
        run(d,4096);
        double load=(clock()-begin)/(double)CLOCKS_PER_SEC*fs/4096;
        printf("CPU/audio %.3f ",load);
        printf("meter %.8f\n",pa_peak(d)); assert(pa_peak(d)<=.875);
        pa_destroy(d);
    }
}
static void transitions(void) {
    PlinkDSP *d=make(0,0);
    for (int mode=0;mode<5;mode++) {
        if (mode==3) pa_reference(d,0,0,0,0);
        else pa_effects(d,0,0,0,0,1,0,mode==1||mode==4,mode==1||mode==4);
        for (int i=0;i<4096;i++) buf[i]=ref[i]=mode>=2?0:.01*sin(tau*375*(i/2)/N);
        run(d,2048);
        for (int i=2;i<4096;i++) assert(fabs(buf[i]-buf[i-2])<.01);
        if (mode==2 || mode==3) assert(!memcmp(buf+2400,ref+2400,1696*sizeof(float)));
        if (mode==4) for(int i=0;i<4096;i++) assert(fabs(buf[i])<.0005);
    }
    pa_destroy(d);
}
static void switching(void) {
    PlinkDSP *d=make(0,0);
    for (int i=0;i<N;i++) buf[2*i]=buf[2*i+1]=.70794578*sin(tau*750*i/N);
    for (int i=0;i<N;i+=6000) {
        pa_effects(d,0,0,0,0,1,0,(i/6000)%2,(i/6000)%2);
        pa_process(d,buf+2*i,6000);
        // A 32-frame parallel crossfade nulls 750 Hz at the midpoint.
        double m=0;
        for (int k=i+568;k<i+632;k++) m=fmax(m,fabs(buf[2*k]));
        assert(m>.55);
        if (i && !(i/6000%2)) {
            for (int k=i+1200;k<i+6000;k++)
                assert(buf[2*k]==(float)(.70794578*sin(tau*750*k/N)));
        }
    }
    assert(peak()<=-1);
    pa_destroy(d);
}

static void queued_peak(void) {
    // At 8 kHz the second peak used to escape while gain recovered.
    PlinkDSP *d=pa_create(8000);
    assert(d);
    pa_effects(d,0,0,0,0,1,0,.00001f,0);
    memset(buf,0,sizeof buf);
    buf[0]=16;
    buf[60]=15.99f;
    run(d,512);
    assert(fabs(buf[2*(pa_effect_delay(8000)+30)])<=.761);
    pa_destroy(d);
}
static void intersample(void) {
    PlinkDSP *d=make(.00001f,0);
    for (int i=0;i<N;i++) {
        buf[2*i]=.99*sin(tau*(i*.25+.125));
        buf[2*i+1]=buf[2*i]*.125;
    }
    run(d,N);
    // Samples alone never reach the detector threshold.
    assert(fabs(buf[40000])<.60 && fabs(buf[40000])>.45);
    assert(fabs(buf[40001]/buf[40000]-.125)<.0001);
    memset(buf+2*N-100,0,100*sizeof(float));
    assert(peak()<=-1);
    pa_destroy(d);
}

#include "quality.c"
static void width_match(int stereo, float width) {
    double power[2]={0};
    for (unsigned side=0;side<2;side++) {
        BlindMix *m=blind_create(N);
        PlinkDSP *normal=pa_create(N);
        assert(m && normal);
        pa_effects(m->b,0,0,0,0,width,0,0,0);
        blind_select(m,101+side);
        for (int i=0;i<N;i++) {
            double gain=i<N-128?.85:0;
            buf[2*i]=gain*sin(tau*997*i/N);
            buf[2*i+1]=stereo?gain*sin(tau*1103*i/N):buf[2*i];
        }
        realtime=1;
        blind_render(m,normal,buf,N);
        realtime=0;
        double tp=peak();
        unsigned heard=(unsigned)blind_progress(m);
        printf("Width %.2f stereo %d side %u %.4f dBTP credit %u\n",width,stereo,side,tp,heard);
        assert(tp<=-1);
        assert(stereo ? heard>N/2 : heard==blind_equivalent);
        for (int i=N;i<2*(N-128);i++) power[side]+=buf[i]*buf[i];
        blind_free(m);
        pa_destroy(normal);
    }
    double residual=10*log10(power[1]/power[0]);
    printf("Matched Width residual %+.5f dB\n",residual);
    assert(fabs(residual)<=.2);
}

int main(void) {
    transfer(); profiles(); music(); combinations(); boost_sweep(); combined_hot(); boost_limits(); boost_edges(); end_of_input(); eq_timing();
    for (int stereo=0;stereo<2;stereo++) { width_match(stereo,1.01f); width_match(stereo,1.15f); }
    rates(); transitions(); switching(); intersample(); queued_peak();
    (void)checked_malloc;
    PlinkDSP *a=make(0,0),*b=make(0,0);
    pa_configure(a,2,1,-1,0,1.1,.3,0);
    pa_effects(b,2,1,-1,0,1.1,.3,0,0);
    for (int i=0;i<N*2;i++) buf[i]=ref[i]=.2*sin(i*.2);
    pa_process(a,ref,N);run(b,N);assert(!memcmp(ref,buf,sizeof buf));
    for (int i=0;i<30;i++) {
        pa_effects(b,1,0,0,0,1,0,i%2,i%3==0);
        buf[0]=NAN;buf[1]=INFINITY;
        run(b,1600);
    }
    pa_destroy(a);pa_destroy(b);
    impulses();
    double bass=tone(63,1,0),mid=tone(1000,1,0),width=tone(2032,-1,1)-tone(2032,1,1);
    printf("Boost 63 Hz %.2f dB, 1 kHz %.2f dB, Space S/M 2032 Hz %.2f dB\n",bass,mid,width);
    assert(fabs(bass-4.082)<.01 && fabs(mid-4.082)<.01 && width>3.9 && width<4.1);
    for (int i=0;i<2;i++) for(int j=0;j<2;j++) hot(i,j);
}
