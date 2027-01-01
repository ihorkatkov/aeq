// Shared by native and WASM. Only creation allocates and designs filters.
enum { lookahead = 32, taps = 16, ring = 16384 };
typedef struct {
    unsigned cursor, flush, early[4], length[4];
    double bass, air, roomHP, roomLP, lowSide, bandSide;
    double lowMid, diffuse, damp[4];
    // 42.6 ms at 384 kHz, enough for the longest line including prime rounding.
    float field[ring], line[4][ring];
    Frame window[2*lookahead];
    double phases[3][taps], gain, currentPeak, previousPeak;
} Effects;

int pa_effect_delay(double rate) {
    return valid_rate(rate) ? lookahead : 0;
}

static unsigned prime_delay(double fs, double seconds) {
    unsigned n = (unsigned)round(fs*seconds) | 1u;
    for (;; n+=2) {
        unsigned i=3;
        while (i*i<=n && n%i) i+=2;
        if (i*i>n) return n;
    }
}

static Effects *effects_create(double fs) {
    Effects *e=calloc(1,sizeof *e);
    if (!e) return NULL;
    e->gain=1;
    e->bass=1-exp(-tau*155/fs);
    e->air=1-exp(-tau*10000/fs);
    e->roomHP=1-exp(-tau*200/fs);
    e->roomLP=1-exp(-tau*6000/fs);
    const double early[]={.0113,.0167,.0233,.0301};
    const double lines[]={.0197,.0263,.0337,.0403};
    for (int i=0;i<4;i++) {
        e->early[i]=prime_delay(fs,early[i]);
        e->length[i]=prime_delay(fs,lines[i]);
    }
    for (int j=0;j<3;j++) {
        double sum=0;
        for (int i=0;i<taps;i++) {
            double x=tau*.5*(i-(taps/2-1)-.25*(j+1));
            sum+=e->phases[j][i]=sin(x)/x*(.5+.5*cos(x/(taps/2)));
        }
        for (int i=0;i<taps;i++) e->phases[j][i]/=sum;
    }
    return e;
}

// Center excitation and side-only return keep every reflection out of mono.
// Orthogonal Hadamard feedback has norm .56 after scaling, before HF loss.
static inline double room(Effects *e, double mid) {
    unsigned n=e->cursor, pos=n%ring;
    e->lowMid+=e->roomHP*(mid-e->lowMid);
    e->diffuse+=e->roomLP*(mid-e->lowMid-e->diffuse);
    e->field[pos]=(float)e->diffuse;
    double a[4], d[4];
    for (int i=0;i<4;i++) {
        a[i]=e->field[(n-e->early[i])%ring];
        double v=e->line[i][(n-e->length[i])%ring];
        e->damp[i]+=e->roomLP*(v-e->damp[i]);
        d[i]=e->damp[i];
    }
    double p=d[0]+d[1], q=d[0]-d[1], r=d[2]+d[3], s=d[2]-d[3];
    e->line[0][pos]=(float)(a[0]+.28*(p+r));
    e->line[1][pos]=(float)(a[1]+.28*(q+s));
    e->line[2][pos]=(float)(a[2]+.28*(p-r));
    e->line[3][pos]=(float)(a[3]+.28*(q-s));
    return .025*a[0]-.021*a[1]+.017*a[2]-.014*a[3]+.009*(q-s);
}

// Mirrored window keeps all three fractional phases contiguous. Hold each
// block maximum until its last sample exits the linked lookahead.
static inline Frame protect(Effects *e, Frame in, double release, double mix) {
    unsigned n=e->cursor%lookahead;
    Frame out=e->window[n];
    e->window[n+lookahead]=in;
    // On bypass changes slew ONE read position between zero and full
    // lookahead. Mixing dry with a delayed copy would notch every odd
    // multiple of fs/(2*lookahead) at the midpoint of the fade.
    if (mix>0 && mix<1) {
        double pos=(1-mix)*lookahead;
        unsigned i=pos>=lookahead ? lookahead-1 : (unsigned)pos;
        Frame a=e->window[n+i], b=e->window[n+i+1];
        out=(Frame){a.l+(pos-i)*(b.l-a.l),a.r+(pos-i)*(b.r-a.r)};
    }
    e->window[n]=in;
    const Frame *w=e->window+n+lookahead+1-taps;
    double peak=fmax(fabs(in.l),fabs(in.r));
    for (int j=0;j<3;j++) {
        double l=0,r=0;
        for (int i=0;i<taps;i++) {
            l+=w[i].l*e->phases[j][i];
            r+=w[i].r*e->phases[j][i];
        }
        peak=fmax(peak,fmax(fabs(l),fabs(r)));
    }
    if (!n) {
        e->previousPeak=e->currentPeak;
        e->currentPeak=0;
    }
    e->currentPeak=fmax(e->currentPeak,peak);
    double bound=fmax(e->currentPeak,e->previousPeak);
    e->gain+=(1-e->gain)*release;
    if (bound*e->gain>.76) e->gain=.76/bound;
    // Slew latency only. Peak protection stays fully linked through fades.
    return (Frame){out.l*e->gain,out.r*e->gain};
}

static Frame effect_sample(Effects *e, Frame x, double space, double boost, double release, double mix) {
    // Width and crossfeed have already shaped Side. Apply one complementary
    // crossover to Side. Mid shares only the final limiter delay.
    double mid=.5*(x.l+x.r), side=.5*(x.l-x.r);
    e->lowSide+=e->bass*(side-e->lowSide);
    e->bandSide+=e->air*(side-e->lowSide-e->bandSide);
    side+=space*(.25*e->bandSide-.9*e->lowSide+room(e,mid));
    // Small fixed loudness allowance for extra Side energy. Broad-band
    // Boost leaves the user's Bass shelf and preset shape intact.
    double gain=(1+.6*boost)*(1-.04*space);
    Frame y=protect(e,(Frame){gain*(mid+side),gain*(mid-side)},release,mix);
    ++e->cursor;
    return y;
}
