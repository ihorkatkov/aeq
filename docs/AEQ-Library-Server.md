# AEQ Library & Sync Server

System and Stream relay Mac playback, including Spotify. Owned Library is independent of capture. It stores copies of music you own, analyzes each file on import and plays the original through the same local file transport and C11 engine on Mac and iPhone. Use trusted, unprotected mono or stereo files at 8–192 kHz. Apple decoding support depends on the container and codec.

## Run locally

Use Python 3.9+ and FFmpeg with ffprobe, ebur128, true peak, acrossover and astats. From the repository root on macOS, install prerequisites with `brew install python ffmpeg` if needed.

```sh
umask 077
mkdir -p "$HOME/.aeq-library"
# Generate once. Keep this file private and outside the repository.
test -f "$HOME/.aeq-library/token" || openssl rand -hex 32 > "$HOME/.aeq-library/token"
python3 Server/library.py import "$HOME/Music/Owned/Example.flac"
chmod 600 "$HOME/.aeq-library/token"
bash Server/install-agent.sh
```

The installer registers `~/Library/LaunchAgents/local.aeq-library.plist` for the current Mac login. Stop any previous manual server first. The agent starts at login, restarts on exit, and uses the absolute Python and checkout paths. Rerun the installer if either moves. Check with `launchctl print gui/$(id -u)/local.aeq-library`. To remove it, run `launchctl bootout gui/$(id -u)/local.aeq-library` and delete the plist. For a foreground session use `python3 Server/library.py serve --token-file "$HOME/.aeq-library/token"`. The file must be a regular file owned by you with mode 0600. Restart the service after rotating it. Launch errors go to the private 0600 file `~/.aeq-library/server.stderr.log`.

For new imports, AEQ checks the embedded picture first and then looks beside the original for cover.jpg, cover.png, folder.jpg, folder.png or front.jpg, ignoring case. The server converts the result to JPEG with an 800-pixel maximum edge. To refresh existing entries, run the following command. Omit the optional album arguments to use only embedded pictures. Each repeated --album pair overrides embedded art for every track with that exact album title. Check for duplicate album titles before using it. A ZIP must contain a supported cover filename.

```sh
python3 Server/library.py backfill-artwork --album "Exact album title" "/path/to/cover.jpg"
```

The command leaves unmatched tracks without embedded art unchanged and preserves audio, analysis and saved tuning. Reconnect the library to clear cached thumbnails. Select a track and expand Sound & EQ to edit it. Previous and Next follow the catalog order. Save or discard edits before switching tracks.

Pass multiple file paths to import WAV, FLAC, MP3 or M4A (AAC or ALAC). The importer copies bytes under their SHA-256, skips duplicates and stores tags, optional JPEG artwork, codec, duration, analysis and five preset rows in SQLite. Import is a local CLI operation. No network file upload, watching or filesystem browsing is enabled. The server defaults to 127.0.0.1 port 47832. Use `--root PATH` before the command to relocate the store. A second shell can import during playback. Imports serialize writers during analysis, so retry a busy save only after reloading the current revision.

Mac and iPhone open in **Library**. On iPhone, browsing another tab leaves playback alone. On Mac, use **Add tracks** with the default loopback server to import files or folders using the bundled Python script. Install Python and FFmpeg first. The queue refreshes automatically. For a remote server, run the importer on that host. Enter a loopback or HTTPS origin and the library bearer token. **Remember in Keychain** is on by default and stores both fields after a successful connection. **Disconnect** ends the session. **Forget** deletes the saved login. On launch, AEQ preloads the catalog without switching playback. A saved custom server takes priority. For the default loopback server, or when Keychain cannot supply credentials, AEQ reads the local token file. Forget removes the Keychain item only. On Mac, Disconnect pauses automatic reconnect until relaunch. You can reconnect manually in Library settings. Move the token file to disable local detection. Automatic loopback login requires this server version. The unauthenticated challenge returns 401 plus a proof of token possession for a random nonce. After updating the server run `bash Server/install-agent.sh`. Verify with `.build/DerivedData/Build/Products/Release/AEQ.app/Contents/MacOS/AEQ --check-local-library` to check the file, catalog and first cover without opening Studio. Stream pairing uses a separate secret.

Choose a track in the inline Mac catalog to start playback and stop system capture and sharing. Pause resumes system enhancement when enabled. Sharing remains off. Mac reads authenticated HTTP byte ranges on demand, including after a seek. It does not verify the full file hash before playback. Use a trusted server. The gear menu has track gain and Reload track settings. Save to library updates only the selected track and profile. A revision conflict preserves the draft. Restore discards it and Reload fetches the latest revision. Space and Boost are opt-in. Boost can substantially increase loudness.

On iPhone use the Library tab with a trusted HTTPS origin through a private reverse proxy or tunnel. Loopback refers to the phone. Remember in Keychain defaults on and stores both fields after a successful connection. The AfterFirstUnlock class permits transfer via encrypted backups. After the first unlock, AEQ can restore the saved login on launch, on returning to Library, on foregrounding and when connectivity returns. Disconnect pauses restoration until reentry. Forget deletes the saved login. Choosing headphones in the track editor remembers the profile for that output. It does not replace saved Stream tuning. The phone downloads and verifies the whole original, seeks locally and checks for updates every three seconds while paused with a clean draft. The OS may evict cached audio.

## Measurements and profiles

FFmpeg measures integrated EBU R128 LUFS, LRA in LU, true peak in dBTP and sample peak minus RMS in dB. Band RMS in dBFS uses fourth-order crossovers at 60, 250, 2000 and 8000 Hz after resampling to 48 kHz. The five bands are subBass, bass, lowMid, presence and air. Negative infinity is floored at −120 dB. The normalization target is −16 LUFS, attenuation only, capped at 24 dB with a −1 dBTP headroom goal. This is a conservative input estimate. Processed peaks depend on EQ and effects.

The baseline adds bounded spectral adjustments up to ±1.5 dB relative to the existing Reference curves. These are listening starting points. Flat has neutral EQ. The Apple client applies the actual headphone curve, DSP crossfade and a separate gain ramp. The profile IDs are flat, clarity and deep (Aventho), airpods (AirPods Pro), and sony (WH/WX family). Select the nearest reference manually for an unidentified headset. Overrides keep the original baseline and analysis intact. Revision zero means no override. Each preset retains a monotonic revision and UTC update time even after its override is cleared.

## CLI and MCP

Supply AEQ_LIBRARY_TOKEN privately to the client process. AEQ_LIBRARY_URL defaults to http://127.0.0.1:47832 and accepts HTTPS origins. Use secret injection for a remote MCP host. Never put tokens in URLs, prompts, command arguments or logs.

```sh
python3 Agent/aeq.py library_list --q "Example"
python3 Agent/aeq.py library_track --id "$TRACK_ID"
python3 Agent/aeq.py library_save --id "$TRACK_ID" --preset sony --revision 0 --space 0.12
python3 Agent/aeq.py mcp
```

Use the actual ID from the list and revision from the profile read. The stdio tools aeq_library_list, aeq_library_track and aeq_library_save appear when the token is configured. The existing local control mailbox remains separate. Only save on explicit request. Treat imported metadata as untrusted text.

All requests require an Authorization header with a Bearer token. GET /tracks?q= searches title, artist and album. GET /tracks/{sha256} includes tags, analysis and all presets. GET or HEAD /tracks/{sha256}/audio supports one bytes range, including open ends and suffixes, with 206 or 416. GET /tracks/{sha256}/artwork returns JPEG when present. PATCH /tracks/{sha256}/presets/{profile} takes a JSON object with integer revision and one or more absolute values. Bass, presence and air use −6…6 dB, gain −24…0 dB, width 0.5…1.5 and crossfeed, space and boost 0…1. Keys are lowercase. A stale write returns 409. Fetch again and reconcile manually.

## Linux boxd VM

On a private Debian or Ubuntu VM install python3 and ffmpeg. Copy Server to /opt/aeq/Server as root. As root run the following once.

```sh
useradd --system --user-group --home-dir /var/lib/aeq-library --shell /usr/sbin/nologin aeq
install -d -o aeq -g aeq -m 700 /var/lib/aeq-library
umask 077
printf 'AEQ_LIBRARY_TOKEN=%s\n' "$(openssl rand -hex 32)" > /etc/aeq-library.env
install -m 644 /opt/aeq/Server/aeq-library.service /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now aeq-library
sudo -u aeq python3 -I /opt/aeq/Server/library.py --root /var/lib/aeq-library import /srv/music/Example.flac
```

For migration, stop writers and the source server first. Copy library.sqlite and hash-named media together to the empty state directory, owned by aeq, before starting the service. Back up the entire stopped store. Keep secrets separate. Rotate the token by replacing the private environment file, restarting the unit and reconnecting clients.

Keep the listener on loopback behind an authenticated private HTTPS proxy that forwards Authorization and Range, disables header logging and caching, and enforces connection and request limits. The Python service is intended for a private single-user network. An explicit `serve --host ADDRESS` exposes plaintext HTTP and should only be used on a protected transport. Never publish that port directly.

Run `python3 Tests/library.py` from the checkout for synthetic loopback tests on Linux or macOS. On Mac this also compiles and exercises two instances of the shared Apple client with the Xcode toolchain.

## Playlists v1

Startup adds the two playlist tables, index and deletion trigger transactionally to the existing SQLite file. Repeated initialization preserves tracks, presets and playlists. Use SQLite 3.25+ for window functions and enable foreign keys on every connection. Deleting a library track removes every occurrence, compacts positions and increments each affected playlist revision once per deleted track. Deleting a playlist leaves the music intact.

GET `/v1/tracks` is an alias of `/tracks` with the same array response and optional `q` search. Track listings, track detail and full playlist entries include `albumArtist`, `discNumber` and `trackNumber` when tagged.

Use the existing Bearer header and origin policy (no browser CORS grant). Send JSON objects up to 1 MiB. Treat names and media metadata as untrusted text.

* GET `/v1/playlists` returns 200 with `{"playlists":[...]}` sorted by updatedAt descending, then name and id ascending. Each summary contains `id` (UUID string), `name`, `revision` (integer starting at 1), `trackCount`, `totalDuration` (seconds including repeats), `artworkTrackIds` (first four distinct IDs with art in playback order), `trackIds` (ordered, duplicates allowed), `createdAt` and `updatedAt` (UTC ISO 8601). Load covers via GET `/tracks/<trackId>/artwork`.
* POST `/v1/playlists` accepts `name` (1–120 characters after trimming) and optional `trackIds` (existing lowercase SHA-256 IDs, default empty). Returns 201 with the full object.
* GET `/v1/playlists/<id>` returns 200 with the full object, which adds ordered `tracks`. Each occurrence contains `id,title,artist,album,ext,duration,artwork,position,addedAt`. Artwork is boolean, position is zero-based and addedAt is UTC ISO 8601.
* PATCH the same path with `name`, `trackIds` (complete replacement, [] clears), or a combination of `removePositions`, `removeTrackIds`, `addTrackIds`. Rename can accompany either edit mode. Incremental edits remove the union of original positions and all occurrences of specified member IDs, then append in order. Retained entries preserve addedAt. Replacement resets addedAt. Each successful PATCH increments revision once and returns 200 with the full object.
* DELETE the same path returns 200 with `{"id":"…","deleted":true}`. PATCH and DELETE accept optional `expectedRevision` in the JSON body. Send it for edits, especially positional removal. A mismatch returns 409 with `{"error":"reload before editing","current":{...}}` including full current state. Reload and confirm changes before resubmission. Invalid data, unknown tracks and out-of-range positions return 400, invalid authentication 401 and missing playlists 404.

CLI and MCP require expectedRevision for add, remove, rename and delete. After an unconfirmed change, reload the list and check the result before taking further action. CLI commands use the same AEQ_LIBRARY_TOKEN and AEQ_LIBRARY_URL as library_list. MCP adds the `aeq_` prefix and uses the same argument names without dashes, with arrays for trackIds and positions. For example, with ID and TRACK set to existing identifiers and REV to the latest revision, each edit below is an independent example.

```sh
python3 Agent/aeq.py playlist_list
python3 Agent/aeq.py playlist_create --name Mix --trackIds "$TRACK" "$TRACK"
python3 Agent/aeq.py playlist_add --id "$ID" --trackIds "$TRACK" --expectedRevision "$REV"
python3 Agent/aeq.py playlist_remove --id "$ID" --positions 0 --expectedRevision "$REV"
python3 Agent/aeq.py playlist_rename --id "$ID" --name Evening --expectedRevision "$REV"
python3 Agent/aeq.py playlist_delete --id "$ID" --expectedRevision "$REV"
```

Run `bash Tests/library` for the library and playlist suites, or `python3 Tests/playlists.py` for playlists alone.

## Headphone defaults and track edits

The library stores headphone adjustments separately from each track’s existing presets. Editing either leaves the other unchanged. Resolve Aventho Clarity and Deep as `aventho` and `aventho-deep` on headphone routes and as `clarity` and `deep` on track routes. Both use `flat`, `airpods` and `sony`. The library returns the two sets independently. It does not sum or normalize them.

All headphone requests require the same Bearer token as tracks. Startup migrates SQLite versions 0 and 1 to 2 in a transaction. The new tables hold saved values and the last revision of each reset profile. Existing tracks, presets and playlists stay intact.

* GET `/v1/headphone-profiles` returns `{"profiles":{}}` for an empty library. Each saved entry is keyed by headphone ID.
* GET `/v1/headphone-profiles/{headphone}` returns the profile directly or 404 for an unknown or unsaved ID.
* PUT and PATCH on the individual route take one or more absolute numeric adjustments. Both preserve omitted fields, with width 1 and all other adjustments 0 on creation. Bass, presence and air accept −6…6 dB, gain −24…0 dB, width 0.5…1.5, crossfeed, space and boost 0…1. Invalid fields and values return 400. Success returns 200 with the saved object, for example
  `{"headphone":"aventho","bass":1.5,"presence":0,"air":0,"width":1,"crossfeed":0.45,"space":0,"boost":0,"gain":-2,"revision":1,"updatedAt":"2027-01-01T10:00:00+00:00"}`.
* DELETE removes the saved entry so the client can use the factory setting. Success returns 200 with `{"headphone":"aventho","deleted":true}`. Repeating an unconditional reset is safe. A later save continues the revision sequence so earlier edits cannot overwrite a recreated profile.
* Send `expectedRevision` in the JSON body on writes, including DELETE. HTTP accepts omission for unconditional changes. A known unsaved ID returns its current revision in the 404 body. Use 0 only for the initial save. Each deletion of a saved profile advances the revision. The agent reports an unsaved profile as `saved: false` with that revision. A mismatch returns 409 and `{"current":...}` with the current profile or null. Refresh and reconcile before trying again. A timeout can occur after commit.

CLI and MCP require the revision for changes. Only save or reset on explicit request. Obtain separate consent before increasing Boost. MCP names are `aeq_headphone_get`, `aeq_headphone_set` and `aeq_headphone_reset`. Omit the headphone on get to list all saved entries. These examples assume a new profile and then revision 1.

```sh
python3 Agent/aeq.py headphone_get
python3 Agent/aeq.py headphone_set --headphone aventho --expectedRevision 0 --crossfeed .45
python3 Agent/aeq.py headphone_get --headphone aventho
python3 Agent/aeq.py headphone_reset --headphone aventho --expectedRevision 1
```

For a single track, PATCH its preset with the current `revision` and the eight values from its `baseline` to restore the baseline sound. This remains a versioned track override.

## Single track profile

Use the same Bearer token on GET and PATCH `/v1/tracks/{sha256}/profile`. The ID is the lowercase 64-digit track hash. Both methods select `flat` by default. Set `?headphone=aventho-deep` to choose another headset. PATCH may instead take `headphone` in its JSON body. Supplying both selectors or an unknown, empty or repeated selector returns 400. Headphone IDs are `flat`, `aventho`, `aventho-deep`, `airpods` and `sony`. The two Aventho IDs map to track presets `clarity` and `deep`.

Both methods return 200 with direct profile fields. PATCH also includes the full updated track. A GET example is
`{"trackId":"…","active":true,"overridden":true,"headphone":"aventho-deep","bass":4,"presence":0,"air":0,"width":1,"crossfeed":0,"space":0,"boost":0,"gain":-2,"revision":1,"updatedAt":"2027-01-01T10:00:00+00:00"}`.
Before the first override, revision is 0 and updatedAt may be null. These are the track’s own adjustments, independent of the headphone default.

PATCH requires the last track preset revision as `revision` or `expectedRevision` (exactly one nonnegative integer) and at least one absolute adjustment within the bounds above. For example, `{"headphone":"aventho-deep","revision":0,"bass":4,"gain":-2}` preserves the other six values. Each successful write increments the shared track preset revision once. GET `/tracks/{sha256}` and PATCH `/tracks/{sha256}/presets/{profile}` continue to use their existing envelopes and see these edits immediately.

Invalid data returns 400, invalid authentication 401, a missing track or preset 404 and a stale v1 PATCH revision 409 with `{"current":…}` containing the direct track profile. Read the current values before reconciling changes.

### Clear a single track override

Send DELETE to `/tracks/{sha256}/presets/sony?expectedRevision=1` or
`/v1/tracks/{sha256}/profile?headphone=sony&expectedRevision=1`.
Both accept one nonnegative integer as `expectedRevision` or `revision` in
the query or JSON body. PATCH requires it. For compatibility, DELETE without a revision
can clear only the initial save (revision 1) or confirm an inactive row.
An edited or recreated override returns 409. Always send the revision
you read when synchronizing. A stale DELETE returns 409 with
`{"error":"revision_conflict","current":<full track>}`, including when inactive.

DELETE returns 200 with the full updated track plus `deleted: true`, the
headphone ID, revision and direct profile fields. GET the track or its
preset to inspect `active` and `overridden`. Both flags are false initially
and after a clear. Values then equal the baseline and the preset is absent
from `overrides`. The first active clear advances the revision once. Clearing
again at the current revision leaves it unchanged. The next PATCH advances
it again. Never infer activity from a positive revision.
