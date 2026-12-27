import SwiftUI

struct DictationBar: View {
    let work:Workspace
    var body: some View {
        HStack(spacing:7) {
            RoundAction(title:"取消语音输入", icon:"xmark", id:"cancelDictation") { work.voice.end(in:work) }
            Image(systemName:"waveform").foregroundStyle(.blue)
                .symbolEffect(.variableColor.iterative, isActive:work.voice.recording)
            Text(work.voice.transcript.isEmpty ? (work.voice.recording ? "请说话…" : "正在转写…") : work.voice.transcript)
                .lineLimit(1...4).frame(maxWidth:.infinity,alignment:.leading).accessibilityIdentifier("dictationPreview")
            RoundAction(title:"转成文字",icon:"checkmark.circle.fill",id:"acceptDictation") { work.voice.finishInput() }
                .foregroundStyle(.blue).disabled(!work.voice.recording)
        }
    }
}

struct VoiceConversation: View {
    let work: Workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var voice: VoiceSession { work.voice }
    private var setupRequired: Bool {
        work.room.route == .local ? !voice.localAvailable :
            (work.host == nil || (work.room.route == .api && work.health?.api == false))
    }

    private var status: String {
        switch voice.phase {
        case .ready: setupRequired ? "选择对话方式" : "语音聊天"
        case .listening: "正在听"
        case .finishing: "正在转写"
        case .reviewing: "确认发送内容"
        case .waiting: work.approvals.isEmpty ? "正在思考" : "需要你的确认"
        case .speaking: "正在朗读"
        case .paused: "已暂停"
        case .failed: "语音已暂停"
        }
    }

    private var detail: String {
        if setupRequired && work.room.route == .local { return "Apple 设备端模型暂不可用。请在系统设置中检查 Apple 智能及语言支持。仍可在对话框中使用麦克风转写。" }
        if setupRequired { return "请先连接工作站，或切换到可用的设备端模型。" }
        switch work.room.route {
        case .codex: return "每轮转写后，确认才会把文字交给 Codex 执行。"
        case .api: return "此模式使用单独计费的 API，每轮发送前会请你确认。"
        case .local: return "停顿后自动将文字交给设备端模型。朗读结束后继续听。"
        case .chat: return "停顿后自动把文字发到已配对的工作站。朗读结束后继续听。"
        }
    }

    var body: some View {
        @Bindable var session = voice
        NavigationStack {
            VStack(spacing:18) {
                Spacer(minLength:0)
                ZStack {
                    Circle().fill(LinearGradient(colors:[.cyan.opacity(0.72),.blue,.indigo],startPoint:.topLeading,endPoint:.bottomTrailing))
                    Image(systemName:voice.phase == .speaking ? "speaker.wave.2.fill" : "waveform")
                        .font(.system(size:55,weight:.medium)).foregroundStyle(.white)
                        .symbolEffect(.variableColor.iterative, isActive:!reduceMotion && (voice.recording || voice.phase == .speaking))
                }.frame(width:142,height:142).accessibilityHidden(true)
                Text(status).font(.title.bold()).accessibilityIdentifier("voiceStatus")
                if voice.phase == .ready {
                    Text(detail).font(.body)
                    Text(voice.onDevice ? "当前语言使用设备端语音识别。" : "当前语言的识别可能将音频发送给 Apple。")
                        .font(.footnote).foregroundStyle(.secondary)
                } else if voice.phase == .reviewing {
                    TextField("转写结果",text:$session.transcript,axis:.vertical)
                        .lineLimit(1...5).textFieldStyle(.roundedBorder).multilineTextAlignment(.leading)
                } else {
                    ScrollView {
                        if !voice.transcript.isEmpty { Text(voice.transcript).font(.title3).textSelection(.enabled) }
                        if voice.phase == .waiting {
                            Text(work.room.lines.last?.text ?? "").foregroundStyle(.secondary)
                        } else if !voice.answer.isEmpty && voice.transcript.isEmpty {
                            Text(voice.answer).font(.title3).textSelection(.enabled)
                        }
                        if let issue = voice.issue { Text(issue).foregroundStyle(.secondary).padding(.top) }
                    }.frame(maxHeight:225)
                }
                if let approval = work.approvals.first { ApprovalBar(work:work,approval:approval) }
                Spacer(minLength:4)
                controls
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal,24).padding(.vertical,16).frame(maxWidth:630)
            .navigationTitle(work.room.route.title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement:.cancellationAction) {
                    Button("结束", systemImage:"xmark") { voice.end(in:work) }
                        .accessibilityIdentifier("endVoice")
                }
                ToolbarItem(placement:.primaryAction) {
                    Text(VoiceSession.languages.first(where: { $0.0 == voice.locale })?.1 ?? voice.locale)
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .interactiveDismissDisabled()
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing:16) {
            switch voice.phase {
            case .ready:
                if setupRequired {
                    Button(work.room.route == .local ? "查看设置" : "连接工作站",systemImage:"gearshape") {
                        work.voiceSetup = true
                        voice.end(in:work)
                    }.buttonStyle(.glassProminent).accessibilityIdentifier("voiceSetup")
                    if voice.localAvailable {
                        Button("设备端对话") { work.select(.local) }.buttonStyle(.glass)
                    }
                } else {
                    Button("开始对话",systemImage:"mic.fill") { voice.listen(in:work) }
                        .buttonStyle(.glassProminent).accessibilityIdentifier("voiceStart")
                }
            case .listening:
                Button("暂停",systemImage:"pause.fill") { voice.pause(in:work) }.buttonStyle(.glass)
                Button("说完了",systemImage:"checkmark") { voice.finishInput() }
                    .buttonStyle(.glassProminent).disabled(!voice.recording)
            case .finishing: ProgressView()
            case .reviewing:
                Button("重说") { voice.listen(in:work) }.buttonStyle(.glass)
                Button("发送",systemImage:"arrow.up") { voice.send(in:work) }
                    .buttonStyle(.glassProminent).disabled(voice.transcript.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            case .waiting:
                Button("停止生成",systemImage:"stop.fill") { voice.pause(in:work) }.buttonStyle(.glass)
            case .speaking:
                Button("暂停",systemImage:"pause.fill") { voice.pause(in:work) }.buttonStyle(.glass)
                Button("打断并说话",systemImage:"mic.fill") { voice.listen(in:work) }.buttonStyle(.glassProminent)
            case .failed, .paused:
                if !voice.transcript.isEmpty {
                    Button("放入草稿") { voice.end(in:work,keepInput:true) }.buttonStyle(.glass)
                } else if voice.phase == .failed, let url = URL(string:UIApplication.openSettingsURLString) {
                    Link("系统设置",destination:url)
                }
                Button("继续说话",systemImage:"mic.fill") { voice.listen(in:work) }.buttonStyle(.glassProminent)
            }
        }.controlSize(.large)
    }
}
