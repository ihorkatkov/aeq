"""uv run --with numpy --with scipy --with pyloudnorm Tests/DSP/tiers.py"""
import ctypes as c
from pathlib import Path
import subprocess
import tempfile

import numpy as np
import pyloudnorm
from scipy.signal import resample_poly, upfirdn

fs = 48000
t = np.arange(fs) / fs
meter = pyloudnorm.Meter(fs)


def db(x):
    return 20*np.log10(np.maximum(np.abs(x), 1e-12))


def rms(x):
    return np.sqrt(np.mean(x*x))


def render(x, cf=0, space=0, boost=0, preset=0, bass=0, width=1, changes=()):
    y = np.array(x, dtype=np.float32, order='C', copy=True)
    d = lib.pa_create(fs)
    assert d and y.shape == (len(x), 2)
    blocks = [(0, boost, space), *changes]
    for i, (start, amount, room) in enumerate(blocks):
        end = blocks[i+1][0] if i+1 < len(blocks) else len(y)
        if i == 0 or blocks[i-1][1:] != (amount, room):
            lib.pa_effects(d, preset, bass, 0, 0, width, cf, room, amount)
        lib.pa_process(d, y[start:].ctypes.data, end-start)
    lib.pa_destroy(d)
    assert np.isfinite(y).all() and np.max(np.abs(y)) <= 1
    return y.astype(float)


def peak(y):
    return db(np.max(np.abs(resample_poly(y, 8, 1, axis=0, window=('kaiser', 10)))))


def boundaries():
    # 8x Lanczos reconstruction includes the tails on either side of the
    # recording. Never splice the output just to measure a transition.
    k = np.arange(-192, 193)/8
    w = np.sinc(k)*np.sinc(k/24)
    for i in range(8):
        w[i::8] /= sum(w[i::8])

    def reconstruct(y):
        return upfirdn(w, y[:, 0], up=8)

    def tone(hz, phase, count):
        x = np.sin(2*np.pi*hz*np.arange(count)/fs+phase)*10**(-1.41/20)
        return np.repeat(x[:, None], 2, axis=1)

    for v in (0, .25, .5, 1):
        # One call with the original input, then a separate render of silence.
        x = np.vstack([tone(1000, 0, fs), np.zeros((128, 2))])
        y = render(x, boost=v, changes=[(fs, v, 0)])
        cut, drained, extended = (peak(y[:fs+n]) for n in (0, 32, 128))
        print('Boost, external cut, 32-frame drain, extended', v,
              np.round([cut, drained, extended], 4))
        assert np.array_equal(y[fs+32:], np.zeros((96, 2)))
        assert drained <= -1 and abs(drained-extended) < 1e-6
        if not v:
            assert np.array_equal(y, x.astype(np.float32))

    worst = np.full(3, -np.inf)
    for hz in (60, 997, 1000, 4000, 8000, 12000, 14000, 15000, 16000,
               17000, 18000, 19000, 20000, 21000, 22000, 23000, 23750):
        for phase in np.arange(24)*np.pi/24:
            x = np.vstack([tone(hz, phase, 14400), np.zeros((128, 2))])
            y = render(x, boost=1)
            for z in (reconstruct(y), resample_poly(y[:, 0], 8, 1, window=('kaiser', 10))):
                parts = (z[:500*8], z[500*8:-250*8], z[-250*8:])
                levels = [db(np.max(abs(p))) for p in parts]
                assert max(levels) <= -1, (hz, phase, levels)
                worst = np.maximum(worst, levels)
    print('Worst onset, sustained, EOF dBTP', worst.round(4))

    changes = [(8000, 1, 0), (16000, .25, 0), (24000, 1, 1),
               (32000, 0, 1), (40000, 0, 0)]
    worst = np.full(len(changes), -np.inf)
    for hz in (60, 997, 1000, 4000, 8000, 12000, 16000, 20000, 21000, 22000, 23000):
        for phase in np.arange(8)*np.pi/8:
            x = tone(hz, phase, fs)
            x[:512] *= np.linspace(0, 1, 512)[:, None]
            x[-512:] *= np.linspace(1, 0, 512)[:, None]
            y = render(x, changes=changes)
            z = reconstruct(y)[192:]
            for i, (start, _, _) in enumerate(changes):
                tp = db(np.max(abs(z[8*(start-64):8*(start+1300)])))
                assert tp <= -1, (hz, phase, start, tp)
                worst[i] = max(worst[i], tp)
            assert np.array_equal(y[-5000:], x[-5000:].astype(np.float32))
    print('Worst transition dBTP', worst.round(4))


def sweep():
    # Deterministic independent stereo stems, compressed before the DSP.
    beat = t % .25
    kick = np.exp(-beat*36)*np.sin(2*np.pi*76*t)
    vocal = (.25 + .08*np.sin(2*np.pi*4*t))*np.sin(2*np.pi*253*t)
    bass = .32*np.sin(2*np.pi*61*t)
    pad = np.sin(2*np.pi*t[:, None]*[329, 393])
    hat = np.exp(-(t % .125)*72)[:, None]*np.sin(2*np.pi*t[:, None]*[6707, 7103])
    stems = (kick+bass+vocal)[:, None] + .23*pad + .17*hat
    music = np.tanh(1.6*stems)
    music /= np.max(abs(music))
    sine = np.tile(np.sin(2*np.pi*1000*t)[:, None], (1, 2))
    for label, src in [('tone', sine), ('music', music)]:
        for level in [-20, -8, -4.44, -2.50, -1.41, -1]:
            if label == 'tone' and level == -1:
                continue
            x = src*10**(level/20)
            fade = np.sin(np.linspace(0, np.pi/2, 480))**2
            x[:480] *= fade[:, None]
            x[-480:] *= fade[::-1, None]
            base = meter.integrated_loudness(x)
            results = []
            for v in (0, .25, .5, 1):
                y = render(x, boost=v)
                # Compare aligned steady sections, excluding startup and release.
                cut = y[fs//2+(32 if v else 0):fs//2+(32 if v else 0)+19200]
                ref = x[fs//2:fs//2+19200]
                result = [db(rms(cut)/rms(ref)), meter.integrated_loudness(y)-base, peak(y)]
                if label == 'tone':
                    spec = abs(np.fft.rfft(cut[:, 0]))
                    result.append(db(np.linalg.norm(spec[800:4001:400])/spec[400]))
                results.append(result)
            if label == 'music' and level == -2.50:
                assert -9 <= base <= -7
            assert np.all(np.diff(np.array(results)[:, :2], axis=0) > 0)
            assert max(row[2] for row in results[1:]) <= -1
            if label == 'tone':
                assert max(row[3] for row in results[1:]) < -65
            print(label, level, 'LUFS', round(base, 3), np.round(results, 4).tolist())


def run():
    boundaries()
    sweep()
    rng = np.random.default_rng(42)
    white = rng.normal(size=(fs, 2))
    pink = np.fft.irfft(np.fft.rfft(white, axis=0) /
                        np.sqrt(np.maximum(20, np.arange(fs//2+1)))[:, None], axis=0)
    beat = t % .25
    kick = np.exp(-beat*30)*np.sin(2*np.pi*80*t)
    mix = (kick + .16*np.sin(2*np.pi*220*t))[:, None] + .05*white
    mix *= .42/np.max(np.abs(mix))
    tone = np.tile(np.sin(2*np.pi*60*t)[:, None], (1, 2))
    switched = render(tone, bass=4, changes=[(8000, .25, 0), (16000, .5, 0),
                                             (24000, 1, 0), (32000, 0, 0)])
    print('Bass +4 Boost transitions dBTP', round(peak(switched), 4))
    assert peak(switched) <= -1
    pulse = np.zeros_like(white)
    pulse[0, 0] = .125
    # Baseline 487c6a9 white 0/.344/.682/1.335, pink -.329/-.695/-.881/-.654.
    expected = [(0, -.329, -15.752), (.952, -.087, -14.796),
                (1.858, .295, -13.877), (3.546, 1.557, -12.158)]
    for v, targets in zip((0, .25, .5, 1), expected):
        print('level', v)
        for x, target in zip((white, pink, mix), targets):
            y = render(.02*x, space=v)
            ratio = db(rms(y[:, 0]-y[:, 1])/rms(y.sum(axis=1)))
            assert abs(ratio-target) < .02
            print('S/M dB, corr', round(ratio, 3),
                  round(np.corrcoef(y.T)[0, 1], 4))
        pan = render(pulse, cf=v)
        assert np.array_equal(pan, render(pulse[:, ::-1], cf=v)[:, ::-1])
        if v:
            assert not pan[:32].any()
            pan = np.roll(pan, -32, axis=0)
        direct, bleed = np.fft.rfft(pan.T)
        assert np.max(abs(direct+bleed-.125)) < 1e-7
        if v:
            hz = np.array([60, 125, 250, 500, 700, 1000, 2000, 4000, 8000, 16000])
            h = bleed[hz]/direct[hz]
            # Old full-scale 60 Hz bleed/direct was -11.04 dB at 277.21 us.
            assert abs(db(h[0])-db(.55*v)) < .05
            assert 220 < -1e6*np.angle(h[0])/(2*np.pi*60) < 260
            assert abs(db(h[4]/h[0])+3) < .05
            assert np.all(np.diff(db(h)) < 0) and np.all(np.angle(h) < 0)
            print('Hz, relative dB, phase deg, phase delay us')
            print(np.column_stack((hz, db(h), np.angle(h, deg=True),
                                   -1e6*np.angle(h)/(2*np.pi*hz))).round(2))
        y = render(mix, boost=v)
        hot = render(tone, boost=v, bass=4)
        spectrum = abs(np.fft.rfft(hot[fs//2:, 0]))
        thd = db(np.linalg.norm(spectrum[60:301:30])/spectrum[30])
        # Bass +4 alone used to pass -0.2422 dBTP at zero Boost.
        assert thd < -50 and peak(hot) <= -1
        assert np.ptp(db(np.max(abs(hot[fs//2:, 0].reshape(-1, 800)), axis=1))) < .01
        print('LUFS RMS crest TP hotTP hotTHD dB', np.round([
            meter.integrated_loudness(y), db(rms(y)), db(np.max(abs(y))/rms(y)),
            peak(y), peak(hot), thd], 4))
        for preset in range(5):
            assert peak(render(tone, bass=4, boost=v, preset=preset)) <= -1
            out = render(mix/.42, v, v, v, preset, 4, 1.5)
            assert peak(out) <= -1


with tempfile.TemporaryDirectory() as work:
    path = Path(work)/'dsp.so'
    subprocess.run(['cc', '-shared', '-fPIC', '-std=c11', '-O3', 'Core/PlinkDSP.c', '-lm',
                    '-o', path], check=True)
    lib = c.CDLL(str(path))
    lib.pa_create.argtypes = [c.c_double]
    lib.pa_create.restype = c.c_void_p
    lib.pa_effects.argtypes = [c.c_void_p, c.c_int] + [c.c_float]*7
    lib.pa_process.argtypes = [c.c_void_p, c.c_void_p, c.c_uint32]
    lib.pa_destroy.argtypes = [c.c_void_p]
    for fn in (lib.pa_effects, lib.pa_process, lib.pa_destroy):
        fn.restype = None
    run()
