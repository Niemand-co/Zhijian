#!/bin/zsh
# Start a private, read-only project bridge. Cancelling the folder picker exits.
set -eu
cd "${0:A:h}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
node_bin=""
for candidate in "${commands[node]:-}" /Applications/ChatGPT.app/Contents/Resources/node /opt/homebrew/bin/node /usr/local/bin/node; do
  if [[ -x "$candidate" ]] && "$candidate" -e 'process.exit(Number(process.versions.node.split(".")[0]) >= 22 ? 0 : 1)' ; then
    node_bin="$candidate"
    break
  fi
done
if [[ -z "$node_bin" ]]; then
  print "请先安装 Node.js 22 或更高版本。"
  exit 1
fi
project=$(/usr/bin/osascript -e 'POSIX path of (choose folder with prompt "选择允许纸间读取的 Codex 项目。确认后会在私网启动只读服务，请勿选择整个个人目录。")') || exit 0
if [[ "${project:A}" == "${HOME:A}" || "${project:A}" == "/" ]]; then
  print "请重新打开，选择一个具体项目。"
  exit 1
fi
# This shortcut never enables the separately billed API or editing.
unset OPENAI_API_KEY CANVAS_TOKEN CANVAS_TLS_CERT CANVAS_TLS_KEY CANVAS_BIND
export CANVAS_EDIT=0
print "正在启动纸间工作站，首次打开配对窗口可能需要一点时间。"
print "在同一可信网络的 iPad 上，进入「纸间」设置，点「扫描纸间工作站码」。"
print "只扫「纸间 · 工作站配对」窗口中的二维码，核对地址后点「验证并保存」。"
print "请保持此窗口开启，按 Control-C 结束。重新启动后需重新扫码。"
exec "$node_bin" Bridge/server.mjs "$project" --lan
