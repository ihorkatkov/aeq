<p align="center">
  <img src="Mac/Assets.xcassets/AppIcon.appiconset/AEQ-128@2x.png" width="92" alt="Five silver bars on obsidian">
</p>

<h1 align="center">AEQ</h1>

<h3 align="center">Wider sound. Vocals stay front and center.</h3>

<p align="center">Headphone EQ for Mac and iPhone.</p>

<p align="center">
  <img src="docs/screenshots/b2-mac-stage.jpg" width="69%" alt="AEQ on Mac playing Midnight Horizon in the Liquid Glass Cinema Stage">&nbsp;&nbsp;
  <img src="docs/screenshots/b2-ios-player.jpg" width="24%" alt="AEQ Mobile playing Midnight Horizon on iPhone">
</p>

<p align="center">
  <img src="docs/screenshots/b2-mac-compact.jpg" width="68%" alt="AEQ Compact floating mini-player on Mac">
</p>

<p align="center"><a href="#quick-start"><strong>Download Blind A/B</strong></a> · <a href="docs/Interface.md#build-the-apps">Build for Mac or iPhone</a></p>

## Tune by ear

Compare two hidden settings on the same ten seconds of music. Switch mid-phrase. Make 18 choices, then preview any changes on three fresh clips. [Verify your profile](docs/Blind-AB-Verification.md) on 12 clips from different recordings.

<p align="center">
  <img src="docs/blind-ab.png" width="620" alt="Blind A/B switching between two versions of the same clip. Choose A, B or no preference.">
</p>

<p align="center"><a href="AEQ-Blind-AB.html"><strong>Blind A/B</strong></a> · Runs offline · No uploads</p>

## Keep the sound you picked

<p align="center">
  <img src="docs/screenshots/b2-mac-eq.jpg" width="69%" alt="On-demand Sound and EQ studio on Mac with interactive curve and tone faders">&nbsp;&nbsp;
  <img src="docs/screenshots/b2-ios-eq.jpg" width="24%" alt="On-demand Sound and EQ sheet on iPhone">
</p>

**Your library** · Analyze lossless FLAC or ALAC once. Sync tracks across Mac and iPhone. Save a preset for each pair of headphones.

**Spotify** · Play on your Mac. Listen there or stream the tuned sound to your iPhone.

**Live tuning** · Ask an AI assistant over MCP to “bring the vocals forward” or “tighten the sub-bass.” Listen on your Mac, then save or undo.

## One engine, three platforms

Mac, iPhone and web share the same custom C11 audio engine.

| Setting | What it does |
| :--- | :--- |
| **Flat** | With neutral controls, samples pass through bit for bit. |
| **Space** | Widens the sides without comb filtering the center. |
| **Boost** | Adds level, then limits peaks. [Four peak measurements stayed below −1 dBTP.](docs/Apple-QA.md) |

## Quick start

- **Web** · Open [Blind A/B](AEQ-Blind-AB.html) or the [lab](AEQ-Listening-Lab.html), choose **Download raw file** and open the download.
- **Mac** · Run `bash run-mac.sh` with Xcode installed.
- **iPhone** · Open `AEQ.xcodeproj` and select **AEQPocket**.

**Documentation** · [Setup & controls](docs/Interface.md) · [Library Server](docs/AEQ-Library-Server.md) · [Stream](docs/AEQ-Stream.md) · [Audio tests](docs/Apple-QA.md) · [MIT](LICENSE)
