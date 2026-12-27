# Zhijian 纸间

[简体中文](README.md) · English

Zhijian pairs AI chat with an infinite canvas on iPad. Circle part of a sketch with Apple Pencil to ask a question, then tap the reference in the conversation to jump back to that spot.

Chats and canvases stay on your iPad by default. You can also connect to your Mac or Windows PC to resume Codex tasks. This version does not yet support signing in to ChatGPT directly on iPad.

## Build instructions for AI coding assistants

Use macOS with Xcode and an iOS Simulator runtime. The project targets iPadOS 26 or later and has been tested with Xcode 27.3. The canvas assets are included, so the simulator build requires no Node.js, code signing, or account.

From the repository root, compile the app and UI tests, then run the canvas storage tests.

```sh
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
xcodebuild -project iPadCanvas.xcodeproj -scheme iPadCanvas \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath .build/Simulator CODE_SIGNING_ALLOWED=NO build-for-testing
bash Scripts/BoardTests/run.sh
```

- **Native UI** — Edit the Swift code in `iPadCanvas/`. Select an iPad simulator in Xcode. Press ⌘R to run the app or ⌘U to run tests.
- **Device signing** — Set `DEVELOPMENT_TEAM` and `ZHIJIAN_BUNDLE_PREFIX` in `Config/Local.xcconfig`. Git ignores this file.
- **Canvas** — After editing [WebBoard/src](WebBoard/src), use Node.js 22.12+ and npm to regenerate `iPadCanvas/BoardWeb/` with the command below. Then rebuild the app.

```sh
(cd WebBoard && npm ci && npm test && npm run build)
```

Original code is licensed under [MIT](LICENSE). The [tldraw SDK](iPadCanvas/BoardWeb/tldraw-LICENSE.txt) and [other dependencies](iPadCanvas/BoardWeb/Notices.txt) retain their own licenses.
