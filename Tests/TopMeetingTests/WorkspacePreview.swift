import AppKit
import SwiftUI
import Vision
@main struct WorkspacePreview {
    @MainActor static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.applicationIconImage = NSImage(contentsOfFile:FileManager.default.currentDirectoryPath+"/apps/windows/src/logo.png")
        let directoryUI = CommandLine.arguments.first(where:{ $0.hasPrefix("directory-") })
        let minimal = CommandLine.arguments.contains("minimal-journey")
        let silver = CommandLine.arguments.first(where:{ $0.hasPrefix("silver-") })
        let agentNotes = CommandLine.arguments.first(where:{ $0.hasPrefix("agent-") })
        MeetingStyle.applyAppearance()
        let picker = CommandLine.arguments.contains("picker")
        let extensions = CommandLine.arguments.contains("extensions")
        let settings = extensions || CommandLine.arguments.contains("settings")
        let people = CommandLine.arguments.contains("people")
        let correction = CommandLine.arguments.contains("correction")
        let width: CGFloat = silver != nil || directoryUI != nil || minimal ? (CommandLine.arguments.contains("compact") ? 830 : 1080) : picker ? 1100 : settings ? 760 : people ? 660 : correction ? 550 : (CommandLine.arguments.contains("compact") ? 1080 : 1380)
        let height: CGFloat = silver != nil || directoryUI != nil || minimal ? 720 : picker ? 380 : settings ? 640 : people ? 590 : correction ? 330 : 880
        let store = MeetingStore(root:FileManager.default.temporaryDirectory.appendingPathComponent("topmeeting-preview-"+UUID().uuidString),reviewResources:nil,
                                 speechCapture:minimal ? ReadingWorkspaceChecks.SilentCapture() : nil)
        store.interfaceLanguage = ProcessInfo.processInfo.environment["TOPMEETING_UI_LANGUAGE"] ?? "zh-Hans"
        store.base = ""; store.token = ""; store.feishuAutoSync = false; store.documentAutomatic = [:]
        var meeting = Meeting(); meeting.title = "产品体验优化讨论 · 示例"; meeting.duration = 1842
        meeting.lines = [
            Line(time:12,speaker:"林悦",text:"今天我们先对齐会议助手的核心体验。实时字幕要清楚，完整发言进入实录后再修改，开会时尽量减少操作。"),
            Line(time:48,speaker:"陈晨",text:"我建议把说话人的标记做得更直接。第一次识别出说话人，点击就能填名字，之后同一个人的发言都同步显示姓名。"),
            Line(time:92,speaker:"林悦",text:"总结按需更新就可以，不要反复处理已经总结过的内容。结束会议后，再生成一份完整的纪要。"),
            Line(time:138,speaker:"周宁",text:"那我们今天先完成界面和交互的调整，明天用实际会议录音一起验收。负责人和时间都记到待办里。")]
        meeting.notes = "## 核心摘要\n围绕实时聆听、说话人标记与会后总结，优化多人会议的完整体验。\n\n## 已明确决策\n- 完整发言定稿后进入实录。[00:12]\n- 点击说话人即可直接修改姓名。[00:48]\n- 会中按需更新，结束后生成完整总结。[01:32]\n\n## 行动待办\n- 完成界面与交互调整。负责人：待确认；时间：今天。[02:18]\n- 使用实际录音验收。负责人：待确认；时间：明天。[02:18]"
        meeting.summaryState = "complete"
        if CommandLine.arguments.contains("note-source") {
            let timeline = NoteTimeline(meeting)
            precondition(NoteSource(text:"Decision [00:12]").flatMap { timeline.lineID(at:$0.time) } == meeting.lines[0].id)
            precondition(NoteSource(text:"Decision [00:48–01:32]").flatMap { timeline.lineID(at:$0.time) } == meeting.lines[1].id)
            precondition(NoteSource(text:"Decision [00:01:32]").flatMap { timeline.lineID(at:$0.time) } == meeting.lines[2].id)
            precondition(NoteSource(text:"No match [59:59]").flatMap { timeline.lineID(at:$0.time) } == nil)
            precondition(NoteSource(text:"Invalid [01:62]") == nil && NoteSource(text:"[link](https://example.com)") == nil)
            precondition(NoteSource(text:"Reversed [01:32–00:48]") == nil)
        }
        if CommandLine.arguments.contains("overlap") {
            // Synthetic UI fixture. The source audio acceptance tests use separate recordings.
            meeting.lines[1].words = [SpeechWord(text:meeting.lines[1].text,start:48,end:56)]
            meeting.overlapPassages = [OverlapPassage(start:51,end:54,tracks:[
                OverlapTrack(text:"第一次就可以直接标记。",speakerID:nil,label:"陈晨",clip:nil),
                OverlapTrack(text:"我来负责整理。",speakerID:nil,label:nil,clip:nil)
            ])]
        }
        let sourceClick = CommandLine.arguments.contains("source-click")
        if sourceClick {
            for index in 1...60 {
                meeting.lines.append(Line(time:150+Double(index*10),speaker:"陈晨",text:"测试实录段落 " + String(index)))
            }
            meeting.lines[meeting.lines.count - 1].text = "Navigation target Switzerland"
            meeting.notes = "## Decision\nJump to source [12:30]"
        }
        var older = Meeting(); older.title = "项目进度同步 · 示例"; older.date = Date().addingTimeInterval(-86400)
        var last = Meeting(); last.title = "本周计划讨论 · 示例"; last.date = Date().addingTimeInterval(-172800)
        if CommandLine.arguments.contains("first-meeting") {
            meeting = Meeting(); meeting.title = "新会议"
        } else if CommandLine.arguments.contains("after-recording") {
            meeting.audioPath = "/preview/synthetic.caf"
            store.documentLabels = [:]; store.feishuReady = false
        }
        if minimal { store.voiceProfiles = [VoiceProfile(id:"person-chen",name:"陈敏",seconds:10)] }
        if let silver { SilverWorkspaceChecks.configure(&meeting,store:store,mode:silver) }
        if let agentNotes { AgentNotesChecks.configure(&meeting,store:store,mode:agentNotes) }
        if minimal && agentNotes == "agent-rich" {
            meeting.title = "会议室远场收音 · 发布评审"
            meeting.lines = [
                Line(time:12,speaker:"林悦",text:"周五是否发布，先看会议室另一端能不能听清。我来整理窗边和白板旁的两段原音。"),
                Line(time:48,speaker:"陈晨",text:"我用两台电脑听同一段。窗边的人离麦克风远，重点听一句话最后几个字有没有丢。"),
                Line(time:92,speaker:"林悦",text:"白板旁那段还要听两个人同时说的时候，第二个人的话能不能分清。"),
                Line(time:138,speaker:"周宁",text:"先请真正开会的人听一遍，再决定能不能发。两段分别记结果，周五一起看。")
            ]
            meeting.notes = """
            周五是否发布，取决于本轮会议室原音复听结果。[00:12]

            ## 两段原音，两个验收点

            | 位置 | 要听清的内容 |
            | :--- | :--- |
            | 窗边 | 距离麦克风远时，句末的字是否保留。[00:48] |
            | 白板旁 | 两人同时发言时，能否听出第二个人说了什么。[01:32] |

            ## 周五前的安排

            - **林悦** 整理两个位置的原音。[00:12]
            - **陈晨** 用两台电脑复听同一段，记录差异。[00:48]

            > 周宁建议先请实际参会者复听，再一起做发布决定。[02:18]
            """
        }
        store.meetings = [meeting,older,last]; store.selected = meeting.id
        if directoryUI != nil { LibraryWorkspaceChecks.configure(store) }
        store.voiceReady = true; store.voiceStatus = "说话人识别已就绪"
        let root: AnyView
        if picker {
            root = AnyView(HStack(alignment:.top,spacing:20) {
                VStack(alignment:.leading,spacing:16) {
                    Text("输入前").font(.headline)
                    SpeakerPickerMenu(query:.constant(""),people:[],currentID:"guest",select:{ _ in },add:{ _ in })
                }
                VStack(alignment:.leading,spacing:16) {
                    Text("添加姓名").font(.headline)
                    SpeakerPickerMenu(query:.constant("张三"),people:[],currentID:"guest",select:{ _ in },add:{ _ in })
                }
                VStack(alignment:.leading,spacing:16) {
                    Text("匹配已有人员").font(.headline)
                    SpeakerPickerMenu(query:.constant("蔡"),people:[VoiceProfile(id:"cai",name:"蔡总",seconds:0)],currentID:"guest",select:{ _ in },add:{ _ in })
                }
            }.padding(24).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading).background(MeetingStyle.surface))
        } else if settings {
            store.settingsTab = extensions ? "extensions" : "general"
            root = AnyView(ConnectionSettings().environmentObject(store))
        } else if people { root = AnyView(SpeakerPeopleView().environmentObject(store)) }
        else if correction { root = AnyView(LineEditor(line:meeting.lines[0]) { _,_ in }) }
        else { root = AnyView(Workspace().environmentObject(store)) }
        let host = NSHostingView(rootView:root.environment(\.locale,Locale(identifier:store.interfaceLanguage)))
        let rect = NSRect(x:0,y:0,width:width,height:height)
        let window: NSWindow = silver != nil || directoryUI != nil || minimal
            ? NSWindow(contentRect:rect,styleMask:[.titled,.closable],backing:.buffered,defer:false)
            : NSPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        window.contentView = host; window.center()
        if silver != nil || directoryUI != nil || minimal { app.setActivationPolicy(.regular); app.activate(ignoringOtherApps:true); window.makeKeyAndOrderFront(nil) }
        window.orderFrontRegardless()
        Task { @MainActor in
            try? await Task.sleep(for:.milliseconds(1500))
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in:host.bounds) else { fatalError("No bitmap") }
            host.cacheDisplay(in:host.bounds,to:bitmap)
            let target = CommandLine.arguments[1]
            try! bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:target))
            if minimal { await ReadingWorkspaceChecks.run(store:store,window:window,host:host,target:URL(fileURLWithPath:target)) }
            if agentNotes == "agent-reconnect" { await AgentNotesChecks.verifyReconnect(store:store,window:window,host:host,at:URL(fileURLWithPath:target)) }
            if sourceClick { await verifySourceClick(in:window,host:host,bitmap:bitmap); try! bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:target)) }
            if let directoryUI { await LibraryWorkspaceChecks.run(directoryUI,store:store,host:host,window:window,target:URL(fileURLWithPath:target)) }
            if let silver { await SilverWorkspaceChecks.run(mode:silver,store:store,host:host,window:window,target:URL(fileURLWithPath:target)) }
            print("Rendered",Int(host.bounds.width),Int(host.bounds.height),target)
            window.orderOut(nil); try? FileManager.default.removeItem(at:store.directory); Darwin.exit(0)
        }
        app.run()
    }
    /// Click a citation in the actual NSPanel and verify that a distant source
    /// becomes visible. Vision reads the local rendered image only.
    @MainActor private static func verifySourceClick(in window: NSWindow, host: NSView, bitmap: NSBitmapImageRep) async {
        // In this fixture the inline timestamp is the sole accent-colored text
        // in the upper document body. Scan the rendered glyphs so OCR does not
        // mistake Chinese/English text adjacent to the brackets for the link.
        let w = bitmap.pixelsWide, h = bitmap.pixelsHigh
        var bounds = CGRect.null
        for y in stride(from:Int(Double(h)*0.16),to:Int(Double(h)*0.60),by:2) {
            for x in stride(from:Int(Double(w)*0.26),to:Int(Double(w)*0.88),by:2) {
                guard let color = bitmap.colorAt(x:x,y:y)?.usingColorSpace(.sRGB) else { continue }
                if color.blueComponent - color.redComponent > 0.4 && color.blueComponent - color.greenComponent > 0.28 {
                    bounds = bounds.union(CGRect(x:x,y:y,width:1,height:1))
                }
            }
        }
        precondition(!bounds.isNull,"Missing inline citation glyphs")
        func targetIsVisible(_ view:NSView) -> Bool {
            if let line = view as? CorrectionTextView, line.string.contains("Switzerland") { return !line.visibleRect.isEmpty }
            return view.subviews.contains(where:targetIsVisible)
        }
        precondition(!targetIsVisible(host),"The test target should start outside the viewport")
        let point = NSPoint(x:bounds.midX*host.bounds.width/CGFloat(w),y:(1-bounds.midY/CGFloat(h))*host.bounds.height)
        for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
            let event = NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                                           windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
            window.sendEvent(event)
        }
        try? await Task.sleep(for:.milliseconds(850))
        host.layoutSubtreeIfNeeded()
        host.cacheDisplay(in:host.bounds,to:bitmap)
        precondition(targetIsVisible(host),"The clicked source is still offscreen")
        print("PASS: native citation click revealed the referenced transcript passage")
    }

}
