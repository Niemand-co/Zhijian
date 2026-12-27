#!/bin/bash
# macOS only. Exercise the production Go transport with the shipped Swift client.
set -euo pipefail
cd "$(dirname "$0")/../.."
root="$PWD"
stage=$(mktemp -d "${TMPDIR:-/tmp}/zhijian-go-swift.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
export GOCACHE="$root/.build/go-build" GOMODCACHE="$root/.build/go-mod"
export GOPROXY=off GOSUMDB=off GOWORK=off GOTOOLCHAIN=local GOENV=off GOTELEMETRY=off
go="$root/.build/desktop-tools/go/bin/go"
if [[ ! -x "$go" ]]; then go=$(command -v go); fi
mkdir -p "$stage"/{Bridge,Scripts/DirectTests,iPadCanvas/Networking,tmp}
cp DesktopPlugin/host/{go.mod,direct.go,direct_other.go,gate.go,relay_origin.go} DesktopPlugin/tests/fixture-main.go "$stage/"
mkdir -p "$stage/third_party"
cp -R DesktopPlugin/host/third_party/websocket "$stage/third_party/"
(cd "$stage" && "$go" build -trimpath -o transport .)

# The fixture imports ../../Bridge/direct.mjs. Only the private staging tree
# substitutes its implementation. Wait for Go shutdown before removing homes.
cp Bridge/codex.mjs "$stage/Bridge/"
cp DesktopPlugin/tests/go-adapter.mjs "$stage/Bridge/direct.mjs"
cp iPadCanvas/Networking/{Host,DirectCodex,RelayPipe}.swift "$stage/iPadCanvas/Networking/"
cp Scripts/DirectTests/{Tests.swift,run.sh} "$stage/Scripts/DirectTests/"
sed 's/sessions.forEach(s=>s.close())/await Promise.all(sessions.map(s=>s.close()))/' \
  Scripts/DirectTests/fixture.mjs > "$stage/Scripts/DirectTests/fixture.mjs"
grep -Fq 'await Promise.all(sessions.map(s=>s.close()))' "$stage/Scripts/DirectTests/fixture.mjs"
export TMPDIR="$stage/tmp/"
unset CANVAS_CODEX
bundled='/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex'
if [[ -x "$bundled" ]]; then export CANVAS_CODEX="$bundled"; fi
bash "$stage/Scripts/DirectTests/run.sh"
if [[ ${ZH_RELAY_TEST:-0} == 1 ]]; then
  echo 'PASS single simulated desktop confirmation per computer, both relay layers closed'
fi
echo 'PASS Go listeners closed and temporary Codex processes stopped'
