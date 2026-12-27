import { build } from "esbuild"
import { getAssetUrls } from "@tldraw/assets/selfHosted.js"
import { readFile, mkdir, writeFile, readdir, copyFile } from "node:fs/promises"
import path from "node:path"
import { fileURLToPath } from "node:url"

process.chdir(fileURLToPath(new URL(".", import.meta.url)))
const production = process.argv.includes("--production")
const licenseKey = process.env.TLDRAW_LICENSE_KEY?.trim()
if (production && !licenseKey) throw new Error("Release builds need a tldraw deployment license. Set TLDRAW_LICENSE_KEY.")
const mode = production ? "production" : "development"
const outdir = "../iPadCanvas/BoardWeb"
await mkdir(outdir, {recursive:true})

// Opaque file origins in WKWebView can’t fetch sibling JSON or fonts reliably.
// Use separate SVGs for WebKit masks instead of external SVG :target fragments.
const files = getAssetUrls(url => url)
const assets = {}
const mime = {".woff2":"font/woff2",".svg":"image/svg+xml",".png":"image/png",".json":"application/json"}
for (const [group, collection] of Object.entries(files)) {
  assets[group] = {}
  for (const [key, url] of Object.entries(collection)) {
    if (group === "translations" && !["zh-cn","zh-tw","en"].includes(key)) continue
    const file = group === "icons" ? "icons/icon/" + key + ".svg" : url
    const type = mime[path.extname(file)]
    if (!type) throw new Error("Missing MIME type for " + file)
    const data = await readFile(path.join("node_modules/@tldraw/assets", file))
    assets[group][key] = "data:" + type + ";base64," + data.toString("base64")
  }
}
const result = await build({
  entryPoints: { board: "src/board.tsx" },
  bundle: true, platform: "browser", format: "iife", target: "safari17",
  outdir, minify:true, legalComments:"external", metafile:true,
  define: {
    "process.env.NODE_ENV": JSON.stringify(mode),
    "BOARD_ASSETS": JSON.stringify(assets),
    "BOARD_LICENSE": JSON.stringify(licenseKey || "")
  }
})
await copyFile("src/index.html", path.join(outdir, "index.html"))

// Keep dependency notices with the resources, independent of the JS minifier.
const usedPackages = new Set()
for (const id of Object.keys(result.metafile.inputs)) {
  const match = id.match(/^(.*node_modules\/(?:@[^/]+\/)?[^/]+)\//)
  if (match) usedPackages.add(match[1])
}
usedPackages.add("node_modules/@tldraw/assets")
let notices = "BoardWeb • " + mode + " build\n"
for(const dir of [...usedPackages].sort()){
  const pkg=JSON.parse(await readFile(path.join(dir,"package.json"),"utf8"))
  notices += "\n\n—— " + pkg.name + " " + pkg.version + " · " + pkg.license + " ——\n"
  for(const f of await readdir(dir)){
    if(/^(licen[cs]e|notice|copyright)(\.md|\.txt)?$/i.test(f)){
      notices += await readFile(path.join(dir, f),"utf8") + "\n"
    }
  }
}
await writeFile(path.join(outdir, "Notices.txt"), notices)
console.log(mode, Object.fromEntries(Object.entries(assets).map(([k,v])=>[k,Object.keys(v).length])), Object.keys(result.metafile.outputs))
