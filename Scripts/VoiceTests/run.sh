#!/bin/bash
# Typecheck against iPadOS and run the same source on macOS, without launching an app.
set -euo pipefail
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
sources=(iPadCanvas/Voice/VoiceSession.swift Scripts/VoiceTests/Fixtures.swift Scripts/VoiceTests/VoiceSessionTests.swift)
options=(-parse-as-library -swift-version 5 -module-cache-path "${TMPDIR:-/tmp}/VoiceSessionModuleCache")
xcrun --sdk iphoneos swiftc -target arm64-apple-ios26.0 -typecheck "${options[@]}" "${sources[@]}"
stage=$(mktemp -d "${TMPDIR:-/tmp}/VoiceTests.XXXXXXXX")
trap 'rm -f "$stage/VoiceTests"; rmdir "$stage"' EXIT
xcrun --sdk macosx swiftc -target "$(uname -m)-apple-macosx26.0" "${options[@]}" "${sources[@]}" -o "$stage/VoiceTests"
"$stage/VoiceTests"
