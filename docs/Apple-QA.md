# Audio checks

The [portable suite](../Tools/check-portable.sh) runs without playing audio. From the repository root, run `bash Tools/check-portable.sh` with a C11 compiler, Python 3, Node.js 24 and FFmpeg with ebur128. See the [blind verification report](Blind-AB-Verification-Report.md) for stereo loudness, true peaks and the independent replay checks. The figures below come from a local run on the release preview.

| Check | Result | Scope |
| --- | --- | --- |
| [Flat](../Tests/DSP/test_dsp.c) | Bit-identical bypass | Neutral controls, effects off. No added DSP latency. |
| [Space](../Core/Effects.inc) | Mid response held at −0.355 dB at full Space in the sweep | The room signal is added to Side. The bypass transition moves one read position instead of summing two delayed signals. |
| [Boost](../Tests/DSP/effects.c) | All four readings below −1 dBTP | Sine and pink noise, Space off and on. Highest measured peak was −1.813 dBTP. |
| [Native and web](../Tests/Lab/test.cjs) | Maximum absolute difference 0 over 73,728 samples | Native C and the packaged WebAssembly renderer on generated signals. |

The same C11 source builds into Mac and iPhone. The native comparison measures samples at the renderer. It does not certify end-to-end equivalence across devices, system mixers, wireless codecs or streaming. Space and Boost use an oversampled peak guard. The baseline uses a sample peak guard. These checks do not guarantee a ceiling on arbitrary material or a safe listening volume.

## Apple builds

With Xcode and the iOS simulator SDK installed, build the AEQ and AEQPocket schemes. For local unsigned builds without launching either app, run the following from the repository root.

```sh
xcodebuild -project AEQ.xcodeproj -scheme AEQ -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project AEQ.xcodeproj -scheme AEQPocket -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```

For a listening check, start quietly with Flat and other EQ disabled. Toggle On and Off on the same passage. Check Stop, output changes and normal playback after quitting. Test each real route separately. A simulator build cannot verify these.
