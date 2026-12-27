import SwiftUI

/// The same pairing form serves the settings sheet and the device directory.
/// Never put an existing device's bearer credential into another address form.
struct ConnectionSection: View {
    let work: Workspace
    var paired: ((Host) -> Void)?
    @State private var form = Host()
    @State private var scan = false
    @State private var manual = false
    @State private var busy = false
    @State private var message = ""
    @State private var replace = false
    @State private var officialLink: URL?
    @State private var operation: Task<Void,Never>?

    var body: some View {
        Section {
            Button { scan = true } label: {
                Label("扫描电脑配对码",systemImage:"qrcode.viewfinder")
            }.accessibilityIdentifier("scanWorkstation")
            if !form.isRelay {
              DisclosureGroup("手动输入连接信息",isExpanded:$manual) {
                TextField("电脑名称（可选）",text:Binding(get:{form.name ?? ""},set:{form.name = $0}))
                TextField("wss://电脑地址:8788",text:$form.url)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityLabel("电脑地址")
                SecureField("专用连接码",text:$form.token).textInputAutocapitalization(.never)
                TextField("证书 SHA-256 指纹",text:$form.pin,axis:.vertical)
                    .font(.system(.footnote,design:.monospaced)).autocorrectionDisabled()
                    .textInputAutocapitalization(.never).lineLimit(1...4)
                Text("直连使用 wss:// 和 App Server 专用连接码。旧工作站使用 https://。请勿填写 OpenAI API Key 或 ChatGPT 账号密码。")
                    .font(.footnote).foregroundStyle(.secondary)
              }
            } else if let code = form.approvalCode {
                Label("公网连接 · 需电脑批准",systemImage:"lock.shield")
                LabeledContent("本机核对码") {
                    Text(String(code.prefix(5)) + " " + String(code.suffix(5)))
                        .font(.system(.headline,design:.monospaced)).textSelection(.disabled)
                }
                Text("核对下方电脑指纹，点「验证并保存」。请在 35 秒内确认电脑显示的核对码与这里一致。").font(.footnote).foregroundStyle(.secondary)
                Button("取消公网配对") { form = Host();message = "" }
            }
            if !form.url.isEmpty || manual {
                if !form.url.isEmpty && !manual {
                    LabeledContent(form.name ?? "电脑",value:form.url)
                    Text(form.pin).font(.system(.caption,design:.monospaced))
                        .foregroundStyle(.secondary).textSelection(.enabled)
                }
                Button {
                    do {
                        let value = try form.normalized()
                        if work.computers.contains(where:{ $0.pairingKey == value.pairingKey && $0.pin != value.pin }) {
                            replace = true
                        } else { connect(value) }
                    } catch { message = error.localizedDescription }
                } label: {
                    HStack { Text("验证并保存"); Spacer(); if busy { ProgressView() } }
                }.disabled(form.url.isEmpty || form.token.isEmpty).accessibilityIdentifier("verifyHost")
            }
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(.secondary) }
            if let officialLink {
                Button("在官方 ChatGPT 中打开",systemImage:"arrow.up.forward.app") {
                    UIApplication.shared.open(officialLink,options:[.universalLinksOnly:true]) { ok in
                        self.officialLink = nil
                        if !ok { message = "请用系统相机重新扫描，在官方 ChatGPT 中完成授权。" }
                    }
                }
            }
        } header: { Text("添加电脑") } footer: {
            Text("只扫描自己电脑上纸间生成的码，核对地址和证书指纹。配对凭据仅保存在此 iPad 的钥匙串。")
        }
        .disabled(busy || !work.canSwitchComputer)
        .sheet(isPresented:$scan) {
            PairingScanner { payload in
                form = Host()
                officialLink = nil
                manual = false
                switch PairingCode.parse(payload) {
                case .workstation(let host):
                    form = host
                    message = host.isRelay ? "公网模式会经第三方中继转发加密数据。配对码和核对码请勿分享。" : (host.isDirect ? "Codex 直连将读取此电脑的项目和任务。请核对后确认。" : "兼容工作站仅提供选定的工程。请核对后确认。")
                case .chatGPT(let url):
                    message = "这是 ChatGPT 官方远程授权码。纸间使用电脑上「Codex 直连」启动器生成的配对码。"
                    officialLink = url
                case .unsupported:
                    message = "未识别为纸间配对码。ChatGPT 的远程控制码请用系统相机扫描。"
                }
            }
        }
        .confirmationDialog("电脑的连接证书已更换",isPresented:$replace,titleVisibility:.visible) {
            if form.isDirect {
                Button("已核对是原电脑，保留任务和画布关联") {
                    if let value = try? form.normalized() { connect(value,sameComputer:true) }
                }
            }
            Button(form.isDirect ? "作为另一台电脑重新连接" : "已核对新指纹，替换此连接",role:.destructive) {
                if let value = try? form.normalized() { connect(value) }
            }
            Button("取消",role:.cancel) {}
        } message: {
            Text("请对照电脑终端核实新指纹。只有同一台电脑、同一账号才能保留关联。作为新电脑连接时，旧记录仍在 iPad 上。")
        }
        .onDisappear { operation?.cancel() }
    }

    private func connect(_ computer: Host, sameComputer:Bool = false) {
        busy = true
        message = computer.isRelay ? "等待 Windows 确认本机核对码…" : ""
        operation = Task {
            defer { busy = false }
            do {
                let health = try await BridgeClient(computer).health()
                try Task.checkCancellation()
                guard health.ok else { throw AppIssue("主机还未就绪。") }
                try work.remember(computer,sameComputer:sameComputer)
                if work.host?.id == computer.id { work.health = health }
                message = "已连接 \(computer.displayName) · \(health.project)"
                form = Host()
                manual = false
                officialLink = nil
                paired?(computer)
            } catch {
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }
}
