#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
stage=$(mktemp -d "${TMPDIR:-/tmp}/BoardTests.XXXXXXXX")
trap 'rm -f "$stage/BoardTests"; rmdir "$stage"' EXIT
options=(-parse-as-library -swift-version 5 -module-cache-path "${TMPDIR:-/tmp}/ArchiveModuleCache")
archive=iPadCanvas/Board/BoardArchive.swift
xcrun --sdk iphoneos swiftc -target arm64-apple-ios26.0 -typecheck "${options[@]}" "$archive" iPadCanvas/App/Library.swift
xcrun --sdk macosx swiftc -target "$(uname -m)-apple-macosx26.0" "${options[@]}" "$archive" Scripts/BoardTests/BoardTests.swift -o "$stage/BoardTests"
"$stage/BoardTests"
