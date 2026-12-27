package main

import (
	"context"
	"net"
	"net/netip"
	"os"
	"path/filepath"
	"runtime"
	"syscall"
	"unsafe"
)

type winRect struct{ left, top, right, bottom int32 }
type winMsg struct {
	window uintptr
	id     uint32
	w, l   uintptr
	time   uint32
	x, y   int32
	extra  uint32
}
type winPaint struct {
	dc              uintptr
	erase           int32
	area            winRect
	restore, update int32
	unused          [32]byte
}
type winClass struct {
	size, style                        uint32
	proc                               uintptr
	classBytes, extraBytes             int32
	instance, icon, cursor, background uintptr
	menu, name                         *uint16
	smallIcon                          uintptr
}
type localIP struct{ address, adapter string }

func addresses() []localIP {
	var result []localIP
	interfaces, _ := net.Interfaces()
	for _, nic := range interfaces {
		if nic.Flags&net.FlagUp == 0 || nic.Flags&net.FlagLoopback != 0 {
			continue
		}
		addrs, _ := nic.Addrs()
		for _, candidate := range addrs {
			prefix, err := netip.ParsePrefix(candidate.String())
			if err != nil {
				continue
			}
			ip := prefix.Addr().Unmap().String()
			if validDirectEndpoint(ip, 8788) {
				result = append(result, localIP{ip, nic.Name})
			}
		}
	}
	return result
}

type update struct {
	grid             [][]bool
	pin              string
	message          string
	progress, paired bool
	challenge        *approvalRequest
}
type approvalRequest struct {
	ctx    context.Context
	code   string
	answer chan bool
}
type panelState struct {
	hwnd, combo, toggle, reveal, refresh uintptr
	state                                uintptr
	dpi                                  int
	fonts                                [4]uintptr
	options                              []localIP
	updates                              chan update
	cancel                               context.CancelFunc
	message                              string
	grid                                 [][]bool
	pin                                  string
	visible                              bool
	public, paired                       bool
	request                              *approvalRequest
}

var ui = panelState{state: idle, dpi: 96, updates: make(chan update, 64)}
var gdi = syscall.NewLazyDLL("gdi32.dll")
var (
	sendMsg   = user.NewProc("SendMessageW")
	show      = user.NewProc("ShowWindow")
	setText   = user.NewProc("SetWindowTextW")
	enable    = user.NewProc("EnableWindow")
	create    = user.NewProc("CreateWindowExW")
	fill      = user.NewProc("FillRect")
	stock     = gdi.NewProc("GetStockObject")
	drawText  = user.NewProc("DrawTextW")
	setBrush  = gdi.NewProc("SetDCBrushColor")
	selectObj = gdi.NewProc("SelectObject")
)

func scale(n int) uintptr { return uintptr((n*ui.dpi + 48) / 96) }
func rect(x, y, w, h int) winRect {
	return winRect{int32(scale(x)), int32(scale(y)), int32(scale(x + w)), int32(scale(y + h))}
}
func paintBox(dc uintptr, r winRect, color uintptr) {
	brush, _, _ := stock.Call(18)
	setBrush.Call(dc, color)
	fill.Call(dc, uintptr(unsafe.Pointer(&r)), brush)
}
func label(dc uintptr, x, y, w, h int, str string, font int, color uintptr, format uintptr) {
	r := rect(x, y, w, h)
	prev, _, _ := selectObj.Call(dc, ui.fonts[font])
	gdi.NewProc("SetTextColor").Call(dc, color)
	drawText.Call(dc, uintptr(unsafe.Pointer(wide(str))), ^uintptr(0), uintptr(unsafe.Pointer(&r)), format|0x800)
	selectObj.Call(dc, prev)
}
func paint(hwnd uintptr) {
	var ps winPaint
	dc, _, _ := user.NewProc("BeginPaint").Call(hwnd, uintptr(unsafe.Pointer(&ps)))
	defer user.NewProc("EndPaint").Call(hwnd, uintptr(unsafe.Pointer(&ps)))
	gdi.NewProc("SetBkMode").Call(dc, 1)
	const ink = 0x322a20
	const muted = 0x6b6258
	const accent = 0x526f10
	paintBox(dc, rect(0, 0, 776, 484), 0xf9f8f6)
	paintBox(dc, rect(390, 18, 368, 448), 0xffffff)
	label(dc, 28, 29, 332, 44, "纸间 · 连接 iPad", 1, ink, 0)
	states := map[uintptr]string{idle: "已关闭", connecting: "正在启动…", connected: "已开启", stopping: "正在停止…"}
	color := uintptr(muted)
	if ui.state == connected {
		color = accent
	}
	label(dc, 29, 85, 324, 27, "●  "+states[ui.state]+"    /    Codex App Server", 2, color, 0)
	label(dc, 29, 138, 336, 26, "连接方式", 2, ink, 0)
	warning := "持有配对码的人可访问这台电脑的 Codex 项目、会话和本机工具，并消耗额度。仅在可信网络上开启。"
	if ui.public {
		warning = "可使用蜂窝网络。仅批准自己手里的 iPad。授权后此设备可访问本机 Codex、工具和项目并消耗额度。"
	}
	label(dc, 29, 216, 332, 62, warning, 0, muted, 16)
	label(dc, 29, 350, 332, 68, ui.message, 0, ink, 16)
	label(dc, 29, 424, 338, 42, "关闭窗口即断开。每次开启最长 24 小时，重启后请重新扫码。", 0, muted, 16)
	if ui.state == connected && ui.request != nil {
		label(dc, 408, 70, 332, 50, "核对你的 iPad", 1, ink, 1)
		code := ui.request.code
		label(dc, 408, 152, 332, 55, code[:5]+" "+code[5:], 1, accent, 1)
		label(dc, 426, 230, 300, 126, "两台设备的核对码完全一致，才能批准。\n\n如果你没有发起配对，或核对码不符，请点左侧「停止连接」。", 0, ink, 16)
	} else if ui.state == connected && ui.paired {
		label(dc, 410, 146, 328, 44, "已批准一台 iPad", 1, accent, 1)
		label(dc, 430, 216, 290, 110, "本次连接已锁定该设备。\n\n配对码已收起。要切换设备，请停止并重新开启。", 0, ink, 17)
	} else if ui.state == connected && len(ui.grid) > 0 {
		if ui.visible {
			length := int(scale(310)) / len(ui.grid)
			left := int(scale(574)) - length*len(ui.grid)/2
			top := int(scale(182)) - length*len(ui.grid)/2
			black, _, _ := stock.Call(4)
			for row, values := range ui.grid {
				for col, dark := range values {
					if !dark {
						continue
					}
					x, y := left+col*length, top+row*length
					tile := winRect{int32(x), int32(y), int32(x + length), int32(y + length)}
					fill.Call(dc, uintptr(unsafe.Pointer(&tile)), black)
				}
			}
		} else {
			label(dc, 410, 160, 328, 45, "配对码已隐藏", 2, muted, 1)
		}
		label(dc, 403, 343, 342, 25, "核对 SHA-256 证书指纹", 0, muted, 1)
		if len(ui.pin) == 64 {
			label(dc, 395, 370, 358, 54, ui.pin[:32]+"\n"+ui.pin[32:], 3, ink, 1)
		}
	} else {
		paintBox(dc, rect(556, 87, 36, 5), accent)
		label(dc, 411, 108, 326, 44, "在 iPad 上配对", 1, ink, 1)
		label(dc, 427, 185, 300, 132, "1    选择连接方式，点「开启连接」\n\n2    打开纸间 → 远端 Codex → 添加电脑\n\n3    扫码核对指纹。公网还需核对设备码", 0, ink, 16)
		label(dc, 420, 381, 308, 54, "二维码只在此窗口显示。请勿截图或转发。", 0, muted, 17)
	}
}
func redraw() {
	user.NewProc("InvalidateRect").Call(ui.hwnd, 0, 0)
}
func boolFlag(b bool) uintptr {
	if b {
		return 1
	}
	return 0
}
func setLabel(hwnd uintptr, s string) { setText.Call(hwnd, uintptr(unsafe.Pointer(wide(s)))) }
func syncUI() {
	switch ui.state {
	case idle:
		setLabel(ui.toggle, "开启连接")
	case connecting:
		setLabel(ui.toggle, "取消启动")
	case connected:
		setLabel(ui.toggle, "停止连接")
	case stopping:
		setLabel(ui.toggle, "正在停止…")
	}
	if ui.request != nil {
		user.NewProc("MoveWindow").Call(ui.reveal, scale(476), scale(363), scale(196), scale(37), 1)
		setLabel(ui.reveal, "一致，批准此 iPad")
	} else if ui.visible {
		user.NewProc("MoveWindow").Call(ui.reveal, scale(495), scale(418), scale(160), scale(32), 1)
		setLabel(ui.reveal, "隐藏配对码")
	} else {
		setLabel(ui.reveal, "显示配对码")
	}
	show.Call(ui.reveal, boolFlag(ui.state == connected && !ui.paired)*5)
	enable.Call(ui.combo, boolFlag(ui.state == idle))
	enable.Call(ui.refresh, boolFlag(ui.state == idle))
	enable.Call(ui.toggle, boolFlag(ui.state != stopping && len(ui.options) > 0))
	redraw()
}
func reloadIPs() {
	ui.options = addresses()
	ui.options = append(ui.options, localIP{"", "公网 · Cloudflare 临时连接"})
	sendMsg.Call(ui.combo, 0x14b, 0, 0)
	for _, nic := range ui.options {
		title := nic.adapter
		if nic.address != "" {
			title = "局域网 · " + nic.address + "  " + nic.adapter
		}
		sendMsg.Call(ui.combo, 0x143, 0, uintptr(unsafe.Pointer(wide(title))))
	}
	sendMsg.Call(ui.combo, 0x14e, 0, 0)
	networkChanged()
}
func networkChanged() {
	selected, _, _ := sendMsg.Call(ui.combo, 0x147, 0, 0)
	ui.public = selected < uintptr(len(ui.options)) && ui.options[selected].address == ""
	if ui.public {
		ui.message = "公网试用需要纸间 0.4.0。首次开启将下载并校验 Cloudflare 组件。"
	} else {
		ui.message = "开启后，在 iPad 上扫描右侧二维码。桌面应用需要已登录。"
	}
	syncUI()
}
func secretVisible(visible bool) {
	ui.visible = visible
	user.NewProc("KillTimer").Call(ui.hwnd, 1)
	if visible {
		user.NewProc("SetTimer").Call(ui.hwnd, 1, 90000, 0)
	}
	syncUI()
}
func stopPanel() {
	if ui.state == idle || ui.state == stopping {
		return
	}
	ui.state = stopping
	ui.request = nil
	ui.message = "正在断开 iPad 并停止本次服务。"
	ui.grid = nil
	ui.pin = ""
	ui.cancel()
	secretVisible(false)
}
func postUpdate(w uintptr, u update) {
	ui.updates <- u
	user.NewProc("PostMessageW").Call(w, msgUpdate, 0, 0)
}
func startPanel() {
	selected, _, _ := sendMsg.Call(ui.combo, 0x147, 0, 0)
	if selected >= uintptr(len(ui.options)) {
		return
	}
	address := ui.options[selected].address
	ui.request = nil
	ui.paired = false
	ui.public = address == ""
	if ui.public {
		choice, _, _ := user.NewProc("MessageBoxW").Call(ui.hwnd,
			uintptr(unsafe.Pointer(wide("允许本次经 Cloudflare 建立公网连接吗？\n\n首次会从 GitHub 下载并校验约 56 MB 的 cloudflared。中继可见连接地址、时间和流量大小，任务内容在 iPad 和电脑之间另行加密。\n\n此为第三方测试服务，不具备官方 ChatGPT 账号校验。90 秒内需在电脑上核对并批准一台 iPad。关闭面板即停止。"))),
			uintptr(unsafe.Pointer(wide("纸间 · 公网试用"))), 4|48|256)
		if choice != 6 {
			return
		}
	}
	ctx, cancel := context.WithCancel(context.Background())
	ui.cancel = cancel
	ui.state = connecting
	ui.message = "正在检查桌面客户端与配对保护…"
	syncUI()
	go func(hwnd uintptr) {
		defer cancel()
		exe, err := desktopExe()
		if err != nil {
			postUpdate(hwnd, update{message: noDesktop.Error()})
			return
		}
		if address == "" {
			root, problem := os.UserCacheDir()
			if problem != nil {
				postUpdate(hwnd, update{message: "无法取得本机用户目录。"})
				return
			}
			label, problem := machineLabel(filepath.Join(root, "Zhijian"))
			if problem != nil {
				postUpdate(hwnd, update{message: "无法保存本机随机标识。"})
				return
			}
			callbacks := publicCallbacks{
				progress: func(text string) {
					if ctx.Err() == nil {
						postUpdate(hwnd, update{progress: true, message: text})
					}
				},
				ready: func(pair Pairing) error {
					qr, err := qrCode(pair)
					if err != nil {
						return err
					}
					postUpdate(hwnd, update{grid: qr.Bitmap(), pin: pair.Pin, message: "请在 90 秒内扫码并核对设备码。超时会自动关闭。"})
					return nil
				},
				approve: func(c context.Context, code string) bool {
					request := &approvalRequest{ctx: c, code: code, answer: make(chan bool, 1)}
					postUpdate(hwnd, update{challenge: request})
					select {
					case ok := <-request.answer:
						return ok
					case <-c.Done():
						cancel()
						return false
					}
				},
				bound: func() { postUpdate(hwnd, update{paired: true}) },
			}
			err = runPublic(ctx, exe, label, callbacks, openQuick)
			message := "公网连接已停止。"
			if err != nil && ctx.Err() == nil {
				message = err.Error()
			}
			postUpdate(hwnd, update{message: message})
			return
		}
		pair, done, err := startDirect(ctx, exe, address, 8788)
		if err != nil {
			postUpdate(hwnd, update{message: err.Error()})
			return
		}
		qr, err := qrCode(pair)
		if err != nil {
			cancel()
			<-done
			postUpdate(hwnd, update{message: "无法生成配对码，连接已关闭。"})
			return
		}
		postUpdate(hwnd, update{grid: qr.Bitmap(), pin: pair.Pin, message: address + "  ·  TCP 8788\n90 秒后自动隐藏二维码，不影响已连接的 iPad。"})
		<-done
		postUpdate(hwnd, update{message: "服务已结束。请检查桌面应用或重新开启。"})
	}(ui.hwnd)
}
func panelProc(hwnd, msg, w, l uintptr) uintptr {
	switch msg {
	case 0x0f:
		paint(hwnd)
		return 0
	case 0x14:
		return 1
	case 0x111:
		if l == ui.combo && w>>16 == 1 && ui.state == idle {
			networkChanged()
			return 0
		}
		if l == 0 || w>>16 != 0 {
			return 0
		}
		switch l {
		case ui.toggle:
			if ui.state == idle {
				startPanel()
			} else {
				stopPanel()
			}
		case ui.refresh:
			if ui.state == idle {
				reloadIPs()
			}
		case ui.reveal:
			if ui.state == connected && ui.request != nil {
				if ui.request.ctx.Err() == nil {
					select {
					case ui.request.answer <- true:
					default:
					}
				}
			} else if ui.state == connected && !ui.paired {
				secretVisible(!ui.visible)
			}
		}
		return 0
	case 0x113:
		if w == 1 {
			secretVisible(false)
		}
		return 0
	case 5:
		if w == 1 && ui.visible {
			secretVisible(false)
		}
	case msgShow:
		show.Call(hwnd, 9)
		user.NewProc("SetForegroundWindow").Call(hwnd)
		return 1
	case msgState:
		return ui.state
	case msgStop:
		stopPanel()
		return 1
	case msgUpdate:
		select {
		case ev := <-ui.updates:
			if ev.progress {
				if ui.state == connecting {
					ui.message = ev.message
					redraw()
				}
			} else if ev.challenge != nil {
				if ui.state == connected && ev.challenge.ctx.Err() == nil {
					ui.request = ev.challenge
					ui.message = "请核对 iPad 上的设备码。35 秒后未确认将停止连接。"
					secretVisible(false)
					show.Call(hwnd, 9)
					user.NewProc("SetForegroundWindow").Call(hwnd)
				}
			} else if ev.paired {
				if ui.state == connected {
					ui.request = nil
					ui.paired = true
					ui.grid = nil
					ui.pin = ""
					ui.message = "已绑定本次 iPad，其他设备不能重复使用二维码。"
					secretVisible(false)
				}
			} else if ev.grid != nil {
				if ui.state == connecting {
					ui.state = connected
					ui.grid = ev.grid
					ui.pin = ev.pin
					ui.message = ev.message
					secretVisible(true)
				}
			} else {
				ui.request = nil
				ui.paired = false
				ui.grid = nil
				ui.pin = ""
				ui.message = ev.message
				if ui.state == stopping {
					ui.message = "连接已停止，旧配对码已失效。"
				}
				ui.state = idle
				ui.cancel = nil
				secretVisible(false)
			}
		default:
		}
		return 0
	case 2:
		if ui.cancel != nil {
			ui.cancel()
		}
		user.NewProc("PostQuitMessage").Call(0)
		return 0
	}
	res, _, _ := user.NewProc("DefWindowProcW").Call(hwnd, msg, w, l)
	return res
}
func makeControl(kind, title string, flags uintptr, x, y, width, height, id int) uintptr {
	h, _, _ := create.Call(0, uintptr(unsafe.Pointer(wide(kind))), uintptr(unsafe.Pointer(wide(title))), flags|0x50010000, scale(x), scale(y), scale(width), scale(height), ui.hwnd, uintptr(id), 0, 0)
	sendMsg.Call(h, 0x0030, ui.fonts[0], 1)
	return h
}
func panel() {
	runtime.LockOSThread()
	defer runtime.UnlockOSThread()
	mutex, _, last := kernel.NewProc("CreateMutexW").Call(0, 0, uintptr(unsafe.Pointer(wide("Local\\Zhijian.IPad.Panel.v1"))))
	if mutex == 0 {
		return
	}
	defer syscall.CloseHandle(syscall.Handle(mutex))
	if last == syscall.ERROR_ALREADY_EXISTS {
		askPanel(findPanel(), msgShow)
		return
	}
	user.NewProc("SetProcessDPIAware").Call()
	metric := user.NewProc("GetSystemMetrics")
	sw, _, _ := metric.Call(0)
	sh, _, _ := metric.Call(1)
	dpi, _, _ := user.NewProc("GetDpiForSystem").Call()
	ui.dpi = max(80, min(int(dpi), int(sw)*96/808, int(sh)*96/575))
	inst, _, _ := kernel.NewProc("GetModuleHandleW").Call(0)
	cursor, _, _ := user.NewProc("LoadCursorW").Call(0, 32512)
	class := winClass{style: 3, proc: syscall.NewCallback(panelProc), instance: inst, cursor: cursor, name: wide(windowClass)}
	class.size = uint32(unsafe.Sizeof(class))
	if ok, _, _ := user.NewProc("RegisterClassExW").Call(uintptr(unsafe.Pointer(&class))); ok == 0 {
		return
	}
	const flags = 0x02ca0000 // caption, system menu, minimize, clip child controls
	r := rect(0, 0, 776, 484)
	user.NewProc("AdjustWindowRectEx").Call(uintptr(unsafe.Pointer(&r)), flags, 0, 0)
	width, height := uintptr(r.right-r.left), uintptr(r.bottom-r.top)
	title := wide("纸间 · 连接 iPad")
	ui.hwnd, _, _ = create.Call(0, uintptr(unsafe.Pointer(class.name)), uintptr(unsafe.Pointer(title)), flags, (sw-width)/2, (sh-height)/2, width, height, 0, 0, inst, 0)
	if ui.hwnd == 0 {
		return
	}
	for i, size := range []int{15, 27, 17, 16} {
		face, weight := "Microsoft YaHei UI", uintptr(400)
		if i == 1 || i == 2 {
			weight = 600
		}
		if i == 3 {
			face = "Consolas"
		}
		ui.fonts[i], _, _ = gdi.NewProc("CreateFontW").Call(-scale(size), 0, 0, 0, weight, 0, 0, 0, 1, 0, 0, 5, 0, uintptr(unsafe.Pointer(wide(face))))
	}
	ui.combo = makeControl("COMBOBOX", "", 0x203, 28, 170, 253, 220, 1)
	ui.refresh = makeControl("BUTTON", "刷新", 0, 287, 168, 72, 31, 2)
	ui.toggle = makeControl("BUTTON", "开启连接", 0, 28, 284, 331, 46, 3)
	ui.reveal = makeControl("BUTTON", "隐藏配对码", 0, 495, 418, 160, 32, 4)
	reloadIPs()
	show.Call(ui.hwnd, 5)
	var msg winMsg
	for {
		result, _, _ := user.NewProc("GetMessageW").Call(uintptr(unsafe.Pointer(&msg)), 0, 0, 0)
		if int32(result) <= 0 {
			break
		}
		if handled, _, _ := user.NewProc("IsDialogMessageW").Call(ui.hwnd, uintptr(unsafe.Pointer(&msg))); handled != 0 {
			continue
		}
		user.NewProc("TranslateMessage").Call(uintptr(unsafe.Pointer(&msg)))
		user.NewProc("DispatchMessageW").Call(uintptr(unsafe.Pointer(&msg)))
	}
	for _, font := range ui.fonts {
		gdi.NewProc("DeleteObject").Call(font)
	}
}
