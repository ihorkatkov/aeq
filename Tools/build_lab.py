"""Rebuild the offline listening lab with Zig 0.14.1 (WASI libc included)."""
import base64, html, os, subprocess, tempfile
from pathlib import Path
base = Path(__file__).resolve().parents[1]
exports = 'pa_create pa_effects pa_effect_delay pa_destroy pa_configure pa_reference pa_trim_db pa_process pa_peak pa_response malloc free'.split()
with tempfile.TemporaryDirectory() as work:
    wasm = Path(work) / 'PlinkDSP.wasm'
    subprocess.run([os.environ.get('ZIG', 'zig'), 'cc', '-target', 'wasm32-wasi', '-std=c11',
                    '-O3', '-DPLINK_SINGLE_INSTANCE_THREAD', '-matomics', '-mbulk-memory', '-mexec-model=reactor',
                    'Core/PlinkDSP.c', '-Wl,--strip-all', *['-Wl,--export=' + e for e in exports],
                    '-o', str(wasm)], cwd=base, check=True)
    data = base64.b64encode(wasm.read_bytes()).decode('ascii')
    page = (base/'Lab/template.html').read_text(encoding='utf8')
    notices = html.escape((base/"Lab/NOTICE.txt").read_text(encoding="utf-8"))
    page = page.replace("</body>", "<template><pre>" + notices + "</pre></template></body>")
    assert page.count('@@PLINK_WASM@@') == 1
    (base/'AEQ-Listening-Lab.html').write_text(page.replace('@@PLINK_WASM@@', data),encoding='utf8')
    print(f"Built {wasm.stat().st_size} byte DSP. Output: AEQ-Listening-Lab.html")
