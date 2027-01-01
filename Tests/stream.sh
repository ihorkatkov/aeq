#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/Check
tmp=$(mktemp -d "$PWD/.build/Check/stream.XXXXXX")
trap 'rm "$tmp"/streamDSP.o "$tmp"/streamCapture.o "$tmp"/stream-test 2>/dev/null || true; rmdir "$tmp"' EXIT
xcrun clang -mmacosx-version-min=14.4 -ICore -c Core/PlinkDSP.c -o "$tmp"/streamDSP.o
xcrun clang -ICore -fobjc-arc -fblocks -mmacosx-version-min=14.4 -c Mac/Capture/PlinkCapture.m -o "$tmp"/streamCapture.o
xcrun swiftc -D STREAM_TEST -target "$(uname -m)-apple-macosx14.4" -import-objc-header Mac/Bridge.h -ICore -IMac/Capture \
  Shared/{BlindABEngine,BlindPreview}.swift Core/AACBlock.swift Core/StreamAudio.swift Core/Headphone.swift Core/LibrarySong.swift Core/{FileTransport,LibraryClient}.swift Mac/{RangeDecoder,Playback,MusicFolder,AudioModel,AudioRoute,Profiles,Control,Broadcast}.swift Tests/Stream.swift Tests/AudioFidelity.swift iOS/StreamPacket.swift iOS/Pair.swift iOS/PlaybackState.swift \
  "$tmp"/stream{DSP,Capture}.o -framework CoreAudio -o "$tmp"/stream-test
"$tmp"/stream-test "$@"
