module zhijian/desktop

go 1.26.0

require github.com/skip2/go-qrcode v0.0.0-20200617195104-da1b6568686e

replace github.com/skip2/go-qrcode => ./third_party/go-qrcode

require github.com/coder/websocket v1.8.17

replace github.com/coder/websocket => ./third_party/websocket
