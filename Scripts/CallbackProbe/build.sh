#!/bin/bash
set -eu
cd "$(dirname "$0")"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
out=$(mktemp -d "${TMPDIR:-/tmp}/CallbackProbe.XXXXXXXX")/CallbackProbe.app
mkdir "$out"
cp Info.plist "$out/"
xcrun --sdk iphonesimulator swiftc -parse-as-library -swift-version 5 -target arm64-apple-ios27.3-simulator -module-cache-path "${out%/*}/ModuleCache" Probe.swift -o "$out/CallbackProbe"
codesign --sign - "$out"
echo "$out"
