# Setup and controls

Start with **Flat**. Play a familiar passage and change one control at a time. Toggle the **On** switch to compare enhanced sound against pure bypass. Open **EQ** from the top bar whenever you want to shape the interactive curve or adjust Bass, Presence, Air, Width, Space and Boost.

## Try it in a browser

Download [Blind A/B](../AEQ-Blind-AB.html) and open the HTML file locally. Choose your own music, keep the output and volume fixed, and pick a side or call a tie. Start with 18 choices and up to three preview clips. Reserve at least three other recordings before tuning for [optional verification](Blind-AB-Verification.md). Export the tuning as JSON.

Prefer to move the controls yourself? Open the [Listening Lab](../AEQ-Listening-Lab.html), choose a stereo file and loop ten seconds. Both labs run offline. Turn off other EQ while comparing.

## Build the apps

Use Xcode 16 or newer on a Mac. The native targets have no third-party package dependencies.

```sh
git clone https://github.com/ihorkatkov/aeq.git
cd aeq
bash run-mac.sh
```

**Mac · macOS 14.4+** · Play a Library track or pause to return to system sound. Use the **On** switch to toggle processing, **EQ** to open or hide the Sound & EQ panel, and **Compact** for the floating mini-player. For System, choose a physical output, start at low volume and grant system audio recording permission when prompted. Stop processing before switching to another audio processor. Local builds use ad hoc signing by default.


**iPhone · iOS 17+** · Open `AEQ.xcodeproj`, select **AEQPocket** and run on an iPhone simulator. For hardware, choose your team for both AEQPocket and AEQLive and set the project’s `AEQ_MOBILE_BUNDLE_ID` to a unique identifier. The extension adds `.live`. For a signed local archive, pass your own values to `bash Tools/archive-mobile.sh --signed "$TEAM_ID" "$BUNDLE_ID" "$BUILD_NUMBER"`.


## Native Tune by Ear

On [Mac](screenshots/blind-ab-mac.jpg), open **EQ** and choose **Tune by Ear** with processing active. On [iPhone](screenshots/blind-ab-ios.jpg), tap the **EQ** pill and choose **Tune by Ear** during active Library playback. Native tuning is separate from the web verification protocol.

Preview captures (synthetic demo library):
- **Mac** · [Cinema Stage](screenshots/b2-mac-stage.jpg) · [Compact mini-player](screenshots/b2-mac-compact.jpg) · [Albums & Library](screenshots/b2-mac-albums.jpg) · [Playlists](screenshots/b2-mac-playlists.jpg) · [Sound & EQ](screenshots/b2-mac-eq.jpg)
- **iPhone** · [Now Playing](screenshots/b2-ios-player.jpg) · [Library & Albums](screenshots/b2-ios-library.jpg) · [Playlists](screenshots/b2-ios-playlists.jpg) · [Up Next Queue](screenshots/b2-ios-queue.jpg) · [Sound & EQ](screenshots/b2-ios-eq.jpg)

## Run your own Library Server

With Python 3.9+, FFmpeg and ffprobe installed, replace the example path with a file you own. Run from the checkout root.

```sh
umask 077
mkdir -p "$HOME/.aeq-library"
key="$HOME/.aeq-library/token"
test -f "$key" || openssl rand -hex 32 > "$key"
chmod 600 "$key"
python3 Server/library.py import "$HOME/Music/Example.flac"
python3 Server/library.py serve --token-file "$key"
```

Open Library on the Mac. AEQ can discover the local server at `127.0.0.1:47832` using the private token file. On iPhone, use a trusted HTTPS endpoint and enter the token privately. Keep it out of URLs, logs and chat. The server stores a copy of each original, loudness measurements and per-profile settings. See the [server guide](AEQ-Library-Server.md) for artwork, startup at login and sync.


## Control AEQ with MCP

With the Mac app running, try `python3 Agent/aeq.py status`. For a stdio MCP client, use `python3` with the absolute path to `Agent/aeq.py` and the argument `mcp`. For Codex, run this from the checkout root.

```sh
codex mcp add aeq -- python3 "$PWD/Agent/aeq.py" mcp
```

Try asking “Read my current output, then preview a little less bass.” Each edit needs a fresh revision. Restore cancels a preview. Save system tuning in the app. Library saves require separate credentials.

Processes with access to your account’s control directory can change settings while AEQ is running. Connect only trusted clients. Stream shares system audio. Pause playback before stopping sharing, since sound may return to the speakers.

## Inside AEQ

- **[Core](../Core/PlinkDSP.c)** · One C11 engine drives both apps and the WebAssembly labs. Neutral Flat passes samples bit for bit with zero added DSP latency. Optional Space and Boost use a separate peak guard. The render path avoids allocation, locks and I/O.
- **[Mac](../Mac/Capture/PlinkCapture.m)** · A Core Audio process tap mutes the direct signal while tapped. Only the processed path plays, avoiding the comb filtering you hear when a delayed copy overlaps the original.
- **[iOS](../iOS)** · Local playback and Library use the shared engine. Stream receives audio from the Mac. It does not intercept other iPhone apps.
- **[Server](../Server/library.py)** · Python handles authenticated requests, FFmpeg analyzes imports and SQLite keeps track settings. Audio processing stays on the client.

Run `bash Tools/check-portable.sh` with a C11 compiler, Python, Node.js 24 and FFmpeg with ebur128. It runs the DSP, adapter, agent and WebAssembly checks plus the blind test suite. For the core checks alone, run `bash Tests/run.sh`.

[MIT](../LICENSE) © 2026 Ihor Katkov · [Embedded WebAssembly notices](../Lab/NOTICE.txt)
