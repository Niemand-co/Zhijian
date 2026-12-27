#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
stage=$(mktemp -d "$TMPDIR/DirectTests.XXXXXXXX")
trap 'rm -f "$stage/client"; rmdir "$stage"' EXIT
files=(iPadCanvas/Networking/Host.swift iPadCanvas/Networking/DirectCodex.swift iPadCanvas/Networking/RelayPipe.swift Scripts/DirectTests/Tests.swift)
options=(-swift-version 5 -parse-as-library -module-cache-path "$TMPDIR/DirectModuleCache")
xcrun --sdk iphoneos swiftc -typecheck -target arm64-apple-ios26.0 "${options[@]}" "${files[@]}"
if [[ ${ZH_RELAY_TEST:-0} == 1 ]]; then options+=(-D ZH_RELAY_TEST); fi
xcrun --sdk macosx swiftc -target "$(uname -m)-apple-macosx26.0" "${options[@]}" "${files[@]}" -o "$stage/client"
node Scripts/DirectTests/fixture.mjs "$stage/client"
