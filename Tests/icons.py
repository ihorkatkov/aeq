"""Inspect built catalogs, plist linkage and decoded artwork without launching either app."""
import json
from pathlib import Path
import plistlib
import struct
import subprocess
import sys
import tempfile


def run(*args):
    return subprocess.check_output(args).decode().strip()


def names(resources):
    return {entry.get("Name") for entry in json.loads(run("xcrun", "assetutil", "--info", resources / "Assets.car"))}


def check_png(path, size, opaque=False):
    props = run("sips", "-g", "pixelWidth", "-g", "pixelHeight", "-g", "hasAlpha", path)
    assert f"pixelWidth: {size}" in props and f"pixelHeight: {size}" in props, path
    if opaque:
        assert "hasAlpha: no" in props, path


def check_bars(path):
    # Decode even Apple's optimized CgBI PNG using ImageIO. A placeholder
    # or generic app icon won't have the five bright runs across the centre.
    with tempfile.TemporaryDirectory() as tmp:
        bitmap = Path(tmp) / "icon.bmp"
        run("sips", "-s", "format", "bmp", path, "--out", bitmap)
        data = bitmap.read_bytes()
    offset, = struct.unpack_from("<I", data, 10)
    width, height, _, bits = struct.unpack_from("<iiHH", data, 18)
    assert bits in (24, 32) and width == abs(height)
    step = bits // 8
    stride = (width * step + 3) & ~3
    row = offset + stride * (width // 2)
    bright = [sum(data[i:i+3]) > 195 for i in range(row, row + width * step, step)]
    assert sum(b and not a for a, b in zip(bright, bright[1:])) == 5, path


for platform in ("Mac", "iOS"):
    icons = Path(platform) / "Assets.xcassets/AppIcon.appiconset"
    slots = json.loads((icons / "Contents.json").read_text())["images"]
    for entry in slots:
        size = int(entry["size"].split("x")[0]) * int(entry["scale"][0])
        check_png(icons / entry["filename"], size, platform == "iOS")

for bundle in map(Path, sys.argv[1:]):
    if (bundle / "Contents").exists():
        resources = bundle / "Contents/Resources"
        info = plistlib.loads((bundle / "Contents/Info.plist").read_bytes())
        assert info["CFBundleIconName"] == "AppIcon" and info["CFBundleIconFile"].split(".")[0] == "AppIcon"
        assert {"AppIcon", "AEQMark"} <= names(resources)
        with tempfile.TemporaryDirectory() as tmp:
            out = Path(tmp) / "decoded.iconset"
            run("iconutil", "-c", "iconset", resources / "AppIcon.icns", "-o", out)
            check_png(out / "icon_128x128@2x.png", 256)
            check_bars(out / "icon_128x128@2x.png")
    else:
        info = plistlib.loads((bundle / "Info.plist").read_bytes())
        assert info["CFBundleIcons"]["CFBundlePrimaryIcon"]["CFBundleIconName"] == "AppIcon"
        assert info["UILaunchScreen"]["UIImageName"] == "AEQBrand"
        assert {"AppIcon", "AEQBrand"} <= names(bundle)
        assert "AEQMark" in names(bundle / "PlugIns/AEQLive.appex")
        check_png(bundle / "AppIcon60x60@2x.png", 120)
        check_bars(bundle / "AppIcon60x60@2x.png")
    print("PASS compiled icons", bundle)
