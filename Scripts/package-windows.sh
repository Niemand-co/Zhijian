#!/bin/bash
# Include only the public launcher, host sources and QR license files.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build Builds
stage=$(mktemp -d "$PWD/.build/windows.XXXXXXXX")
archive=Zhijian-Windows-0.2.1.zip
cp Bridge/Windows.md "$stage/Readme.txt"
zip -q -X "$stage/$archive" Start-Zhijian.cmd \
  Bridge/{server,pairing,codex,boards,windows-qr,windows-start}.mjs \
  Bridge/vendor/QRCode/{LICENSE,NOTICE,package.json,index.js,QR8bitByte.js,QRBitBuffer.js,QRErrorCorrectLevel.js,QRMaskPattern.js,QRMath.js,QRMode.js,QRPolynomial.js,QRRSBlock.js,QRUtil.js}
(cd "$stage" && zip -q -X "$archive" Readme.txt && unzip -tq "$archive" &&
  unzip -q "$archive" -d verify && cd verify &&
  node --input-type=module -e '
    import "./Bridge/server.mjs";
    import "./Bridge/windows-start.mjs";
    import { pairingPNG } from "./Bridge/windows-qr.mjs";
    import { pairingPayload } from "./Bridge/pairing.mjs";
    import { readFileSync } from "node:fs";
    const source = readFileSync("Start-Zhijian.cmd", "ascii");
    if (!source.includes("Bridge\\windows-start.mjs") || !source.includes("\r\n")) process.exit(1);
    const qr = pairingPNG(pairingPayload({url:"https://192.168.1.42:8787",token:"sample".repeat(6),pin:"e".repeat(64)}));
    if (qr.readUInt32BE(0) !== 0x89504e47) process.exit(1);
  ')
cp "$stage/$archive" "Builds/$archive"
shasum -a 256 "Builds/$archive"
