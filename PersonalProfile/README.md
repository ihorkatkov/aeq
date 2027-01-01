# AEQ Blind A/B

Open [AEQ-Blind-AB.html](../AEQ-Blind-AB.html) locally in a modern browser. Choose familiar stereo recordings and a starting preset. The test measures listening preferences. It does not assess hearing or prove you can distinguish two signals.

## Listening

- Turn off other processing, including AEQ System. Keep your volume and headphones the same throughout.
- Use one track of at least 60 seconds, two of at least 40 seconds each, or three of at least 20 seconds each. Browser decoding support varies. Files are decoded one at a time in memory.
- Use **A** and **B** to switch in the same ten-second loop. Press **Space** to pause or resume. Listen to both sides for at least 1.5 seconds each. Pick your favorite or choose **No preference**.

## Quick preview

AEQ selects six non-overlapping clips. Three are for tuning and three are reserved for preview. Both versions use the same WebAssembly renderer as the Listening Lab. The louder side is attenuated to match stereo RMS. This reduces level bias without guaranteeing identical perceived loudness.

Each of six controls gets three comparisons. Every value appears once on each side.

| Control | Values |
| --- | --- |
| Bass, Presence, Air | −1.5, 0, +1.5 dB |
| Stereo width | 85%, 100%, 115% |
| Crossfeed | 0%, 20%, 40% |
| Space | 0%, 50%, 100% |

A value must beat both alternatives to win. After 18 choices unresolved controls keep their starting values. Boost is fixed at the saved value or zero. Two of three combined wins show a suggestion only. Identical proposals skip the preview.

Reserve at least three other recordings before tuning to enable [voluntary verification](../docs/Blind-AB-Verification.md). The fixed candidate needs 10 of 12 wins. Decoded stereo PCM is compared locally for exact duplicates. Altered masters may evade this check. Comfort attenuation is temporary. Only explicit manual Boost changes affect the exported Tone.

## Use your result

**Copy profile** and **Download profile** produce the same eight fields for [Mac tuning](../Mac/Profiles.swift). If clipboard access is unavailable, select the JSON manually.

```json
{"preset":"flat","bass":1.5,"presence":0,"air":0,"width":1.15,"crossfeed":0,"space":0.5,"boost":0.5}
```

On Mac, lower the volume first, especially when using Boost. RMS matching only applies inside the test. Choose **Paste tuning**, listen and select **Save** for the intended output. In System, Undo save then Restore recovers a replaced profile. First saves and Library track saves cannot be undone. Copy old values and gain first.

**Download session** includes the headphone name you entered, candidate settings, answers, clip offsets, file numbers, exposure times and matching adjustments. It excludes audio and filenames.

## Rebuild and verify

Run from the repository root. After changing the C engine, rebuild the Listening Lab with `python3 Tools/build_lab.py` first.

```sh
python3 PersonalProfile/build.py
python3 PersonalProfile/build.py --check
node PersonalProfile/test-render.cjs
node PersonalProfile/test-session.cjs
node PersonalProfile/test-verification.cjs # Node 24 and FFmpeg with ebur128
AEQ_BROWSER=1 bash Tools/check-portable.sh # Playwright with headless Chromium
node PersonalProfile/replay.cjs AEQ-Session.json # completed verification
```

The tests compare the embedded WebAssembly bytes, simulate 300 sessions and exercise the packaged controls and exports with a mock audio transport. On macOS, `bash Tests/paste.sh` checks the native paste path with an isolated pasteboard.
