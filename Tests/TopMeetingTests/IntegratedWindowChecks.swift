import AppKit
import SwiftUI

/// Launch the product's actual SwiftUI Window scene with an isolated, in-memory
/// meeting fixture and an archive under the system temporary directory.
@main struct IntegratedWindowChecks: App {
    @StateObject private var fixture = HeaderFixture()
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        WorkspaceWindow {
            Workspace().environmentObject(fixture.store)
                .environment(\.locale,Locale(identifier:"zh-Hans")).frame(minWidth:830,minHeight:570)
                .background(ListeningWindowReader { window in
                    fixture.hud.observeWorkspace(window)
                    fixture.hud.connect(fixture.store) {
                        openWindow(id:"main",value:WorkspaceDestination.meeting); window.deminiaturize(nil)
                        window.makeKeyAndOrderFront(nil); NSApp.activate()
                    }
                    fixture.begin(window)
                })
        }
    }
}

@MainActor private final class HeaderCapture: SpeechCapture {
    var starts = 0
    override func start(url:URL,gain:Float,device:UInt32,localeIdentifier:String) async throws { starts += 1 }
    override func stop() async -> TimeInterval { 4 }
    override func pause() -> Bool { true }
    override func resume() throws {}
}

@MainActor private final class HeaderFixture: ObservableObject {
    private let capture = HeaderCapture()
    let store:MeetingStore
    let hud = ListeningPanelController()
    private var started = false

    init() {
        store = MeetingStore(root:FileManager.default.temporaryDirectory.appendingPathComponent("topmeeting-titlebar-"+UUID().uuidString),reviewResources:nil,speechCapture:capture)
        NSApp.appearance = NSAppearance(named:.darkAqua)
        MeetingStyle.applyAppearance()
        NSApp.setActivationPolicy(.regular)
        if let resource = Bundle.main.url(forResource:"fixture-logo",withExtension:"png"), let icon = NSImage(contentsOf:resource) { NSApp.applicationIconImage = icon }
        store.interfaceLanguage = "zh-Hans"; store.base = ""; store.token = ""; store.feishuAutoSync = false; store.documentAutomatic = [:]
        var current = Meeting(); current.title = "会议室远场收音 · 发布评审"; current.duration = 1842
        current.lines = [
            Line(time:12,speaker:"林悦",text:"周五是否发布，先看会议室另一端能不能听清。"),
            Line(time:48,speaker:"陈晨",text:"我在两台电脑重听同一段，尤其留意窗边发言的句尾。"),
            Line(time:92,speaker:"周宁",text:"白板旁两个人一起说话时，还得听清第二个人说了什么。")
        ]
        current.notes = """
        周五是否发布，取决于本轮会议室原音复听结果。[00:12]

        ## 两段原音，两个验收点

        | 位置 | 要听清的内容 |
        | :--- | :--- |
        | 窗边 | 距离麦克风远时，句末的字是否保留。[00:48] |
        | 白板旁 | 两人同时发言时，能否听出第二个人说了什么。[01:32] |

        ## 周五前的安排

        - **林悦** 整理两个位置的原音。[00:12]
        - **陈晨** 用两台电脑复听同一段，记录差异。[00:48]
        """
        var yesterday = Meeting(); yesterday.title = "项目进度同步"; yesterday.date = .now.addingTimeInterval(-86_400)
        var older = Meeting(); older.title = "本周计划讨论"; older.date = .now.addingTimeInterval(-172_800)
        store.meetings = [current,yesterday,older]; store.selected = current.id
    }

    func begin(_ window:NSWindow) {
        guard !started else { return }; started = true

        Task { @MainActor in
            await wait(500)
            NSApp.activate(); window.makeKeyAndOrderFront(nil)
            do { try await exercise(window) }
            catch {
                FileHandle.standardError.write(Data(("FAIL: "+error.localizedDescription+"\n").utf8))
                cleanup(); Darwin.exit(1)
            }
            cleanup(); Darwin.exit(0)
        }
    }
    private func cleanup() { try? FileManager.default.removeItem(at:store.directory) }
    private func wait(_ ms:Int) async { try? await Task.sleep(for:.milliseconds(ms)) }
    private func check(_ condition:Bool,_ message:String) throws { if !condition { throw NSError(domain:"IntegratedWindowChecks",code:1,userInfo:[NSLocalizedDescriptionKey:message]) } }

    private func takeSnapshot(_ window:NSWindow,to url:URL) throws {
        guard let frameView = window.contentView?.superview else { try check(false,"Missing native window frame"); return }
        frameView.layoutSubtreeIfNeeded(); frameView.displayIfNeeded()
        guard let bitmap = frameView.bitmapImageRepForCachingDisplay(in:frameView.bounds) else { try check(false,"Native window drawing unavailable"); return }
        frameView.cacheDisplay(in:frameView.bounds,to:bitmap)
        try bitmap.representation(using:.png,properties:[:])!.write(to:url)

    }

    private func exercise(_ window:NSWindow) async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["TOPMEETING_HEADER_OUTPUT"], let directory = environment["TOPMEETING_POINTER_DIR"] else {
            throw Gateway.error("Launch the integrated window check with scripts/preview-workspace.sh")
        }
        let output = URL(fileURLWithPath:path)
        try FileManager.default.createDirectory(at:output.deletingLastPathComponent(),withIntermediateDirectories:true)
        window.setFrame(.init(origin:window.frame.origin,size:.init(width:1080,height:720)),display:true)
        window.center(); window.makeKeyAndOrderFront(nil); NSApp.activate()
        await wait(450)
        let rect = window.frame
        try check(window.titleVisibility == .hidden && window.titlebarAppearsTransparent && window.styleMask.contains(.fullSizeContentView),"Main window retained a separate title bar")
        try check(window.effectiveAppearance.bestMatch(from:[.aqua,.darkAqua]) == .aqua,"A dark system appearance leaked into the light workspace")
        var controls:[NSRect] = []
        for button in [NSWindow.ButtonType.closeButton,.miniaturizeButton,.zoomButton] {
            guard let control = window.standardWindowButton(button) else { try check(false,"System window control missing"); return }
            let frame = control.convert(control.bounds,to:nil)
            let inset = rect.height-frame.maxY
            try check(!control.isHiddenOrHasHiddenAncestor && frame.minX >= 16 && frame.maxX < 110 &&
                      inset >= 14 && rect.height-frame.minY < 49,"System control outside the sidebar header")
            controls.append(frame)
        }
        try takeSnapshot(window,to:output)
        print("Captured entire native window; system lights:",controls,"content layout:",window.contentLayoutRect)
        try await verifyInteraction(window,requests:URL(fileURLWithPath:directory))
        window.setFrame(rect,display:true)
        window.setFrame(.init(origin:rect.origin,size:.init(width:830,height:620)),display:true)
        await wait(300)
        try takeSnapshot(window,to:output.deletingLastPathComponent().appendingPathComponent("mac-window-narrow.png"))
        try check(window.frame.width == 830,"Narrow window exceeded its supported size")
        window.toggleFullScreen(nil); await wait(1000)
        try check(window.styleMask.contains(.fullScreen),"Native fullscreen did not enter")
        window.toggleFullScreen(nil); await wait(1000)
        try check(!window.styleMask.contains(.fullScreen),"Native fullscreen did not exit")
        let previous = store.selected
        let key = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:.command,timestamp:ProcessInfo.processInfo.systemUptime,
                                   windowNumber:window.windowNumber,context:nil,characters:"n",charactersIgnoringModifiers:"n",isARepeat:false,keyCode:45)!
        if !window.performKeyEquivalent(with:key) { NSApp.sendEvent(key) }
        await wait(450)
        try check(store.recording && capture.starts == 1 && store.selected != previous,"Keyboard did not start exactly one independent recording")
        store.toggleRecordingPause()
        try check(store.recordingPaused,"Pause did not reach the recording card")

        guard let panel = NSApp.windows.first(where:{ $0.title == "TopMeeting 实时聆听" }) else { try check(false,"Missing recording panel"); return }
        try check(!panel.isVisible,"Duplicate listening panel in foreground")
        window.miniaturize(nil); await wait(650)
        try check(panel.isVisible && window.isMiniaturized,"Minimizing did not hand off to the listening panel")
        let point = NSPoint(x:100,y:18)
        let double = NSEvent.mouseEvent(with:.leftMouseDown,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:panel.windowNumber,context:nil,eventNumber:1,clickCount:2,pressure:1)!
        panel.sendEvent(double); await wait(650)
        try check(window.isVisible && !window.isMiniaturized && !panel.isVisible,"Double click did not restore the native main window")
        store.toggleRecording(); await wait(250)
        try check(!store.recording,"Compact card did not return to idle")
        func clickBrand() {
            for kind in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                let event = NSEvent.mouseEvent(with:kind,location:.init(x:60,y:window.frame.height-60),modifierFlags:[],
                                               timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
                window.sendEvent(event)
            }
        }
        clickBrand(); await wait(350)
        try check(store.recording && capture.starts == 2,"Clicking the brand half did not start a recording")
        let active = store.selected
        clickBrand(); await wait(120)
        try check(store.recording && !store.recordingPaused && store.selected == active && capture.starts == 2,"A status card changed the active recording")
        store.liveCaption = "我们先一起听窗边这段原音。"
        store.toggleRecordingPause(); await wait(180)
        try takeSnapshot(window,to:output.deletingLastPathComponent().appendingPathComponent("mac-window-paused.png"))
        store.toggleRecording(); await wait(200)
        print("PASS: keyboard and upper brand card each started one recording; active card remained read-only")
        print("PASS: native traffic lights, compact width, fullscreen and listening-panel return")
    }

    private func verifyInteraction(_ window:NSWindow,requests:URL) async throws {
        let frame = window.frame
        func click(x:CGFloat,y:CGFloat) {
            for kind in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                let event = NSEvent.mouseEvent(with:kind,location:.init(x:x,y:frame.height-y),modifierFlags:[],
                    timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
                window.sendEvent(event)
            }
        }
        func physicalGesture(_ name:String) async throws {
            let bounds = window.frame
            let position = ["pid":Double(ProcessInfo.processInfo.processIdentifier),"x":bounds.minX+420,"y":NSScreen.screens[0].frame.maxY-bounds.maxY+12]
            try JSONEncoder().encode(position).write(to:requests.appendingPathComponent(name+".json"),options:.atomic)
            for _ in 0..<50 {
                if FileManager.default.fileExists(atPath:requests.appendingPathComponent(name+".done").path) { return }
                await wait(90)
            }
            try check(false,"The physical pointer did not complete "+name)
        }
        click(x:340,y:68); await wait(200)
        guard let field = window.firstResponder as? NSTextView else { try check(false,"Meeting title did not enter editing"); return }
        let original = store.current!.title
        field.selectAll(nil); field.insertText("标题编辑验收",replacementRange:field.selectedRange()); await wait(180)
        try check(store.current?.title == "标题编辑验收","Editing contacted the wrong control")
        field.selectAll(nil); field.insertText(original,replacementRange:field.selectedRange()); window.makeFirstResponder(nil)
        var opened = false
        let observer = NotificationCenter.default.addObserver(forName:NSMenu.didBeginTrackingNotification,object:nil,queue:.main) { note in
            MainActor.assumeIsolated {
                guard let menu = note.object as? NSMenu, menu.items.contains(where:{ $0.title.contains("导出会议") }) else { return }
                opened = true
                let timer = Timer(timeInterval:0.05,repeats:false) { _ in MainActor.assumeIsolated { menu.cancelTracking() } }
                RunLoop.main.add(timer,forMode:.common)
            }
        }
        click(x:frame.width-36,y:68); await wait(400)
        NotificationCenter.default.removeObserver(observer)
        try check(opened,"Meeting actions menu was not reachable under the native titlebar")
        try await physicalGesture("drag"); await wait(230)
        try check(abs(window.frame.minX-frame.minX) > 8 || abs(window.frame.minY-frame.minY) > 8,"Native drag did not move the window")
        window.setFrame(frame,display:true); await wait(120)
        try await physicalGesture("double")
        await wait(550)
        let action = (UserDefaults.standard.string(forKey:"AppleActionOnDoubleClick") ?? "Zoom").lowercased()
        if action == "none" { try check(window.frame == frame,"Double click ignored the system preference") }
        else { try check(window.frame != frame || window.isMiniaturized,"System titlebar double click did not act") }
        if ["maximize","fill"].contains(action), let visible = window.screen?.visibleFrame {
            let actual = window.frame
            print("Maximized native frame:",actual,"screen visibleFrame:",visible)
            try check(abs(actual.minX-visible.minX) < 2 && abs(actual.minY-visible.minY) < 2 &&
                      abs(actual.maxX-visible.maxX) < 2 && abs(actual.maxY-visible.maxY) < 2,"Maximize did not fill the visible screen")
        }
        if window.isMiniaturized { window.deminiaturize(nil); await wait(500) }
        try await physicalGesture("restore"); await wait(550)
        if window.isMiniaturized { window.deminiaturize(nil); await wait(500) }
        try check(window.frame.equalTo(frame),"Second native double click did not restore the original frame")
        print("PASS: direct title edit, meeting menu, native drag, native double click (system setting "+action+")")
    }
}
