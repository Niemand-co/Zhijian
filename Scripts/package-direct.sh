#!/bin/bash
# Offline host distributions. Package an explicit list so no pairing or user files can be included.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build Builds
stage=$(mktemp -d "$PWD/.build/direct.XXXXXXXX")
cp Bridge/Direct.md "$stage/Readme.txt"
for platform in Windows Mac; do
  archive="Zhijian-Codex-Direct-$platform-0.3.0.zip"
  if [[ "$platform" == "Windows" ]]; then
    files=(Start-Codex-Direct.cmd Bridge/vendor/QRCode/{LICENSE,NOTICE,package.json,index.js,QR8bitByte.js,QRBitBuffer.js,QRErrorCorrectLevel.js,QRMaskPattern.js,QRMath.js,QRMode.js,QRPolynomial.js,QRRSBlock.js,QRUtil.js})
  else
    files=("启动 Codex 直连.command" Bridge/qr.swift)
  fi
  zip -q -X "$stage/$archive" "${files[@]}" Bridge/{direct,pairing,codex,windows-qr}.mjs
  (cd "$stage" && zip -q -X "$archive" Readme.txt && unzip -tq "$archive" &&
   unzip -q "$archive" -d "$platform" && cd "$platform" &&
   node --input-type=module -e 'import "./Bridge/direct.mjs"')
  if [[ "$platform" == "Windows" ]]; then
    (cd "$stage/$platform" && node --input-type=module -e '
      import { pairingPNG } from "./Bridge/windows-qr.mjs";
      import { pairingPayload } from "./Bridge/pairing.mjs";
      import { readFileSync } from "node:fs";
      const source = readFileSync("Start-Codex-Direct.cmd","ascii");
      if (!source.includes("Bridge\\direct.mjs") || !source.includes("\r\n")) process.exit(1);
      const qr = pairingPNG(pairingPayload({type:"zhijian-codex-v1",name:"演示电脑",url:"wss://192.168.1.42:8788",token:"demo".repeat(11),pin:"a".repeat(64)}));
      if (qr.readUInt32BE(0) !== 0x89504e47) process.exit(1);
    ')
  else
    test -x "$stage/$platform/启动 Codex 直连.command"
    zsh -n "$stage/$platform/启动 Codex 直连.command"
  fi
  cp "$stage/$archive" "Builds/$archive"
  shasum -a 256 "Builds/$archive"
done
