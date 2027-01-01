# AEQ headphone EQ and C11 measurements

Measured at 48 kHz against the C source at `487c6a9` before tuning. Reproduce current results with `bash Tests/run.sh` and `uv run --no-project --with numpy --with scipy --with pyloudnorm Tests/DSP/tiers.py`. The latter compiles the production C11 file. Each run uses generated signals only.

## Boost

The table gives **25 / 50 / 100%** in that order. At 0% every RMS and LU change was zero and Flat output matched the input bit for bit with zero delay. With Boost enabled, the effect path delays 32 frames. RMS compares delay-aligned 400 ms windows at 0.5 s. LU uses the complete one-second stereo signal and pyloudnorm. The tone is 1 kHz. The synthetic stereo master combines kick, bass, vocal, pad and hi-hat with soft saturation. Both fixtures have 10 ms edge fades. The independent peak meter uses 8× polyphase reconstruction. The mandatory C suite also uses an 8× Lanczos meter and independent K weighting.

| Input | dBFS | LUFS | Old RMS Δ dB | New RMS Δ dB | Old Δ LU | New Δ LU | Old dBTP | New dBTP |
|---|---:|---:|---|---|---|---|---|---|
| tone | -20 | -20.054 | 1.2140 / 2.2789 / 4.0824 | 1.2140 / 2.2789 / 4.0824 | 1.2140 / 2.2789 / 4.0824 | 1.2140 / 2.2789 / 4.0824 | -18.7860 / -17.7211 / -15.9176 | -18.7860 / -17.7211 / -15.9176 |
| tone | -8 | -8.054 | 1.2140 / 2.2789 / 4.0824 | 1.2140 / 2.2789 / 4.0824 | 1.2140 / 2.2789 / 4.0824 | 1.2140 / 2.2789 / 4.0824 | -6.7860 / -5.7211 / -3.9176 | -6.7860 / -5.7211 / -3.9176 |
| tone | -4.44 | -4.494 | 1.2140 / 2.0563 / 2.0563 | 0.6524 / 1.2592 / 2.3585 | 1.2140 / 2.0565 / 2.0577 | 0.6652 / 1.2836 / 2.3696 | -3.2260 / -2.3837 / -2.3837 | -3.2260 / -2.1611 / -1.4939 |
| tone | -2.5 | -2.554 | 0.1163 / 0.1163 / 0.1163 | 0.2535 / 0.4997 / 0.9720 | 0.1172 / 0.1178 / 0.1186 | 0.2698 / 0.5239 / 0.9830 | -2.3837 / -2.3837 / -2.3837 | -1.2860 / -1.1676 / -1.4477 |
| tone | -1.41 | -1.464 | -0.9737 / -0.9737 / -0.9737 | 0.0505 / 0.1007 / 0.2002 | -0.9722 / -0.9717 / -0.9710 | 0.0606 / 0.1190 / 0.2113 | -2.3837 / -2.3837 / -2.3837 | -1.1675 / -1.1672 / -1.2095 |
| music | -20 | -25.441 | 1.2140 / 2.2789 / 4.0824 | 1.2140 / 2.2789 / 4.0824 | 1.2181 / 2.2830 / 4.0865 | 1.2181 / 2.2830 / 4.0865 | -18.8109 / -17.7460 / -15.9424 | -18.8109 / -17.7460 / -15.9424 |
| music | -8 | -13.441 | 1.2140 / 2.2789 / 4.0824 | 1.2140 / 2.2789 / 4.0824 | 1.2181 / 2.2830 / 4.0865 | 1.2181 / 2.2830 / 4.0865 | -6.8109 / -5.7460 / -3.9424 | -6.8109 / -5.7460 / -3.9424 |
| music | -4.44 | -9.881 | 1.2140 / 2.2768 / 3.0369 | 1.2124 / 2.2761 / 3.6712 | 1.2181 / 2.2525 / 3.1295 | 1.2114 / 2.2712 / 3.6924 | -3.2509 / -2.3834 / -2.3800 | -3.2509 / -2.1860 / -1.5725 |
| music | -2.5 | -7.941 | 0.8280 / 1.1195 / 1.3367 | 1.0229 / 1.8939 / 2.8796 | 0.8523 / 1.2183 / 1.4551 | 1.0364 / 1.9164 / 2.9483 | -2.3833 / -2.3800 / -2.3800 | -1.3325 / -1.1694 / -1.3219 |
| music | -1.41 | -6.851 | 0.0331 / 0.1768 / 0.3244 | 0.7093 / 1.3058 / 2.0975 | 0.1330 / 0.2900 / 0.4522 | 0.7336 / 1.3637 / 2.2083 | -2.3800 / -2.3800 / -2.3800 | -1.1693 / -1.1678 / -1.1623 |
| music | -1 | -6.441 | -0.3188 / -0.1906 / -0.0611 | 0.5789 / 1.0739 / 1.7726 | -0.2086 / -0.0745 / 0.0715 | 0.6057 / 1.1336 / 1.8798 | -2.3800 / -2.3800 / -2.3800 | -1.1679 / -1.1667 / -1.1620 |

Hot 60 Hz at 0 dBFS with Bass +4 dB produced −2.3837 / −1.1697 / −1.1697 / −1.1866 dBTP at 0 / 25 / 50 / 100% Boost across all five presets. Zero Boost measured −0.2422 dBTP before extending the guard to EQ alone. THD at zero Boost now measures −58.54 dB with the NumPy fixture and −57.52 dB with the C Float32 fixture. Changing Boost through all four settings and back with Bass +4 held measured −1.1698 dBTP. At 25 / 50 / 100%, THD over harmonics 2–10 improved from −39.31 / −36.72 / −33.37 dB to −57.39 dB at all three settings. Full Boost cycle-peak ripple was 0.001068 dB in the second half. On the steady 1 kHz sweeps THD stayed below −106 dB. On a separate dynamic mix the 0 / 25 / 50 / 100% readings were −19.3402 / −18.1266 / −17.0617 / −15.2581 LUFS, −20.6538 / −19.4404 / −18.3755 / −16.5719 dB RMS, 13.119 ±0.001 dB crest.

The 997 Hz, 0.85-amplitude hot tone gained 0.00008 / 0.00204 / 0.00817 / 0.01838 dB at 1 / 5 / 10 / 15%. Do not infer audibility from these small changes. A full-scale sine already above the wet ceiling must lose peak level. Dry Flat retains its original sample guard. A recording cut mid-cycle before flushing lookahead can create a reconstruction overshoot at the cut. For example, abruptly truncating the 1 kHz −1.41 dBFS tone after 48,000 output frames gave −0.69 dBTP, versus −1.21 dBTP in the steady section. Flush the tail when measuring offline.

C cold starts with a hot sine, a quarter-rate intersample signal and 0 dBFS bass +4 passed at 8, 44.1, 48, 96, 192 and 384 kHz. The 44.1 kHz readings were −1.209 / −2.270 / −1.201 dBTP. Hot asymmetric stereo with Width 1.5, Crossfeed 45%, Bass +4 and Space/Boost 50% measured −1.120 / −1.150 / −1.353 / −1.096 / −1.134 dBTP across Flat, Clarity, Deep, AirPods and Sony. These are fixture results. Physical listening, perceived pumping, device routing and arbitrary program material remain unverified.

## Timing after the EQ guard change

Active filters, non-neutral width and crossfeed now use the same 32-frame lookahead as Space and Boost, through both configuration APIs. This adds 0.726 ms at 44.1 kHz, 0.667 ms at 48 kHz or 0.333 ms at 96 kHz to previously undelayed processed paths. Combining controls still costs one delay. Neutral Flat, explicit bypass and trim-only reference remain immediate. The existing 25 ms transition slews the delay. The offline blind renderer compensates the delay before comparisons. Finite stream hosts need to supply the silent drain for EQ-only processing too.

## Input EOF and cuts after rendering

At 48 kHz with a one-second 1 kHz sine at −1.41 dBFS, an external cut after 48,000 output frames discards the queued audio. The reconstructed peak at Boost 0 / 25 / 50 / 100% measured −1.4100 / −0.8413 / −0.7910 / −0.6914 dBTP. Processing a separate 32-frame silent block and keeping its output gave −1.4100 / −1.1673 / −1.1678 / −1.2095 dBTP. Extending to 128 silence frames gave identical results. Room and filter tails may require more time. The DSP has no EOF signal. PersonalProfile supplies the delay frames. FileTransport at `4799fea` marks its final decoded buffer drained without feeding those frames through the DSP, so that host can reproduce the cut. This change only addresses peaks inside the shared DSP.

At `4799fea`, some high frequencies also exceeded the threshold **with** silence processed after EOF. The additional 48-tap detector engages on steep edges and uses the existing 32-frame delay. Linked attenuation remains active while the delay changes. The independent Python checks cover 17 frequencies from 60 Hz to 23.75 kHz at 24 initial phases with 8× polyphase and Lanczos reconstruction. Worst dBTP at full Boost for onset / sustained / EOF went from +1.5051 / +1.0529 / +1.0998 to −1.3029 / −1.2027 / −1.1000. Across 11 frequencies and 8 phases the five transition maxima went from +0.8528 / −1.1540 / −1.2791 / −1.4681 / −1.3192 to −1.1577 / −1.1975 / −1.3595 / −1.6465 / −1.3192. The sequence was dry → Boost 100% → Boost 25% → both 100% → Space 100% → dry. The tables above were unchanged at reported precision. These checks cover measured inputs only.

## Space

Levels are 0 / 25 / 50 / 100%. The before → after figures are Side/Mid RMS in dB.

| Signal | Baseline | Updated |
|---|---|---|
| White | 0 / 0.344 / 0.682 / 1.335 | 0 / 0.952 / 1.858 / 3.546 |
| Pink | −0.329 / −0.695 / −0.881 / −0.654 | −0.329 / −0.087 / 0.295 / 1.557 |
| Dynamic mix | −15.752 / −15.403 / −15.047 / −14.335 | −15.752 / −14.796 / −13.877 / −12.158 |

Mono, antiphase, left and right impulses showed worst local dips of 0 / 0.304 / 0.610 / 1.233 dB under both 40 Hz shoulders. The baseline had the same worst dips over 100 Hz–12 kHz. The new scan spans 41 Hz–20 kHz. Mid moved from 0 / −0.087 / −0.175 / −0.355 to 0 / −0.175 / −0.351 / −0.709 dB. Late response after 500 ms stayed under 1e−6 for a 0.1 impulse. Optimized Space + Boost CPU time was 1.116 → 1.659 ms per audio second, best of five on this machine.

## Crossfeed

The original 0.44 attenuated Side. For a hard pan, the LF ratio was 0.22/0.78. The new pole compensates the direct channel to target bleed/direct of 0.55 times the control at DC. Phase delay varies with frequency. Both directions were sample-symmetric, with unity mono sum. At 60 Hz the baseline 25 / 50 / 100% ratios were −24.74 / −18.20 / −11.04 dB. New ratios are −17.27 / −11.25 / −5.22 dB. Phase delays changed from 229.09 / 243.17 / 277.21 µs to 226.81 µs at each setting. At 0% bleed is zero and relative phase undefined.

| Hz | Full bleed/direct dB | Phase ° | Phase delay µs |
|---:|---:|---:|---:|
| 60 | -5.22 | -4.9 | 226.81 |
| 125 | -5.33 | -10.12 | 225 |
| 250 | -5.71 | -19.66 | 218.39 |
| 500 | -6.98 | -35.55 | 197.49 |
| 700 | -8.21 | -45.02 | 178.65 |
| 1000 | -10.03 | -55.05 | 152.91 |
| 2000 | -14.86 | -70.81 | 98.35 |
| 4000 | -20.66 | -80.3 | 55.76 |
| 8000 | -27.23 | -85.46 | 29.67 |
| 16000 | -36.75 | -88.48 | 15.36 |

## Verification and review

Zig 0.14.1 regenerated both approved HTML files via `python3 Tools/build_lab.py` and `python3 PersonalProfile/build.py`. The portable suite compared 73,728 samples with a maximum absolute native/WASM difference of 3.64e−12. The C suite checks all five preset responses, including extremes, mono, hard pans, width scaling and switching. The secondary Python fixture deliberately repeats the stem definitions so its independent meters and control sweeps can run against the older C implementation.

Both Athena reviews returned change requests and parent status `needs_attention`. The first parent could not resume its saved context. Each of the 14 child IDs was checked using `pantheon run result` and reported `completed` and `success=true`. No post-fix approval is implied. Athena reported that some readers consulted extra context outside the requested files. No reviewer edits were requested.

| Review | Cycle 1 | Cycle 2 |
|---|---|---|
| Athena | run-myd5b375-au7zjm | run-myd5egkg-17rupx |
| Code review and STRUCTURE_SCAN | run-myd5c7qx-jo6lhk | run-myd5fekz-9q1f4q |
| Security | run-myd5c9j8-0vd1cf | run-myd5fglm-mak1nb |
| Simplifier | run-myd5cb8u-9g8fcg | run-myd5fihe-fp2g1l |
| Silent failure | run-myd5ccyv-l9p3wl | run-myd5fkc5-4ga80f |
| Test coverage | run-myd5cems-yvsvqo | run-myd5fm80-r56f6e |
| Type design | run-myd5cgig-wzxpvx | run-myd5fo1h-qfj6yr |
| Comments | run-myd5ci7e-i2icqu | run-myd5fpux-1qxa11 |

Changes following review cover lost replies, stale creation after reset, hot Boost toggles, low settings, minimum lift, detector state cleanup, width scaling, intermediate combinations, cold starts, multirate intersample peaks, bass THD and ripple. The API contract explicitly allows unconditional HTTP edits. The agent requires the latest revision. This resolves the disagreement over making the HTTP field mandatory. A client recreating a deleted profile should read its revision from the 404 response before a conditional write.

Final checks passed with `python3 PersonalProfile/build.py --check`, `bash Tools/check-portable.sh`, `bash Tests/run.sh` (normal, C DSP AddressSanitizer + UndefinedBehaviorSanitizer, and ThreadSanitizer), the independent Python measurements, `bash Tests/library`, `python3 -B Tests/playlists.py` and `python3 Tests/bridge.py` against an isolated Debug build. The bridge used the offscreen QA harness for System and Library CLI/MCP. The portable runner skipped optional headless browser audio. Tests used temporary stores. No production service or physical output was exercised.
