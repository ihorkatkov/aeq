# Private Mac controls

Use the CLI from the repository root or run `python3 Agent/aeq.py mcp` over trusted local stdio. AEQ must already be running. Use the latest returned revision for every edit except import, which reads it internally. A conflict requires a new read and decision. MCP clients must first read status or pairing in the same session.

```sh
python3 Agent/aeq.py status
python3 Agent/aeq.py enhance --revision "$revision" --enabled on
python3 Agent/aeq.py stream --revision "$revision" --enabled on --mute on --tunnel-url https://stream.example.org
python3 Agent/aeq.py pairing
python3 Agent/aeq.py stream --revision "$revision" --enabled off
python3 Agent/aeq.py library_import "$HOME/Music/example.flac"
python3 Agent/aeq.py playback --revision "$revision" --action play --track-id "$track"
```

Each example assumes fresh values. MCP uses `aeq_` followed by the command name, JSON booleans for `enabled` and `mute`, and the fields `tunnelUrl`, `trackId` and `paths`.

* Only request stream or pairing explicitly. Both can return a live access token. Keep stdout and MCP results private. Avoid clients that record or forward responses. Stop sharing to invalidate the token. Pause the source before stopping or disabling enhancement because speakers may become audible.
* Stream binds to loopback on port 47831. Supply your existing HTTPS tunnel address to create an iPhone link. An unconfigured loopback listener has no usable phone link. Repeating enabled on updates mute or address without rotating the session. Pairing also reports the local Library endpoint. No Library credential is returned.
* Check `active`, `source`, `enhanced` and `muted` before playing audio. Read capturePending, captureFailed, playbackPending, playbackFailed, starting and streamFailed for asynchronous changes. Mute requires active system capture. Stop Stream before switching to Library.
* Playback supports play, pause, next and prev. Pause returns the output to System. Only play accepts a Library track ID. Queue boundaries and unsaved edits can prevent a change.
* Import queues up to 128 local FLAC, ALAC, M4A, WAV or MP3 files in the connected local Library. The client obtains a fresh revision automatically. Check `importing`, `importOutcome` and `importStatus` for progress and failures. Copying, analysis and catalog refresh can take longer than a second. The local store defaults to `~/.aeq-library`.
* The mailbox under `~/Library/Application Support/AEQ/Control` requires owner-only directories (0700) and files (0600). Processes running as the same user can control playback and request credentials. Restart older builds with the updated application before using this client.
