// Local test fixture. Nothing in this file is copied to the Xcode target.
import {createServer} from "node:http"
import {readFile} from "node:fs/promises"
import {fileURLToPath} from "node:url"
const dir = fileURLToPath(new URL("../iPadCanvas/BoardWeb/",import.meta.url))
const files = {"/":"index.html","/test":"index.html","/test.js":"test.js","/board.css":"board.css","/board.js":"board.js"}
const mime = {html:"text/html; charset=utf-8",js:"application/javascript",css:"text/css"}
const server = createServer(async (req,res)=>{
  try{
    if (!Object.hasOwn(files,req.url)) {res.writeHead(404);res.end();return}
    let name=files[req.url]
    let body=await readFile(name==="test.js"?new URL("./test.js",import.meta.url):dir+name,"utf8")
    if(req.url==="/test") body=body.replace("<main",'<script src="test.js"></script><main')
    res.writeHead(200,{"Content-Type":mime[name.split(".").pop()],"Cache-Control":"no-store"})
    res.end(body)
  }catch(reason){res.writeHead(500);res.end("Fixture error")}
})
server.listen(0,"127.0.0.1",()=>console.log("http://127.0.0.1:"+server.address().port+"/test"))
