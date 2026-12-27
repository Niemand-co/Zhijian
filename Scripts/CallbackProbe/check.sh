#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
mkdir -p .build/check
files=(iPadCanvas/App/ChatGPTCallback.swift Scripts/CallbackProbe/CallbackTests.swift)
xcrun --sdk iphoneos swiftc -typecheck -target arm64-apple-ios26.0 -module-cache-path "$PWD/.build/check/CallbackModules" -parse-as-library "${files[@]}"
xcrun swiftc -module-cache-path "$PWD/.build/check/CallbackModules" -parse-as-library "${files[@]}" -o .build/check/callback-test
.build/check/callback-test
if [[ $# -eq 0 ]]; then exit 0; fi
app="$1"
client=$(plutil -extract ChatGPTClientID raw -o - "$app/Info.plist" 2>/dev/null || true)
url=$(plutil -extract ChatGPTRedirectURL raw -o - "$app/Info.plist" 2>/dev/null || true)
host=${url#https://}
host=${host%/oauth/callback}
failed=0
if [[ -z "$client" ]]; then echo '缺少已注册的 ChatGPTClientID'; failed=1; fi
if [[ -z "$host" || "$url" != "https://$host/oauth/callback" || "$host" == */* ]]; then
  echo '缺少精确的 HTTPS 回调地址 ChatGPTRedirectURL'; failed=1
fi
entitlements=$(codesign --display --entitlements - "$app" 2>/dev/null)
for service in applinks webcredentials; do
  if [[ -z "$host" ]] || ! awk -v item="$service:$host" '$1 == "[String]" && $2 == item {found=1} END{exit !found}' <<<"$entitlements"; then
    echo "签名尚未关联 $service 回调域名"; failed=1
  fi
done
if [[ $failed = 0 ]]; then echo '已检测到本地配置，仍需核对线上 AASA 和 OAuth 注册及授权状态。'; fi
exit $failed
