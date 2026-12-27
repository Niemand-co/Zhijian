import AppKit
import CoreImage

// The bridge sends one JSON line over a private pipe. It keeps that pipe open
// for the life of the service. No pairing data goes in a filename or argument.
struct Pairing: Decodable {
    let type: String
    let url: String
    let token: String
    let pin: String
}

func renderQR(_ bytes: Data, context: CIContext) -> CGImage {
    guard let filter = CIFilter(name: "CIQRCodeGenerator") else { exit(21) }
    filter.setValue(bytes, forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    guard let source = filter.outputImage else { exit(22) }
    guard let modules = context.createCGImage(source, from: source.extent),
          modules.width == modules.height else { exit(23) }

    // Four quiet modules on every side. Use whole pixels and an opaque white
    // background, independent of Terminal fonts and the system appearance.
    let width = modules.width + 8
    let scale = max(3, 360 / width)
    let size = width * scale
    guard let canvas = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                 bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                 bitmapInfo: CGImageAlphaInfo.none.rawValue) else { exit(24) }
    let bounds = CGRect(x: 0, y: 0, width: size, height: size)
    canvas.setFillColor(gray: 1, alpha: 1)
    canvas.fill(bounds)
    canvas.interpolationQuality = .none
    canvas.draw(modules, in: bounds.insetBy(dx: CGFloat(4 * scale), dy: CGFloat(4 * scale)))
    guard let result = canvas.makeImage() else { exit(25) }
    return result
}

guard let line = readLine(), let payload = line.data(using: .utf8),
      let pairing = try? JSONDecoder().decode(Pairing.self, from: payload),
      ((pairing.type == "zhijian-pairing-v1" && pairing.url.hasPrefix("https://")) ||
       (pairing.type == "zhijian-codex-v1" && pairing.url.hasPrefix("wss://"))),
      !pairing.token.isEmpty, pairing.pin.count == 64 else { exit(1) }
let direct = pairing.type == "zhijian-codex-v1"
let context = CIContext(options: [.useSoftwareRenderer: true])
let code = renderQR(payload, context: context)

// Exercise the exact displayed raster before initializing NSApplication.
if CommandLine.arguments.dropFirst().first == "--verify" {
    let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: context,
                              options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
    guard let result = detector?.features(in: CIImage(cgImage: code)).first as? CIQRCodeFeature,
          result.messageString == line else { exit(3) }
    print("OK")
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable],
                      backing: .buffered, defer: false)
window.title = direct ? "纸间 · Codex 直连" : "纸间 · 工作站配对"
window.isRestorable = false
window.isReleasedWhenClosed = false
let stack = NSStackView()
stack.orientation = .vertical
stack.alignment = .centerX
stack.spacing = 12
stack.edgeInsets = NSEdgeInsets(top: 24, left: 32, bottom: 24, right: 32)
func label(_ text: String, font: NSFont, color: NSColor = .labelColor) {
    let field = NSTextField(labelWithString: text)
    field.font = font
    field.textColor = color
    field.alignment = .center
    stack.addArrangedSubview(field)
}
label(direct ? "连接这台电脑的 Codex" : "连接纸间工作站", font: .systemFont(ofSize: 24, weight: .semibold))
label(direct ? "仅用自己的 iPad 扫码。此码可访问完整 Codex。" :
    "在 iPad 的「纸间」设置中点「扫描纸间工作站码」", font: .systemFont(ofSize: 15))
let qr = NSImageView()
qr.image = NSImage(cgImage: code, size: NSSize(width: code.width, height: code.height))
qr.imageScaling = .scaleNone
qr.widthAnchor.constraint(equalToConstant: CGFloat(code.width)).isActive = true
qr.heightAnchor.constraint(equalToConstant: CGFloat(code.height)).isActive = true
qr.setAccessibilityLabel(direct ? "纸间 Codex 直连二维码" : "纸间工作站配对二维码")
stack.addArrangedSubview(qr)
label(pairing.url, font: .monospacedSystemFont(ofSize: 14, weight: .medium))
label("扫码后核对地址，点「验证并保存」。请勿分享此码。", font: .systemFont(ofSize: 14))
label(direct ? "关闭二维码后连接仍然有效。在终端按 Control-C 结束。" :
    "关闭此窗口后工作站仍会运行，请保持终端开启。", font: .systemFont(ofSize: 13),
      color: .secondaryLabelColor)
let closeButton = NSButton(title: "关闭二维码", target: window, action: #selector(NSWindow.performClose(_:)))
closeButton.bezelStyle = .rounded
stack.addArrangedSubview(closeButton)

window.setContentSize(stack.fittingSize)
window.contentView = stack
window.center()
let observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification,
                                                      object: window, queue: .main) { _ in exit(0) }
FileHandle.standardInput.readabilityHandler = { pipe in
    let command = pipe.availableData
    if command.isEmpty { exit(0) }
    DispatchQueue.main.async {
        window.deminiaturize(nil)
        window.makeKeyAndOrderFront(nil)
        app.activate(ignoringOtherApps: true)
    }
}
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
app.run()
