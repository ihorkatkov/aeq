// Offline transfer tests. Include in effects.c for the independent 8x meter.
#include <complex.h>
enum { bins=65536 };
static double complex spectrum[bins];

static void fft(void) {
    for (unsigned i=1,j=0;i<bins;i++) {
        unsigned b=bins/2;
        for (;j&b;b>>=1) j^=b;
        j^=b;
        if (i<j) {
            double complex t=spectrum[i];
            spectrum[i]=spectrum[j];
            spectrum[j]=t;
        }
    }
    for (int m=1;m<bins;m*=2) {
        double complex step=cexp(-I*tau/(2*m));
        for (int i=0;i<bins;i+=2*m) {
            double complex z=1;
            for (int j=0;j<m;j++,z*=step) {
                double complex t=z*spectrum[i+j+m];
                spectrum[i+j+m]=spectrum[i+j]-t;
                spectrum[i+j]+=t;
            }
        }
    }
}

static double db[bins/2];
static void measure_channel(int c, int scale) {
    memset(spectrum,0,sizeof spectrum);
    for (int i=0;i<N;i++)
        spectrum[i]=10.*(c==2?buf[2*i]+buf[2*i+1]:buf[2*i+c])/scale;
    fft();
    for (int i=0;i<bins/2;i++) db[i]=20*log10(cabs(spectrum[i]));
}

static double dip_at(int i) {
    if (db[i]>db[i-1] || db[i]>db[i+1]) return 0;
    double left=db[i],right=db[i];
    for (int j=1;j<=54;j++) {
        left=fmax(left,db[i-j]); right=fmax(right,db[i+j]);
    }
    return fmin(left,right)-db[i];
}

// Worst dip below BOTH shoulders within 40 Hz, measured at 0.73 Hz/bin.
// A wide bass roll-off in Side is intentional. Check Mid absolutely as well.
static void transfer(void) {
    const int input[][2]={{1,1},{1,0},{0,1},{1,-1}};
    for (int level=0;level<=4;level++) {
        double worst=0,lo=100,hi=-100;
        for (int mode=0;mode<4;mode++) {
            PlinkDSP *d=make(level*.25f,0);
            memset(buf,0,sizeof buf);
            buf[0]=.1f*input[mode][0];
            buf[1]=.1f*input[mode][1];
            run(d,N);
            pa_destroy(d);
            for (int c=0;c<3;c++) {
                int scale=c==2?input[mode][0]+input[mode][1]:input[mode][c];
                if (!scale) continue;
                measure_channel(c,scale);
                for (int i=55;i*N/bins<=20000;i++) {
                    assert(isfinite(db[i]));
                    if (c==2) {
                        assert(fabs(db[i])<=.8);
                        if (!mode && i*N/bins>=300 && i*N/bins<=3000) {
                            lo=fmin(lo,db[i]); hi=fmax(hi,db[i]);
                        }
                    }
                    worst=fmax(worst,dip_at(i));
                }
            }
        }
        printf("Space %d%% dip %.3f dB Mid %.3f..%.3f dB\n",25*level,worst,lo,hi);
        assert(worst<=1.8);
    }
}

// BS.1770 K weighting at 48 kHz. All seven overlapping 400 ms windows
// must be above both gates on these continuous synthetic fixtures.
static double loudness(const float *pcm) {
    const Biquad k[]={{1.53512485958697,-2.69169618940638,1.19839281085285,
                       -1.69065929318241,.73248077421585},
                      {1,-2,1,-1.99004745483398,.99007225036621}};
    double block[10]={0}, sum=0;
    for (int c=0;c<2;c++) {
        double u[2]={0},v[2]={0};
        for (int i=0;i<N;i++) {
            double x=pcm[2*i+c];
            for (int j=0;j<2;j++) {
                double y=k[j].b0*x+u[j];
                u[j]=k[j].b1*x-k[j].a1*y+v[j];
                v[j]=k[j].b2*x-k[j].a2*y;
                x=y;
            }
            block[i/(N/10)]+=x*x/(.4*N);
        }
    }
    double low=1e6;
    for (int i=0;i<7;i++) {
        double b=block[i]+block[i+1]+block[i+2]+block[i+3];
        low=fmin(low,b); sum+=b/7;
    }
    assert(low>sum*.1 && -.691+10*log10(low)>-70);
    return -.691+10*log10(sum);
}

static double crest(const float *pcm) {
    double sum=0,m=0;
    for (int i=0;i<2*N;i++) {
        sum+=pcm[i]*pcm[i];
        m=fmax(m,fabs(pcm[i]));
    }
    return 10*log10(m*m*2*N/sum);
}

// Measure rendering alone on the stereo mix. Repeat for clock precision.
// CPU time depends on the host. Enforce the budget on optimized Apple Silicon.
static void budget(void) {
    PlinkDSP *d=make(1,1);
    double best=1e6;
    for (int j=0;j<5;j++) {
        clock_t elapsed=0;
        for (int k=0;k<8;k++) {
            memcpy(buf,ref,sizeof buf);
            clock_t start=clock();
            for (int i=0;i<N;i+=128) pa_process(d,buf+2*i,128);
            elapsed+=clock()-start;
        }
        best=fmin(best,elapsed*1000./(8*CLOCKS_PER_SEC));
    }
    printf("Space + Boost 48 kHz %.3f ms CPU/s (best of five)\n",best);
#if defined(__APPLE__) && defined(__aarch64__) && defined(__OPTIMIZE__) && !defined(AEQ_INSTRUMENTED)
    assert(best<2);
#endif
    pa_destroy(d);
}

static void music(void) {
    for (int genre=0;genre<3;genre++) {
        double top=0;
        for (int i=0;i<N;i++) {
            double t=i/(double)N, beat=fmod(t,.25);
            double sub=sin(tau*45*t)*(genre==0?.65:.27);
            double punch=exp(-beat*65)*(sin(tau*90*beat)+.4*sin(tau*3571*beat));
            double vocal=0;
            for (int j=1;j<=12;j++) vocal+=sin(tau*212*j*t)/j;
            for (int c=0;c<2;c++) {
                double pad=sin(tau*(c?329:331)*t)+.5*sin(tau*(c?784:659)*t);
                ref[2*i+c]=sub+punch+vocal*(genre==1?.6:.24)+pad*(genre==2?.55:.2);
                top=fmax(top,fabs(ref[2*i+c]));
            }
        }
        for (int i=0;i<2*N;i++) ref[i]*=.70794578/top;
        if (genre==2) budget();
        for (int bass=0;bass<=4;bass+=2) {
            PlinkDSP *d=pa_create(N);
            assert(d);
            pa_effects(d,0,bass,0,0,bass?1.15:1,bass?.25:0,1,bass?1:0);
            memcpy(buf,ref,sizeof buf);
            run(d,N);
            double tp=peak(),lu=loudness(buf)-loudness(ref),cf=crest(buf)-crest(ref);
            printf("Mix %d Bass +%d %.3f dBTP %+.3f LU crest %+.3f dB\n",genre,bass,tp,lu,cf);
            assert(tp<=-1 && fabs(cf)<3 && (bass?fabs(lu)<4:fabs(lu)<1));
            pa_destroy(d);
        }
    }
}

static void profiles(void) {
    for (int id=3;id<=4;id++) {
        double trim=pa_trim_db(N,id,0,0,0);
        for (int hz=120;hz<=250;hz+=5) {
            double db=pa_response(N,id,0,0,0,hz)-trim;
            if (id==4) assert(db<-1.5 && db>-3);
            else assert(db<0 && db>-.5);
        }
        for (int hz=2500;hz<=4000;hz+=10) {
            double db=pa_response(N,id,0,0,0,hz)-trim;
            assert(db>(id==4?1.25:.3) && db<(id==4?2:1));
        }
        for (int hz=20;hz<20000;hz+=10) {
            double db=pa_response(N,id,0,0,0,hz);
            assert(db<=.001 && (id!=3 || fabs(db-trim)<.8));
        }
    }
}

// Width and crossfeed may change Side, never the mono fold-down. Check the
// actual sample stream including ER and tail on an asymmetric low-level mix.
static void combinations(void) {
    double narrow[2]={0};
    for (int w=0;w<=2;w++) for (int cf=0;cf<=1;cf++) {
        PlinkDSP *d=pa_create(N);
        assert(d);
        pa_effects(d,0,0,0,0,.5f+.5f*w,cf,1,0);
        for (int i=0;i<N;i++) {
            double mid=.02*sin(tau*997*i/N);
            double side=.02*(sin(tau*40*i/N)+sin(tau*2000*i/N));
            buf[2*i]=mid+side;
            buf[2*i+1]=mid-side;
        }
        run(d,N);
        double bass=0,upper=0;
        for (int i=N/2;i<N;i++) {
            double t=tau*(i-pa_effect_delay(N))/N;
            double mid=.5*(buf[2*i]+buf[2*i+1]);
            assert(fabs(mid-.018432*sin(997*t))<1e-7);
            double side=.5*(buf[2*i]-buf[2*i+1]);
            bass+=side*sin(40*t);
            upper+=side*sin(2000*t);
        }
        if (!w) narrow[cf]=upper;
        else assert(fabs(upper/narrow[cf]-(1+w))<.001);
        assert(upper>100 && fabs(bass)<.3*upper);
        pa_destroy(d);
    }
}

// Pre-change 487c6a9 full Boost RMS lift at -20/-8/-4.44/-2.5/-1.41:
// +4.0824, +4.0824, +2.0563, +0.1163, -0.9737 dB. Detect flattening
// across intermediate settings too, for both tones and mastered stereo.
static double steady(const float *pcm, int offset) {
    double sum=0;
    for (int i=N/2;i<9*N/10;i++) for (int c=0;c<2;c++) {
        double x=pcm[2*(i+offset)+c];
        sum+=x*x;
    }
    return 10*log10(sum/(.8*N));
}

static void boost_sweep(void) {
    const double input[]={-20,-8,-4.44,-2.5,-1.41,-1};
    const double expected[]={4.0824,4.0824,2.3581,.9717,.1998};
    for (int music=0;music<=1;music++) for (int k=0;k<5+music;k++) {
        double maximum=0;
        for (int i=0;i<N;i++) {
            double t=i/(double)N;
            double kick=exp(-36*fmod(t,.25))*sin(tau*76*t);
            double vocal=(.25+.08*sin(tau*4*t))*sin(tau*253*t);
            double bass=.32*sin(tau*61*t);
            for (int c=0;c<2;c++) {
                double pad=.23*sin(tau*(c?393:329)*t);
                double hat=.17*exp(-72*fmod(t,.125))*sin(tau*(c?7103:6707)*t);
                double x=music?tanh(1.6*(kick+vocal+bass+pad+hat)):sin(tau*1000*t);
                maximum=fmax(maximum,fabs(x));
                ref[2*i+c]=x;
            }
        }
        for (int i=0;i<N;i++) {
            double edge=fmin(i,N-1-i);
            double fade=edge<480?sin(.25*tau*edge/479):1;
            double gain=pow(10,input[k]/20)/maximum*fade*fade;
            for (int c=0;c<2;c++) ref[2*i+c]*=gain;
        }
        double base=loudness(ref), lastRMS=-1,lastLU=-1;
        if (music && k==3) assert(base>=-9 && base<=-7);
        const int steps[]={0,1,2,4};
        for (int step=0;step<4;step++) {
            int j=steps[step];
            PlinkDSP *d=make(0,j*.25f);
            memcpy(buf,ref,sizeof buf);
            run(d,N);
            pa_destroy(d);
            if (!j) assert(!memcmp(buf,ref,sizeof buf));
            double rms=steady(buf,j?pa_effect_delay(N):0)-steady(ref,0);
            double lu=loudness(buf)-base;
            double tp=peak();
            printf("%s %+.2f dBFS %.2f LUFS Boost %d%% RMS %+.4f LU %+.4f TP %.4f\n",
                   music?"stems":"tone",input[k],base,25*j,rms,lu,tp);
            double minimum=music?.25:.02;
            assert(rms-lastRMS>minimum && lu-lastLU>minimum);
            if (j) assert(tp<=-1);
            if (j==4 && !music) assert(fabs(rms-expected[k])<.01);
            lastRMS=rms;
            lastLU=lu;
        }
    }
}

// A cold peak and changing width should reach the same linked guard even
// when neither effect is at an endpoint.
static void combined_hot(void) {
    for (int id=0;id<5;id++) {
        PlinkDSP *d=pa_create(N);
        pa_effects(d,id,4,0,0,1.5,.45,.5,.5);
        for (int i=0;i<N;i++) {
            buf[2*i]=sin(tau*60*i/N);
            buf[2*i+1]=.7*sin(tau*397*i/N)+.3*sin(tau*8399*i/N);
        }
        run(d,N);
        double tp=peak();
        printf("Preset %d hot asymmetric %.3f dBTP\n",id,tp);
        assert(tp<=-1);
        pa_destroy(d);
    }
    PlinkDSP *a=make(.5,0), *b=make(.5,0);
    for (int i=0;i<N;i++) buf[2*i]=buf[2*i+1]=ref[2*i]=ref[2*i+1]=.99*sin(tau*100*i/N);
    pa_process(a,buf,N/2);
    pa_process(b,ref,N/2);
    pa_effects(a,0,0,0,0,1,0,.5,1e-6f);
    pa_process(a,buf+N,N/2);
    pa_process(b,ref+N,N/2);
    for (int i=N;i<2*N;i++) assert(fabs(buf[i]-ref[i])<1e-5);
    pa_destroy(a);
    pa_destroy(b);
}

static void hot_bass(float amount);

// Keep the last samples of lookahead in the measurement. Cutting a tone
// mid-cycle at a file boundary creates an unrelated reconstruction spike.
static void boost_limits(void) {
    const int rates[]={8000,44100,48000,96000,192000,384000};
    for (unsigned r=0;r<sizeof rates/sizeof *rates;r++) {
        int fs=rates[r], n=(N-256)/(fs/100)*(fs/100);
        for (int mode=0;mode<3;mode++) {
            PlinkDSP *d=pa_create(fs);
            pa_effects(d,0,mode==2?4:0,0,0,1,0,0,1);
            memset(buf,0,sizeof buf);
            for (int i=0;i<n;i++) {
                double x=mode==0 ? pow(10,-1.41/20)*sin(tau*1000*i/fs) :
                         mode==1 ? .99*sin(tau*(i*.25+.125)) : sin(tau*100*i/fs);
                buf[2*i]=x;
                buf[2*i+1]=mode==1?.125*x:x;
            }
            run(d,N);
            double tp=peak();
            printf("Cold Boost %d Hz case %d %.4f dBTP\n",fs,mode,tp);
            assert(tp<=-1);
            pa_destroy(d);
        }
    }
    const float amounts[]={0,.25f,.5f,1};
    for (unsigned i=0;i<4;i++) hot_bass(amounts[i]);
}

static void hot_bass(float amount) {
    PlinkDSP *d=pa_create(N);
    pa_effects(d,0,4,0,0,1,0,0,amount);
    for (int i=0;i<N;i++) buf[2*i]=buf[2*i+1]=sin(tau*60*i/N);
    run(d,N);
    double low=1,high=0,distortion=0,base=0;
    for (int i=N/2;i<N;i+=800) {
        double top=0;
        for (int j=0;j<800;j++) top=fmax(top,fabs(buf[2*(i+j)]));
        low=fmin(low,top);
        high=fmax(high,top);
    }
    for (int h=1;h<=10;h++) {
        double complex bin=0;
        for (int i=N/2;i<N;i++) bin+=buf[2*i]*cexp(I*tau*60*h*i/N);
        if (h==1) base=cabs(bin);
        else distortion+=pow(cabs(bin),2);
    }
    double thd=10*log10(distortion/(base*base)),ripple=20*log10(high/low);
    double tp=peak();
    printf("Hot bass +4 Boost %.0f%% THD %.4f dB ripple %.6f dB %.4f dBTP\n",
           amount*100,thd,ripple,tp);
    assert(thd< -50 && ripple<.01 && tp<=-1);
    pa_destroy(d);
}

static void boost_edges(void) {
    double last=0;
    const float amounts[]={.01f,.05f,.10f,.15f,.25f,.5f,1};
    for (unsigned j=0;j<sizeof amounts/sizeof *amounts;j++) {
        PlinkDSP *d=make(0,amounts[j]);
        for (int i=0;i<N;i++) buf[2*i]=buf[2*i+1]=ref[2*i]=ref[2*i+1]=.85*sin(tau*997*i/N);
        run(d,N);
        double lift=steady(buf,pa_effect_delay(N))-steady(ref,0);
        printf("Boost %.2f hot 997 Hz lift %+.5f dB\n",amounts[j],lift);
        assert(lift>last);
        last=lift;
        pa_destroy(d);
    }
    PlinkDSP *d=make(0,1);
    for (int i=0;i<2*N;i++) buf[i]=.99f;
    run(d,N/2);
    pa_effects(d,0,0,0,0,1,0,0,0);
    pa_process(d,buf+N,N/2);
    for (int i=N;i<2*N;i++) assert(fabs(buf[i]-buf[i-2])<.005);
    assert(buf[2*N-1]==.99f);
    pa_destroy(d);
}

// Supply silence on the input side of the DSP so the detector sees EOF
// before the last 32 wet frames leave its queue. No output fade or splice.
static void end_of_input(void) {
    const int hz[]={1000,8000,16000,22000,23000,23750};
    for (unsigned j=0;j<sizeof hz/sizeof *hz;j++) {
        PlinkDSP *d=make(0,1);
        for (int i=0;i<N-128;i++)
            buf[2*i]=buf[2*i+1]=.85*sin(tau*hz[j]*i/N+.7);
        run(d,N-128);
        memset(buf+2*(N-128),0,256*sizeof(float));
        pa_process(d,buf+2*(N-128),32);
        double tp=peak();
        pa_process(d,buf+2*(N-96),96);
        for (int i=2*(N-96);i<2*N;i++) assert(buf[i]==0);
        printf("Boost %d Hz drained %.4f dBTP\n",hz[j],tp);
        assert(tp<=-1);
        pa_destroy(d);
    }
    PlinkDSP *d=make(0,0);
    for (int i=0;i<N;i++) {
        double fade=fmin(1,fmin(i,N-1-i)/512.);
        buf[2*i]=buf[2*i+1]=.85*fade*sin(tau*22000*i/N+.7);
    }
    const float boost[]={0,1,.25,1,0,0}, space[]={0,0,0,1,1,0};
    for (int j=0;j<6;j++) {
        pa_effects(d,0,0,0,0,1,0,space[j],boost[j]);
        pa_process(d,buf+2*j*8000,8000);
    }
    assert(peak()<=-1);
    pa_destroy(d);
}

// Both setters must use the same delay for EQ alone. Enabling Boost or
// Space over an active EQ must not add another delay or restart the queue.
static void eq_timing(void) {
    PlinkDSP *a=pa_create(N), *b=pa_create(N);
    pa_configure(a,0,4,0,0,1,0,0);
    pa_effects(b,0,4,0,0,1,0,0,0);
    memset(buf,0,sizeof buf);
    buf[0]=buf[1]=.25f;
    memcpy(ref,buf,sizeof buf);
    pa_process(a,buf,N);
    pa_process(b,ref,N);
    assert(!memcmp(buf,ref,sizeof buf));
    for (int i=0;i<64;i++) assert(buf[i]==0);
    assert(buf[64]>.1 && pa_effect_delay(N)==32);
    pa_destroy(a);
    pa_destroy(b);

    PlinkDSP *d=make(0,0);
    for (int i=0;i<N;i++) buf[2*i]=buf[2*i+1]=ref[2*i]=ref[2*i+1]=.8*sin(tau*750*i/N);
    const float amounts[]={0,0,.25,.5,1,0,0,0};
    for (int j=0;j<8;j++) {
        pa_effects(d,0,j>0&&j<7?4:0,0,0,1,0,j==5?.5:0,amounts[j]);
        pa_process(d,buf+12000*j,6000);
        double maximum=0;
        for (int k=568;k<632;k++) maximum=fmax(maximum,fabs(buf[12000*j+2*k]));
        assert(maximum>.3);
    }
    assert(!memcmp(buf+2*(N-4000),ref+2*(N-4000),8000*sizeof(float)));
    assert(peak()<=-1);
    pa_destroy(d);
}
