package main

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"os"
	"os/exec"
	"strings"
	"testing"
)

func TestToolsNeverStartListening(t *testing.T) {
	input := strings.NewReader(`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}
{"jsonrpc":"2.0","method":"notifications/initialized"}
{"jsonrpc":"2.0","id":"list","method":"tools/list"}
{"jsonrpc":"2.0","method":"tools/call","params":{"name":"open_panel"}}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"start"}}
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"open_panel","arguments":{"start":true}}}
{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"open_panel","arguments":{}}}
{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"connection_status"}}
{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"stop_connection"}}
`)
	var out bytes.Buffer
	var calls []string
	serve(input, &out, func(action string) (string, bool) { calls = append(calls, action); return "OK", true })
	if strings.Join(calls, ",") != "open_panel,connection_status,stop_connection" {
		t.Fatal(calls)
	}
	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	if len(lines) != 7 || !strings.Contains(lines[0], "2025-06-18") || !strings.Contains(lines[1], "tools") || !strings.Contains(lines[2], "-32602") || !strings.Contains(lines[3], "-32602") {
		t.Fatal("invalid MCP response")
	}
	for _, line := range lines {
		if !json.Valid([]byte(line)) {
			t.Fatal("invalid JSON")
		}
	}
}
func TestQRRoundTrip(t *testing.T) {
	for _, name := range []string{"创作电脑 🖥️", "Windows PC", strings.Repeat("台", 40)} {
		pair := Pairing{Type: "zhijian-codex-v1", URL: "wss://192.168.0.10:8788", Pin: strings.Repeat("ef", 32), Token: strings.Repeat("sample_", 6), Name: name}
		if name != "Windows PC" {
			pair.Type = "zhijian-relay-v1"
			pair.URL = "wss://local-test-only-example.trycloudflare.com"
			pair.Admission = strings.Repeat("b", 43)
			pair.RelayID = strings.Repeat("m", 22)
			pair.Token = strings.Repeat("t", 43)
		}
		var restored Pairing
		if json.Unmarshal([]byte(qrText(pair)), &restored) != nil || restored != pair {
			t.Fatal("QR payload mismatch")
		}
		qr, e := qrCode(pair)
		if e != nil {
			t.Fatal(e)
		}
		if len(qr.Bitmap()) < 21 {
			t.Fatal("invalid QR")
		}
		if path := os.Getenv("ZH_QR_VERIFIER"); path != "" {
			// Same integral module sizing as the native window at 96 DPI.
			q, _ := qrCode(pair)
			matrix := len(qr.Bitmap())
			png, err := q.PNG(matrix * (310 / matrix))
			if err != nil {
				t.Fatal(err)
			}
			cmd := exec.Command(path)
			cmd.Stdin = strings.NewReader(base64.StdEncoding.EncodeToString(png) + "\n")
			decoded, err := cmd.Output()
			if err != nil || strings.TrimSpace(string(decoded)) != qrText(pair) {
				t.Fatalf("independent QR decode failed for %s", name)
			}
		}
	}
}
