import Foundation

@main @MainActor struct VoiceSessionTests {
    private static var failures = 0
    private static var cases = 0
    private static var checks = 0

    private static func test(_ title: String, _ run: () -> Void) {
        let before = failures
        cases += 1
        run()
        print(failures == before ? "PASS" : "FAIL", title)
    }

    private static func expect(_ condition: Bool, _ line: Int = #line) {
        checks += 1
        if !condition {
            failures += 1
            print("  Failed assertion at VoiceSessionTests.swift:\(line)")
        }
    }

    static func main() {
        test("听写追加到草稿，重复点完成只收尾一次") {
            let w = Workspace(.codex), old = w.compose
            w.room.draft = "原稿"
            w.voice.begin(.dictation, in: w)
            expect(w.voice.recording && w.engine.inputs.last?.autoFinish == false)
            w.engine.inputs.last?.partial("进行中")
            expect(w.voice.transcript == "进行中" && w.room.draft == "原稿")
            w.voice.finishInput()
            w.voice.finishInput()
            expect(w.voice.phase == .finishing && w.engine.finishCount == 1)
            w.engine.recognize("  新文字\n")
            expect(w.voice.mode == .idle && w.voice.phase == .ready)
            expect(w.room.draft == "原稿 新文字" && w.saves == 1 && w.compose != old)
            expect(w.sent.isEmpty && !w.engine.isListening)
            w.engine.inputs.last?.complete(.success("重复回调"))
            expect(w.saves == 1 && w.room.draft == "原稿 新文字")
        }
        test("听写失败保留部分文字，取消后忽略迟到的结果") {
            let w = Workspace(.api)
            w.voice.begin(.dictation, in: w)
            w.engine.inputs.last?.partial("半句")
            w.engine.fail("录音中断")
            expect(w.voice.mode == .idle && w.warning == "录音中断")
            expect(w.room.draft == "半句" && w.saves == 1)
            w.voice.begin(.dictation, in: w)
            w.engine.inputs.last?.partial("不要")
            w.voice.end(in: w)
            w.engine.recognize("迟到")
            expect(w.sent.isEmpty && w.room.draft == "半句" && w.saves == 1)
        }
        test("忙碌时不进入语音，进入对话页不会自行收音") {
            let w = Workspace()
            w.activeID = "busy"
            w.voice.begin(.dictation, in: w)
            expect(w.voice.mode == .idle && w.engine.inputs.isEmpty)
            w.activeID = nil
            w.voice.begin(.conversation, in: w)
            w.voice.begin(.dictation, in: w)
            expect(w.voice.mode == .conversation && w.voice.phase == .ready && w.engine.inputs.isEmpty)
        }
        test("本地连续三轮，代码和画布标记只在朗读时替换") {
            let w = Workspace()
            w.room.draft = "保留"
            w.startConversation()
            expect(w.engine.inputs.last?.autoFinish == true && w.voice.recording)
            let answer = "实现\n```swift\nlet x = 4\n```\n[[canvas:12]]"
            w.engine.recognize(" 问题一 ")
            expect(w.voice.phase == .waiting && w.sent == ["问题一"])
            w.reply(answer)
            expect(w.voice.phase == .speaking && w.voice.answer == answer)
            let spoken = w.engine.outputs.last?.text ?? ""
            expect(spoken.contains("代码已保留") && spoken.contains("图片已放在画布中"))
            expect(!spoken.contains("let x") && !spoken.contains("[[canvas"))
            expect(w.engine.outputs.last?.locale == w.voice.locale)
            w.engine.finishSpeech()
            expect(w.voice.recording && w.engine.inputs.count == 2)
            w.engine.recognize("问题二")
            w.reply("直接回答")
            expect(w.engine.outputs.last?.text == "直接回答" && w.sent == ["问题一", "问题二"])
            w.engine.finishSpeech()
            expect(w.voice.recording && w.engine.inputs.count == 3 && w.room.draft == "保留")
            w.engine.recognize(" \n ")
            expect(w.voice.phase == .paused && w.sent.count == 2)
        }
        for route in [Workspace.Route.codex, .api] {
            test("\(route) 每轮确认，重说丢弃旧稿，只发送手动编辑的文本") {
                let w = Workspace(route)
                w.startConversation()
                w.engine.recognize("不要发送")
                expect(w.voice.phase == .reviewing && w.sent.isEmpty && !w.running)
                w.voice.listen(in: w)
                expect(w.voice.transcript.isEmpty && w.sent.isEmpty)
                w.engine.recognize("改之前")
                expect(w.voice.phase == .reviewing && w.sent.isEmpty)
                w.voice.transcript = "  "
                w.voice.send(in: w)
                expect(w.sent.isEmpty)
                w.voice.transcript = "  改之后 "
                w.voice.send(in: w)
                w.voice.send(in: w)
                expect(w.sent == ["改之后"] && w.voice.phase == .waiting)
                w.reply("远端回答")
                w.engine.finishSpeech()
                expect(w.voice.recording)
                w.engine.recognize("第二轮")
                expect(w.voice.phase == .reviewing && w.sent == ["改之后"])
                w.voice.end(in: w, keepInput: true)
                expect(w.room.draft == "第二轮" && w.sent.count == 1)
            }
        }
        test("打断朗读后旧播完回调不能覆盖新听写") {
            let w = Workspace()
            w.startConversation()
            w.engine.recognize("问题")
            w.reply("长回答")
            let stale = w.engine.outputs.last
            expect(w.engine.isSpeaking && stale != nil)
            w.voice.listen(in: w)
            w.engine.inputs.last?.partial("新问题")
            stale?.complete()
            expect(!w.engine.isSpeaking && w.voice.recording && w.engine.inputs.count == 2)
            expect(w.voice.transcript == "新问题")
            w.engine.recognize("新问题")
            w.reply("新回答")
            stale?.complete()
            expect(w.voice.phase == .speaking && w.engine.inputs.count == 2)
            w.voice.pause(in: w)
            w.engine.finishSpeech()
            expect(w.voice.phase == .paused && !w.voice.recording && w.engine.inputs.count == 2)
        }
        test("暂停收音或停止生成后，旧输入、旧回答不会恢复会话") {
            let w = Workspace()
            w.startConversation()
            let old = w.engine.inputs.last
            w.voice.pause(in: w)
            old?.partial("丢弃")
            old?.complete(.success("勿发"))
            expect(w.voice.phase == .paused && w.sent.isEmpty && !w.engine.isListening)
            w.voice.listen(in: w)
            w.engine.inputs.last?.partial("当前")
            old?.complete(.failure(TestError("过期错误")))
            expect(w.voice.transcript == "当前" && w.voice.issue == nil)
            w.engine.recognize("当前")
            let obsoleteID = w.activeID ?? ""
            w.voice.pause(in: w)
            expect(w.stops == 1 && !w.running && w.voice.phase == .paused)
            expect(w.engine.outputs.isEmpty && w.voice.issue == nil)
            w.voice.listen(in: w)
            w.engine.recognize("继续")
            w.voice.didFinish(obsoleteID, in: w)
            expect(w.voice.phase == .waiting && w.engine.outputs.isEmpty)
            w.reply("有效回答")
            expect(w.engine.outputs.last?.text == "有效回答")
        }
        for state in [UIApplication.State.inactive, .background] {
            test("\(state) 播放结束不再收音，进入后台后迟到的回调无效") {
                let w = Workspace()
                w.startConversation()
                w.engine.recognize("正常")
                w.reply("收到")
                UIApplication.shared.applicationState = state
                w.engine.finishSpeech()
                expect(w.voice.phase == .paused && w.engine.inputs.count == 1 && !w.engine.isListening)
                w.voice.end(in: w, keepInput: true)
                UIApplication.shared.applicationState = .active
                w.engine.finishSpeech()
                expect(w.voice.mode == .idle && w.engine.inputs.count == 1)
            }
        }
        test("结束会话后旧请求返回，即使开始新会话也不能朗读旧回答") {
            let w = Workspace()
            w.startConversation()
            w.engine.recognize("后台等待")
            let retired = w.activeID ?? ""
            UIApplication.shared.applicationState = .background
            w.voice.end(in: w, keepInput: true)
            w.reply("旧回答")
            expect(w.room.draft.isEmpty && w.voice.mode == .idle && w.engine.outputs.isEmpty)
            UIApplication.shared.applicationState = .active
            w.startConversation()
            w.voice.didFinish(retired, in: w)
            expect(w.voice.recording && w.engine.inputs.count == 2 && w.engine.outputs.isEmpty)
        }
        test("切换会话时迟到的听写不会写入新草稿") {
            let w = Workspace()
            w.voice.begin(.dictation, in: w)
            w.engine.inputs.last?.partial("上一间")
            w.room = Workspace.Room()
            w.engine.recognize("上一间完成")
            w.voice.end(in: w, keepInput: true)
            expect(w.room.draft.isEmpty && w.sent.isEmpty && w.saves == 0)
        }
        test("语音识别、远端发送、助手回复和朗读失败后不自动重启") {
            let w = Workspace()
            w.startConversation()
            w.engine.fail("未授权")
            expect(w.voice.phase == .failed && w.voice.issue == "未授权" && w.sent.isEmpty)
            w.voice.listen(in: w)
            w.sendError = "暂不可用"
            w.engine.recognize("请求")
            expect(w.voice.phase == .failed && w.voice.issue == "暂不可用" && !w.running)
            w.voice.listen(in: w)
            w.sendError = nil
            w.engine.recognize("重试")
            w.reply("模型失败", failed: true)
            expect(w.voice.phase == .failed && w.voice.issue == "模型失败" && w.engine.outputs.isEmpty)
            w.voice.listen(in: w)
            w.engine.recognize("再试")
            w.reply("合法回答")
            w.engine.finishSpeech(error: "朗读失败")
            expect(w.voice.phase == .failed && w.voice.issue == "朗读失败")
            expect(w.engine.inputs.count == 4 && !w.engine.isListening)
        }
        test("空回答暂停，不自动收音") {
            let w = Workspace()
            w.startConversation()
            w.engine.recognize("问")
            w.reply("")
            expect(w.voice.phase == .paused && w.engine.outputs.isEmpty && w.engine.inputs.count == 1)
        }
        test("只有空白的回复也应暂停，不能立即重开收音") {
            let w = Workspace()
            w.startConversation()
            w.engine.recognize("换行")
            w.reply(" \n\t ")
            expect(w.voice.phase == .paused && w.engine.outputs.isEmpty && w.engine.inputs.count == 1)
        }
        print("\(cases) cases, \(checks) checks, \(failures) failures")
        if failures != 0 { exit(1) }
    }
}
