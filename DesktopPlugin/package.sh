#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$PWD/.build/desktop-tools/go/bin:$PATH"
export GOCACHE="$PWD/.build/go-build" GOMODCACHE="$PWD/.build/go-mod" GOPATH="$PWD/.build/go-home"
export GOTOOLCHAIN=local GOENV=off GOTELEMETRY=off CGO_ENABLED=0 GOPROXY=off
mkdir -p .build Builds
stage=$(mktemp -d "$PWD/.build/desktop-package.XXXXXXXX")
for arch in amd64 arm64; do
  label=x64
  if [[ $arch = arm64 ]]; then label=ARM64; fi
  dir="$stage/$arch"
  archive="Zhijian-Codex-Plugin-Windows-$label-0.2.0.zip"
  plugin="$dir/plugins/zhijian-ipad"
  mkdir -p "$dir/.agents/plugins" "$plugin/bin" "$plugin/licenses" "$plugin/skills/ipad-connection"
  cp DesktopPlugin/marketplace/.agents/plugins/marketplace.json "$dir/.agents/plugins/"
  cp DesktopPlugin/marketplace/plugins/zhijian-ipad/{plugin,mcp}.json "$plugin/"
  cp DesktopPlugin/marketplace/plugins/zhijian-ipad/skills/ipad-connection/SKILL.md "$plugin/skills/ipad-connection/"
  cp DesktopPlugin/host/third_party/go-qrcode/LICENSE "$plugin/licenses/QRCode.txt"
  cp DesktopPlugin/host/third_party/websocket/LICENSE.txt "$plugin/licenses/websocket.txt"
  cp "$(go env GOROOT)/LICENSE" "$plugin/licenses/Go.txt"
  printf '\357\273\277' > "$dir/README.txt"
  cat DesktopPlugin/README.md >> "$dir/README.txt"
  (
    cd DesktopPlugin/host
    export GOOS=windows GOARCH="$arch"
    go vet . && go vet install_windows.go msix_windows.go
    go build -trimpath -buildvcs=false -ldflags="-s -w -H=windowsgui" -o "$plugin/bin/zhijian-ipad.exe" .
    digest=$(node ../tools/bundle.mjs "$dir" "$arch" digest)
    go build -trimpath -buildvcs=false -ldflags="-s -w -H=windowsgui -X main.digest=$digest" -o "$dir/Install-Zhijian.exe" install_windows.go msix_windows.go
  )
  (cd "$dir" && zip -q -X -r "$stage/$archive" .agents plugins README.txt Install-Zhijian.exe)
  unzip -tq "$stage/$archive"
  unzip -q "$stage/$archive" -d "$stage/inspect-$arch"
  node DesktopPlugin/tools/bundle.mjs "$stage/inspect-$arch" "$arch" verify
  cp "$stage/$archive" "Builds/$archive"
  shasum -a 256 "Builds/$archive"
done
