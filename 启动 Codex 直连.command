#!/bin/zsh
set -eu
cd "${0:A:h}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
for candidate in "${commands[node]:-}" /Applications/ChatGPT.app/Contents/Resources/node /opt/homebrew/bin/node /usr/local/bin/node; do
  if [[ -x "$candidate" ]] && "$candidate" -e 'process.exit(parseInt(process.versions.node) >= 22 ? 0 : 1)'; then
    exec "$candidate" Bridge/direct.mjs
  fi
done
print "请先安装 Node.js 22.13 或更高版本。"
exit 1
