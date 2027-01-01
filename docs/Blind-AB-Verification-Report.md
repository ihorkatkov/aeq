# Blind A/B verification · 31 December 2026

## Measured

Measured the baseline before the verification changes. Node 24.19.0, Apple Clang 21.0.0, Python 3.14.5, FFmpeg 8.1, Xcode 27.3, macOS arm64. Synthetic stereo only, no physical playback.

| Appendix, 48 kHz | A / B trim dB | RMS B−A dB | Residual dB | Equivalent |
|---|---|---|---|---|
| 997 Hz steady Boost | 0 / −4.082399652612954 | 1.1780515012801871e−7 | −149.65233594545066 | yes |
| Loud middle second | −0.9092983362605518 / 0 | 2.081108354777757e−9 | −24.06968748483117 | no |
| Space | −0.33963899673021836 / 0 | 7.949298463959188e−10 | −24.6391336824896 | no |

C Clarity self-null was −∞ dB. RMS-matched Original left −17.382 dB. Residual means 20 log10(RMS(A−B)/RMS(A)), with no fitted lag or EQ.

**Dynamics.** Half-second windows starting at 0.25 and 1.25 s. Entries are RMS / sample peak in dBFS / crest in dB. Guard loss is inferred against 1.6× input. The public API has no gain-reduction meter.

| Section | Input and raw Flat | Raw Boost | Matched Flat | Matched Boost | Guard loss |
|---|---|---|---|---|---|
| Quiet | −29.031 / −26.021 / 3.010 | −24.949 / −21.938 / 3.010 | −29.940 / −26.930 / 3.010 | −24.949 / −21.938 / 3.010 | ≈0 dB |
| Loud | −4.422 / −1.412 / 3.010 | −5.393 / −2.384 / 3.009 | −5.331 / −2.321 / 3.010 | −5.393 / −2.384 / 3.009 | 5.054 dB |

**Space.** At 997 Hz, Width 115%, Crossfeed 20%, Space 100%, Mid/Side RMS dBFS before → after identical fades and processing. Mid is (L+R)/2, Side is (L−R)/2.

| Input | Mid | Side |
|---|---|---|
| L | −35.070 → −35.424 | −35.070 → −32.993 |
| R | −35.070 → −35.424 | −35.070 → −32.480 |
| Mono | −29.049 → −29.404 | −∞ → −54.032 |
| Anti-phase | −∞ → −∞ | −29.049 → −26.716 |

Mono fold-down retained Mid within 0.01 dB after removing the known 0.96 multiplier (−0.355 dB). Space generated Side from mono. Mid leakage on anti-phase or a larger corrected Mid error would refute this observation. This is a single-frequency check.

**Verification.** 12 stereo buffer pairs independently checked across four synthetic recordings. FFmpeg ebur128=peak=true reported maximum difference 0.0 LU at 0.1 LU display resolution, maximum −11.8 dBTP. Separate high-level input measured −0.087 dBTP locally. Level correction −0.02353 / 0 dB plus shared −1.50269 dB gave FFmpeg −2.5 / −2.5 LUFS and −1.6 / −1.5 dBTP. Limits apply after fades and matching. The standalone page uses a local 4× peak estimate and gated stereo BS.1770. FFmpeg independently checks test buffers, not arbitrary future uploads.

**Mac.** Disposable stereo noise, one second at 48 kHz. Actual Stream.next output before the mixer versus fresh C processing, same decoded input. Both processed Clarity and the full adjusted candidate nulled exactly at 0 dB Library Gain. Deep restored −3 dB, then returning to Clarity restored 0 dB. The fixture never connects the player.

## Simulated

Appendix seed 20261231 produced 19,835 changes and 10,002 accepted out of 20,000 binary sessions (conditional 0.5042601462062012). No audio or equivalence gate in that simulation. Exact fair-guess tails were 0.5 for 2/3, 0.072998046875 for 9/12, 0.019287109375 for 10/12 and 0.0384063720703125 for 12/16. These are model probabilities. They provide no listener confidence score.

| Fault injected in isolation | Detection and falsifier |
|---|---|
| 1. Force A on identical renders | Stored raw A, equivalent, tie. Any counted win fails. |
| 2. Remove steady Boost matching | −4.437 dB fails the −80 dB null, restored matching passes. A matched step at or below −80 dB would contradict the dynamic difference. |
| 3. Substitute Original or shift a stereo frame | Mac Clarity residual −17.223 or +2.692 dB respectively. Either passing −80 dB, or a self-null failing it, breaks the control. |
| 4. Add 1 dB to B after matching | FFmpeg measured −1.5 LUFS and −0.5 dBTP on B. Difference 1.0 LU fails 0.2 LU. Restored −3 dB Library Gain left −10.691 dB residual, corrected gain nulled. Any accepted over-limit pair fails. |
| 5. Change vote patterns | Exactly 79/4096 passed. 9/12, 12 ties, 12 equivalents and 11/11 did not. Any different result fails. |
| 6. Swap sides and answers, remove route, repeat decoded PCM | All 4096 decisions invariant. Unknown output saved nothing. Duplicate rejected. Any changed decision, overwritten route or recycled recording fails. |
| 7. Paste legacy and new exports | Private pasteboard, six and eight keys. Misspelled, partial and out-of-range fields rejected. Preview left base intact. Save, Undo Save, Restore and route recall returned the original, wireless unchanged. Any other readback fails. |

**Packaged browser QA.** Chromium headless shell 161.0.8219.4, real Web Audio, muted output, synthetic stereo WAV, 360 px viewport. Four scripted cases per final run covered unchanged base, cancelled verification, 12 ties and 12 candidate picks. The latter two exported logs independently replayed to the same decisions, each with a simulated device interruption and manual reconfirmation. Saved Boost stayed at 35% in the tie case. Checked mid-loop A/B, keyboard, pause position, attenuation, premature vote, route reset, invalid imports, duplicate passages, restart, export, manual Boost, comfort playback and rollback. Any premature vote, mismatched log, horizontal overflow or persistent comfort gain fails. Earlier attempts exposed hidden input and test-output path errors. The final run used the repository root.

## Listener-confirmed

Zero human attempts. No preference, audibility, comfort or repeatability claim.

## Unverified

Aventho hardware and actual route changes, ear SPL, iOS playback, Spotify, Boom 3D and ABX were not measured. Browser events can miss a jack swap. Exact PCM matching cannot recognize every edited recording. Digital nulls, matching and headless tests do not establish subjective quality.

## First listen

Turn off other effects. Confirm wired Aventho at low volume, paste the complete base and reserve other music before tuning. Do 18 choices, preview any change, then optionally verify once. Download the session. Try Quiet, Build and Peak low. Keep current or paste the candidate on the same Mac output with processing on, Original off and Library Gain 0 dB. Save only by choice. Restore a draft. In System, Undo save then Restore recovers a replaced profile. First saves and Library track saves have no Undo save. Copy old values and gain before saving, then re-enter and save them to revert. See [manual Boom and ABX protocol](Blind-AB-Verification.md).

## Reproduction and review

Run from the root with Node 24, FFmpeg and Xcode. The last two lines need Playwright with headless Chromium and a completed verification log respectively.

```sh
python3 PersonalProfile/build.py
python3 PersonalProfile/build.py --check
bash Tools/check-portable.sh
bash Tools/check-apple.sh
bash Tests/paste.sh
node PersonalProfile/test-browser.cjs
node PersonalProfile/replay.cjs AEQ-Session.json
```

All five required gates passed. Portable includes the mock transport, 300 seeded sessions, all binary patterns and independent FFmpeg checks. Apple builds covered macOS Debug and Release plus generic iOS device and Simulator targets. No visible app, simulator, system capture or headphone playback. Native Paste used a private board and disposable route memory. The eight-field fixture carried 35% manual Boost. The −3 dB pre-mixer buffer nulled against independently decoded and scaled stereo PCM. A 12 kHz phase-offset control measured sample amplitude 0.792 but +0.985 dBTP before trim, −1.5 dBTP after (FFmpeg). A disposable +1 dB renderer mutation triggered the production guard.
