"""Rebuild the standalone blind test using the exact embedded DSP from the Lab."""
import sys
import base64
import html
import re
from pathlib import Path
src = Path(__file__).resolve().parent
root = src.parent
def read(p):
    return p.read_text(encoding="utf-8")
template = read(src / "template.html")
icon = (root/"Mac/Assets.xcassets/AppIcon.appiconset/AEQ-32@2x.png").read_bytes()
assert template.count("@@ICON@@") == 2
template = template.replace("@@ICON@@",base64.b64encode(icon).decode("ascii"))
wasm = re.search(r"atob\('([A-Za-z0-9+/=]+)'\)",read(root/"AEQ-Listening-Lab.html"))[1]
assert base64.b64decode(wasm)[:4] == b"\x00asm"
for key,val in {"RENDER":read(src/"render.js"),"SESSION":read(src/"session.js"),
                "APP":read(src/"app.js"),"WASM":wasm,
                "NOTICES":html.escape(read(root/"Lab/NOTICE.txt"))}.items():
    assert template.count("@@"+key+"@@")==1
    template=template.replace("@@"+key+"@@",val)
path=root/"AEQ-Blind-AB.html"
if "--check" in sys.argv:
    if read(path) != template:
        sys.exit("Stale AEQ-Blind-AB.html. Rebuild PersonalProfile/build.py")
    sys.exit(0)
path.write_text(template,encoding="utf-8")
print("Built",path.name)
