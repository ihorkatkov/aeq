"""Optional historical comparison against the owner's two local 48 kHz reference captures."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

import numpy as np
import pyloudnorm as pyln
from scipy.io import wavfile
from scipy.signal import resample_poly

root = Path(__file__).resolve().parents[2]
base = Path(sys.argv[1])
index = json.loads((base / 'index.json').read_text())
meter = pyln.Meter(48000)
source = (base / 'dry.raw').read_bytes()
dry = np.frombuffer(source, np.float32).reshape(-1, 2)
with tempfile.TemporaryDirectory() as work:
    exe = Path(work) / 'render'
    subprocess.run(['cc', '-std=c11', '-O3', '-ICore', 'Tests/DSP/replay.c',
                    'Core/PlinkDSP.c', '-lm', '-o', exe], cwd=root, check=True)
    for mode, directory in [('0', base), ('1', base / 'spatial-on')]:
        proc = subprocess.run([exe, mode], input=source, capture_output=True, check=True)
        delay = int(proc.stderr)
        raw = proc.stdout
        rendered = np.frombuffer(raw, np.float32).reshape(-1, 2)[delay:]
        rate, measured = wavfile.read(directory / 'wet_aligned.wav')
        assert rate == 48000 and len(rendered) == len(measured) - delay
        for key in ['L', 'R', 'M', 'S', 'pink-24', 'pink-3', 'tone-3']:
            start, end = index[key]
            p = rendered[start:end]
            q = measured[start:start+len(p)]
            delta = meter.integrated_loudness(p) - meter.integrated_loudness(q)
            peak = 20 * np.log10(abs(resample_poly(p, 8, 1, axis=0)).max())
            corr = np.corrcoef(p.ravel(), q.ravel())[0, 1]
            print(f'Space {mode} {key} {delta:+.4f} LU {peak:.3f} dBTP r={corr:.4f}')
            assert peak <= -1
            # These external captures used the retired FIR and Boost voicing.
            assert np.isfinite(delta) and np.isfinite(corr)
            # Guard the replacement against the aligned original, independently
            # of the historical hardware capture and its obsolete voicing.
            if key in ('M','pink-24'):
                center = p.mean(axis=1)
                original = dry[start:start+len(p)].mean(axis=1)
                assert np.corrcoef(center, original)[0,1] > .99
                lift = 10*np.log10(np.mean(center**2)/np.mean(original**2))
                assert 3.5 < lift < 4.2
