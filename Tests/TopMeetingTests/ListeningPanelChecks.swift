import AppKit
import SwiftUI
func clock(_ seconds: Double) -> String { String(format:"%02d:%02d",Int(seconds)/60,Int(seconds)%60) }
@MainActor final class MeetingStore: ObservableObject {
    @Published var listeningSpeaker = "说话人 1"
    @Published var recording = false
    @Published var recordingPaused = false
    @Published var ending = false
    @Published var elapsed: Double = 183
    @Published var inputLevels: [Double] = (0..<28).map { -60 + Double(($0 * 11) % 40) }
    func toggleRecordingPause() { recordingPaused.toggle() }
    var ends = 0
    func toggleRecording() { ends += 1; ending = true }
    @Published var liveCaption = "这是一段测试字幕，检查可拖动区域。"
    @Published var inputLevel = -36.0
}
@main struct ListeningPanelChecks {
    private static func fail(_ message:String, line:UInt = #line) -> Never {
        FileHandle.standardError.write(Data("HUD_CHECK_FAILED at line \(line): \(message)\n".utf8))
        Darwin.exit(1)
    }
    private static func check(_ condition:@autoclosure () -> Bool,_ message:String = "Unexpected result",line:UInt = #line) {
        if !condition() { fail(message,line:line) }
    }
    @MainActor static func main() {
        let app = NSApplication.shared
        app.appearance = NSAppearance(named:.aqua)
        app.setActivationPolicy(.regular)
        if CommandLine.arguments.contains("--foreground-peer") {
            // LaunchServices owns the parent process when this fixture is opened as a bundle.
            let arguments = CommandLine.arguments.dropFirst().drop(while:{ $0 != "--foreground-peer" }).dropFirst()
            let parent: Int32
            if arguments.count == 2, let first = arguments.first, let pid = Int32(first) { parent = pid }
            else { parent = getppid() }
            guard let path = arguments.last else { fail("Missing focus request path") }
            let request = URL(fileURLWithPath:path)
            let window = NSWindow(contentRect:.init(x:20,y:20,width:210,height:90),styleMask:.titled,backing:.buffered,defer:false)
            window.title = "TopMeeting · focus fixture"; window.isReleasedWhenClosed = false
            window.makeKeyAndOrderFront(nil)
            _ = Timer.scheduledTimer(withTimeInterval:0.3,repeats:true) { _ in
                if kill(parent,0) < 0 { Darwin.exit(0) }
                if FileManager.default.fileExists(atPath:request.path), let target = NSRunningApplication(processIdentifier:parent) {
                    try? FileManager.default.removeItem(at:request)
                    app.yieldActivation(to:target); _ = target.activate(options:[])
                }
            }
            withExtendedLifetime(window) { app.run() }
            return
        }
        Task { @MainActor in await run(app); Darwin.exit(0) }
        app.run()
    }
    @MainActor static func run(_ app:NSApplication) async {
        let main = NSWindow(contentRect:NSRect(x:90,y:110,width:490,height:240),styleMask:[.titled,.closable,.miniaturizable],backing:.buffered,defer:false)
        main.isReleasedWhenClosed = false; main.title = "TopMeeting · isolated HUD test"
        func settle(_ time:TimeInterval = 0.25) async { try? await Task.sleep(for:.seconds(time)) }
        func present() {
            if main.isMiniaturized { main.deminiaturize(nil) }
            main.makeKeyAndOrderFront(nil); app.activate(ignoringOtherApps:true)
        }
        present(); await settle()
        check(app.isActive && main.isVisible,"Test window did not activate")

        let short = "先确认联调的时间。"
        check(ListeningCaption.line(short,width:230) == short)
        let long = "第一项先处理客户端的本地录音和多人发言，然后开始联调"
        let page = ListeningCaption.line(long,width:162)
        check(page.count < long.count && long.hasSuffix(page))
        check(ListeningCaption.line(long+"。",width:162).hasPrefix(page),"Stable caption shifted for each new character")
        check(ListeningCaption.line("第一段\n中文🌏第二段",width:200) == "中文🌏第二段")
        let silence = Array(repeating:-82.0,count:28)
        check(ListeningActivity.strength(silence) == 0)
        check(ListeningActivity.strength(Array(repeating:-48.0,count:28)) == 0,"Steady room noise should have a neutral border")
        check(ListeningActivity.strength(silence + [-61,-62]) > 0,"Quiet voice must light the edge")
        check(ListeningActivity.strength(silence + [-24,-31]) > ListeningActivity.strength(silence + [-61,-62]))
        check(ListeningActivity.strength(silence + [-25,-80,-82]) == 0)
        check(ListeningActivity.strength([.nan,.infinity]) == 0)
        let store = MeetingStore(), controller = ListeningPanelController()
        var opened = 0
        controller.observeWorkspace(main)
        controller.connect(store,showMain:{ opened += 1; present() })

        guard let panel = app.windows.first(where:{ $0.title == "TopMeeting 实时聆听" }) else { fail("Listening panel missing") }
        check(panel.frame.size == NSSize(width:352,height:80))
        check(panel.level == .floating && !panel.hidesOnDeactivate)
        check(panel.collectionBehavior.contains(.canJoinAllSpaces))
        store.recording = true
        check(!panel.isVisible,"A separate listening window was visible beside the main workspace")
        guard let host = panel.contentView else { fail("Listening content missing") }
        host.layoutSubtreeIfNeeded()
        let buttons = host.subviews.compactMap { $0 as? NSButton }
        guard let button = buttons.first(where:{ $0.accessibilityIdentifier() == "meeting.pause" }) else { fail("Missing pause button") }
        guard let end = buttons.first(where:{ $0.accessibilityIdentifier() == "meeting.end" }) else { fail("Missing end button") }
        guard let restore = buttons.first(where:{ $0.accessibilityIdentifier() == "meeting.restore" }) else { fail("Missing restore button") }
        check(!restore.isHidden)
        check(end.accessibilityLabel() == L10n.tr("结束并总结") && button.accessibilityLabel() == L10n.tr("暂停录音"))
        check([end,button,restore].allSatisfy { $0.frame.width >= 28 && $0.frame.height >= 28 })
        check(button.frame.maxX < end.frame.minX && end.frame.maxX + 8 < restore.frame.minX)
        check(button.frame.minY > host.bounds.midY && restore.image != nil)
        func click(_ control: NSButton) {
            let center = control.convert(NSPoint(x:control.bounds.midX,y:control.bounds.midY),to:nil)
            guard let root = host.superview else { fail("Listening window hierarchy missing") }
            check(root.hitTest(root.convert(center,from:nil)) === control,"Window routed the click to the drag surface")
            func event(_ type: NSEvent.EventType) -> NSEvent {
                guard let event = NSEvent.mouseEvent(with:type,location:center,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                                   windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1) else { fail("Could not construct button click") }
                return event
            }
            check(control.acceptsFirstMouse(for:event(.leftMouseDown)))
            panel.sendEvent(event(.leftMouseDown))
            panel.sendEvent(event(.leftMouseUp))
        }
        // A secondary window and an attached sheet are still part of this app.
        let settings = NSWindow(contentRect:.init(x:120,y:140,width:220,height:150),styleMask:[.titled],backing:.buffered,defer:false)
        settings.isReleasedWhenClosed = false
        settings.makeKeyAndOrderFront(nil); await settle()
        check(main.isVisible && !panel.isVisible && !controller.compact)
        settings.close(); present(); await settle()
        let sheet = NSWindow(contentRect:.init(x:0,y:0,width:150,height:80),styleMask:[.titled],backing:.buffered,defer:false)
        main.beginSheet(sheet,completionHandler:nil); await settle()
        check(main.isVisible && !panel.isVisible && !controller.compact)
        main.endSheet(sheet); await settle()
        let peer = Process()
        peer.executableURL = URL(fileURLWithPath:CommandLine.arguments[0]).standardizedFileURL
        let returnRequest = FileManager.default.temporaryDirectory.appendingPathComponent("topmeeting-focus-"+UUID().uuidString)
        peer.arguments = ["--foreground-peer",returnRequest.path]
        do { try peer.run() } catch { fail(error.localizedDescription) }
        defer { if peer.isRunning { peer.terminate() }; try? FileManager.default.removeItem(at:returnRequest) }
        func returnToApp() async {
            do { try Data().write(to:returnRequest) } catch { fail(error.localizedDescription) }
            let limit = Date().addingTimeInterval(3)
            repeat { await settle(0.12) } while !app.isActive && Date() < limit
            await settle(0.18)
        }
        func switchAway() async {
            let limit = Date().addingTimeInterval(4)
            repeat {
                if let application = NSRunningApplication(processIdentifier:peer.processIdentifier) {
                    if app.isActive { app.yieldActivation(to:application) }
                    _ = application.activate(options:[])
                }
                await settle(0.12)
            } while app.isActive && Date() < limit
            await settle(0.15)
        }
        let originalFrame = main.frame
        if let visible = main.screen?.visibleFrame {
            panel.setFrameOrigin(.init(x:visible.maxX-380,y:visible.minY+56))
        }
        let anchor = CGPoint(x:panel.frame.maxX,y:panel.frame.minY)
        await switchAway()
        check(!app.isActive && !main.isVisible && controller.compact && panel.isVisible,"Deactivation: app=\(app.isActive) main=\(main.isVisible) compact=\(controller.compact) panel=\(panel.isVisible) sheet=\(main.attachedSheet != nil) modal=\(app.modalWindow != nil)")
        check(panel.frame.size == ListeningHUDLayout.size && panel.frame.maxX == anchor.x && panel.frame.minY == anchor.y)
        host.layoutSubtreeIfNeeded()
        check(restore.accessibilityLabel() == L10n.tr("打开主界面") && !restore.isHidden)
        check(host.hitTest(.init(x:115,y:18)) === host,"The caption cannot be dragged in compact mode")
        click(button); check(store.recordingPaused && !app.isActive && !main.isVisible && controller.compact && !panel.isKeyWindow)
        click(button); check(!store.recordingPaused && controller.compact)
        if CommandLine.arguments.count > 1 {
            let dir = URL(fileURLWithPath:CommandLine.arguments[1]).deletingLastPathComponent()
            let before = store.liveCaption
            store.liveCaption = "上周的访谈里，有三位用户都提到了这一点。"; store.elapsed = 504
            store.listeningSpeaker = "林悦"
            store.inputLevels = silence + [-58,-32,-40,-24,-37,-27]
            func captureCompact(_ name:String) async {
                await settle(0.45)
                host.layoutSubtreeIfNeeded()
                let grab = Process()
                grab.executableURL = URL(fileURLWithPath:"/usr/sbin/screencapture")
                grab.arguments = ["-x","-o","-l\(panel.windowNumber)",dir.appendingPathComponent(name).path]
                do { try grab.run(); grab.waitUntilExit() } catch { fail(error.localizedDescription) }
                if grab.terminationStatus != 0 {
                    guard let bitmap = host.bitmapImageRepForCachingDisplay(in:host.bounds) else { fail("HUD snapshot failed") }
                    host.cacheDisplay(in:host.bounds,to:bitmap)
                    guard let png = bitmap.representation(using:.png,properties:[:]) else { fail("HUD PNG conversion failed") }
                    do { try png.write(to:dir.appendingPathComponent(name)) } catch { fail(error.localizedDescription) }
                }
            }
            await captureCompact("mac-listening-mini.png")
            store.listeningSpeaker = "重叠 · 林悦、陈默"
            await captureCompact("mac-listening-mini-overlap.png")
            store.listeningSpeaker = "识别说话人…"; store.inputLevels = silence
            await captureCompact("mac-listening-mini-quiet.png")
            click(button)
            await captureCompact("mac-listening-mini-paused.png")
            click(button)
            store.liveCaption = before
        }
        click(restore); await settle()
        check(opened == 1 && main.isVisible && !panel.isVisible && app.isActive && main.frame == originalFrame && !controller.compact)
        await switchAway()
        await returnToApp()
        check(main.isVisible && !panel.isVisible && !controller.compact && opened == 1,"Normal application reactivation did not restore the user's window")
        main.miniaturize(nil); await settle(0.55)
        check(main.isMiniaturized && controller.compact && panel.isVisible)
        await switchAway(); await returnToApp()
        check(main.isMiniaturized && controller.compact,"The recorder forcibly reopened a manually minimized window")
        main.deminiaturize(nil); await settle(0.55)
        check(!controller.compact && main.isVisible)
        main.close(); await settle()
        check(controller.compact && !main.isVisible && panel.isVisible)
        guard let openEvent = NSEvent.mouseEvent(with:.leftMouseDown,location:.init(x:100,y:18),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,eventNumber:2,clickCount:2,pressure:1) else { fail("Could not construct double-click") }
        panel.sendEvent(openEvent); await settle(0.45)
        check(opened == 2 && main.isVisible && !panel.isVisible && !controller.compact,"Double click: calls=\(opened) main=\(main.isVisible) active=\(app.isActive) compact=\(controller.compact) mainKey=\(main.isKeyWindow)")
        check(!panel.isVisible && main.frame == originalFrame)
        let originalCaption = store.liveCaption, elapsed = store.elapsed
        await switchAway(); click(button)
        check(store.recordingPaused && store.elapsed == elapsed && !app.isActive)
        click(button); store.liveCaption += "继续测试。"
        check(store.liveCaption == originalCaption + "继续测试。" && store.recording)
        click(button); click(end)
        check(store.ends == 1 && !end.isEnabled && !button.isEnabled && !main.isVisible,"Ending from the background grabbed focus")
        store.recording = false; store.recordingPaused = false; store.ending = false
        check(!panel.isVisible && !main.isVisible)
        // A final revision remains visible briefly in the background. Starting a
        // second session invalidates its timer and a late hide must never win.
        store.recording = true
        check(panel.isVisible)
        store.ending = true; store.liveCaption = "修订后的最后一句。"; store.recording = false; store.ending = false
        check(panel.isVisible && end.isHidden && button.isHidden)
        store.recording = true; await settle(1.8)
        check(panel.isVisible && !end.isHidden && !button.isHidden)
        store.ending = true; store.liveCaption += "补充。"; store.recording = false; store.ending = false
        await settle(1.8)
        check(!panel.isVisible && !main.isVisible)
        await returnToApp()
        check(main.isVisible && !panel.isVisible,"Normal return after background end: active=\(app.isActive) main=\(main.isVisible) compact=\(controller.compact) mini=\(main.isMiniaturized)")
        print("PASS: full workspace has no floating duplicate; inactive workspace tucks to a 352×80 speaker and caption HUD, restored by Dock activation, dedicated expand and double click")
        print("PASS: settings, sheets, minimize, close, drag targets, same caption across pause/resume, background end, idle and final-caption timers")
    }
}
