package main

import (
	"bufio"
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"strings"

	qrcode "github.com/skip2/go-qrcode"
)

const version = "0.2.0"

// The local panel owns the credential. No tool returns a URL, an image, a
// process handle, or any user-selected content. All three inputs are empty.
type object = map[string]any
type controlFunc func(string) (string, bool)

var operations = []struct{ name, description string }{
	{"open_panel", "打开或重显 Windows 上的纸间连接面板。服务必须由电脑主人在本机亲自开启。"},
	{"connection_status", "查看纸间面板及连接服务的状态。"},
	{"stop_connection", "关闭纸间专用的 iPad 连接，不关闭桌面客户端。"},
}

func listing() []object {
	var tools []object
	for _, op := range operations {
		tools = append(tools, object{"name": op.name, "description": op.description,
			"inputSchema": object{"type": "object", "properties": object{}, "additionalProperties": false},
			"annotations": object{"readOnlyHint": op.name == "connection_status", "destructiveHint": op.name == "stop_connection", "openWorldHint": false}})
	}
	return tools
}
func handle(line []byte, control controlFunc) object {
	var req struct {
		JSONRPC string
		ID      json.RawMessage
		Method  string
		Params  json.RawMessage
	}
	reply := object{"jsonrpc": "2.0", "id": nil}
	fail := func(code int, msg string) object { reply["error"] = object{"code": code, "message": msg}; return reply }
	if !json.Valid(line) {
		return fail(-32700, "Parse error")
	}
	if json.Unmarshal(line, &req) != nil || req.JSONRPC != "2.0" || req.Method == "" {
		return fail(-32600, "Invalid request")
	}
	if len(req.ID) == 0 {
		return nil
	} // No tool invocation via notifications.
	id := bytes.TrimSpace(req.ID)
	if len(id) == 0 || (id[0] != '"' && (id[0] < '0' || id[0] > '9') && id[0] != '-') {
		return fail(-32600, "Invalid id")
	}
	reply["id"] = req.ID
	var params struct {
		ProtocolVersion string
		Name            string
		Arguments       map[string]json.RawMessage
	}
	if len(req.Params) > 0 && json.Unmarshal(req.Params, &params) != nil {
		return fail(-32602, "Invalid params")
	}
	switch req.Method {
	case "initialize":
		protocol := params.ProtocolVersion
		switch protocol {
		case "2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25":
		default:
			protocol = "2025-11-25"
		}
		reply["result"] = object{"protocolVersion": protocol, "capabilities": object{"tools": object{}}, "serverInfo": object{"name": "zhijian-ipad", "version": version}}
	case "ping":
		reply["result"] = object{}
	case "tools/list":
		reply["result"] = object{"tools": listing()}
	case "tools/call":
		allowed := false
		for _, op := range operations {
			if params.Name == op.name {
				allowed = true
			}
		}
		if !allowed || len(params.Arguments) > 0 {
			return fail(-32602, "Unknown tool or unexpected arguments")
		}
		message, ok := control(params.Name)
		reply["result"] = object{"content": []object{{"type": "text", "text": message}}, "isError": !ok}
	default:
		return fail(-32601, "Method not found")
	}
	return reply
}
func serve(in io.Reader, out io.Writer, control controlFunc) {
	input := bufio.NewScanner(in)
	input.Buffer(make([]byte, 4096), 1<<20)
	encoder := json.NewEncoder(out)
	for input.Scan() {
		if response := handle(input.Bytes(), control); response != nil && encoder.Encode(response) != nil {
			return
		}
	}
}

// Encode non-ASCII names as JSON escapes so scanners never guess a legacy encoding.
func qrText(pair Pairing) string {
	data, _ := json.Marshal(pair)
	var buf strings.Builder
	for _, c := range string(data) {
		switch {
		case c < 128:
			buf.WriteRune(c)
		case c <= 0xffff:
			fmt.Fprintf(&buf, "\\u%04x", c)
		default:
			c -= 0x10000
			fmt.Fprintf(&buf, "\\u%04x\\u%04x", 0xd800+c/1024, 0xdc00+c%1024)
		}
	}
	return buf.String()
}
func qrCode(pair Pairing) (*qrcode.QRCode, error) { return qrcode.New(qrText(pair), qrcode.Medium) }

func main() {
	if len(os.Args) == 2 && os.Args[1] == "--mcp" {
		serve(os.Stdin, os.Stdout, control)
		return
	}
	if len(os.Args) == 1 || (len(os.Args) == 2 && os.Args[1] == "--panel") {
		panel()
	}
}
