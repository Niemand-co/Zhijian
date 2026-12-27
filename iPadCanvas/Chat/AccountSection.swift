import SwiftUI

struct AccountSection: View {
    let work: Workspace
    @State private var loading = false
    @State private var problem: String?
    @State private var refresh = UUID()
    var body: some View {
        Section {
            if work.host != nil {
                if let account = work.account {
                    LabeledContent("主机登录",value:account.displayName)
                    if let hint = account.emailHint { LabeledContent("账号",value:hint) }
                    if let windows = account.windows {
                        ForEach(Array(windows.enumerated()),id:\.offset) { _, usage in
                            VStack(alignment:.leading,spacing:6) {
                                LabeledContent(usage.label,value:"已用 \(usage.usedPercent.formatted(.number.precision(.fractionLength(0...1))))%")
                                ProgressView(value:min(100,max(0,usage.usedPercent)),total:100)
                                if let time = usage.resetsAt {
                                    Text("重置时间  \(Date(timeIntervalSince1970:time).formatted(date:.abbreviated,time:.shortened))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    if account.auth == "chatgpt" && account.windows?.isEmpty != false {
                        Text("主机未返回额度数据，可在 ChatGPT 的「设置 → 用量」中查看。")
                    }
                    if account.auth == "none" {
                        Text("请在电脑上运行 codex login，选择使用 ChatGPT 登录后刷新。")
                    }
                }
                if let problem { Text(problem).font(.callout).foregroundStyle(.secondary) }
                Button { refresh = UUID() } label: {
                    HStack {
                        Label("刷新主机账号与用量",systemImage:"arrow.clockwise")
                        if loading { Spacer(); ProgressView() }
                    }
                }.disabled(loading)
            } else {
                Label("尚未连接工作站",systemImage:"desktopcomputer")
                Text("工作站对话与远端任务使用电脑上 Codex 的账号。在电脑上运行 codex login 并选择 ChatGPT 登录，再配对纸间。")
                    .font(.callout)
            }
            Link("在 ChatGPT 管理用量",destination:URL(string:"https://chatgpt.com/settings/usage")!)
        } header: { Text("工作站账号与用量") } footer: {
            Text("主机用 ChatGPT 登录时，按该账号的 Codex 额度与点数规则计算。设备端模型不消耗此额度。单独选择 OpenAI API 时按 API 计费。")
        }
        .task(id:RefreshKey(host:work.host,refresh:refresh)) {
            problem = nil
            guard let host = work.host else { loading = false; return }
            loading = true
            defer { if !Task.isCancelled { loading = false } }
            do {
                let info = try await BridgeClient(host).account()
                guard !Task.isCancelled, host == work.host else { return }
                work.account = info
            } catch {
                guard !Task.isCancelled, host == work.host else { return }
                work.account = nil
                problem = "无法读取主机账号。请确认工作站在线，且已重启更新后的服务。"
            }
        }
    }
    private struct RefreshKey: Equatable {
        let host: Host?
        let refresh: UUID
    }
}
