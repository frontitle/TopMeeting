import AppKit
import SwiftUI

/// Native client journey with a separate on-disk meeting archive and contact directory.
@MainActor enum LibraryWorkspaceChecks {
    static func configure(_ store:MeetingStore) {
        let person = try! store.addLibraryPerson("林悦")
        let other = try! store.addLibraryPerson("陈晨")
        let duplicate = try! store.addLibraryPerson("林悦")
        for i in store.meetings.indices {
            var m = store.meetings[i]
            m.project = i == 2 ? "客户体验" : "现场试音"
            let ids = i == 1 ? [person,other] : i == 2 ? [duplicate] : [person,other]
            m.lines = ids.enumerated().map { n,id in
                var line = Line(time:Double(12+n*25),speaker:id == other ? "陈晨" : "林悦",text:n == 0 ? "我们先回看上一轮的两段原音。" : "今天先确认试听的范围。")
                line.personID = id; return line
            }
            m.voiceNames = Dictionary(ids.map { ($0,$0 == other ? "陈晨" : "林悦") },uniquingKeysWith:{ first,_ in first })
            if i == 2 { m.lines.append(Line(time:105,speaker:"旧资料中的林悦",text:"旧会议只有显示名称。")) }
            store.meetings[i] = m
        }
        store.meetings[0].notes = "我们先复听窗边与白板旁的原音，再决定周五是否发布。[00:12]\n\n## 下一轮试听\n林悦整理两段样本，陈晨负责两台设备的对照。[00:37]"
        store.base = "http://localhost"; store.token = "fixture-only"; store.connectionChecked = true
        store.save()
        try! store.setLibraryFavorite(person,true)
        precondition(store.libraryPeople.filter { $0.name == "林悦" && $0.canManage }.count == 2)
        precondition(store.libraryPeople.contains { $0.name == "旧资料中的林悦" && !$0.canManage })
    }

    static func run(_ mode:String,store:MeetingStore,host:NSView,window:NSWindow,target:URL) async {
        func wait() async { try? await Task.sleep(for:.milliseconds(400)) }
        // Layout points are measured in the native 1080 × 720 fixture; each
        // mutation is asserted against the persistent store after the click.
        enum Anchor { case favorite,rename,confirm,firstPerson,filteredMeeting,secondAttendance }
        func point(_ key:Anchor,in target:NSWindow) -> CGPoint {
            let content = target.contentView!, w = content.bounds.width, h = content.bounds.height
            let pos: CGPoint
            switch key {
            case .favorite: pos = CGPoint(x:w-35,y:84)
            case .rename: pos = CGPoint(x:66,y:128)
            case .confirm: pos = CGPoint(x:80,y:158)
            case .firstPerson: pos = CGPoint(x:115,y:158)
            case .filteredMeeting: pos = CGPoint(x:115,y:197)
            case .secondAttendance: pos = CGPoint(x:127,y:243)
            }
            return CGPoint(x:pos.x,y:h-pos.y)
        }
        func click(_ point:CGPoint,in target:NSWindow) async {
            for type in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
                let event = NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                                               windowNumber:target.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
                target.sendEvent(event)
            }
            await wait()
        }
        func popupWindow() async -> NSWindow {
            for _ in 0..<24 {
                if let popup = NSApp.windows.first(where:{ $0 !== window && $0.isVisible && $0.contentView != nil && $0.frame.width > 300 && $0.frame.width < 430 }) { return popup }
                try? await Task.sleep(for:.milliseconds(100))
            }
            fatalError("The library popover did not open (active=\(NSApp.isActive), key=\(window.isKeyWindow), windows=\(NSApp.windows.map { String(describing:type(of:$0)) + ":" + String(Int($0.frame.width)) + ($0.isVisible ? "/on" : "/off") }.joined(separator:",")))")
        }
        func capture(_ popup:NSWindow,to url:URL) {
            print("Popover bounds",popup.contentView!.bounds)
            try? SilverWorkspaceChecks.snapshot(popup.contentView!).representation(using:.png,properties:[:])?.write(to:url.deletingPathExtension().appendingPathExtension("popover.png"))
            try! SilverWorkspaceChecks.composite(host:host,window:window,popup:popup).write(to:url)
        }
        func input(_ value:String,in window:NSWindow) {
            guard let field = window.firstResponder as? NSTextView else { fatalError("Expected an active native text field") }
            field.selectAll(nil); field.insertText(value,replacementRange:field.selectedRange())
        }
        func choose(_ index:Int,label:String? = nil,at point:NSPoint,in target:NSWindow) async {
            // Exercise the menu opened by the actual row control. Address the
            // tracked NSMenu directly, independent of keyboard/input-source state.
            var invoked = false
            let token = NotificationCenter.default.addObserver(forName:NSMenu.didBeginTrackingNotification,object:nil,queue:.main) { note in
                MainActor.assumeIsolated {
                    guard let menu = note.object as? NSMenu else { return }
                    let items = menu.items.filter { !$0.isSeparatorItem && !$0.isHidden }
                    let item: NSMenuItem
                    if let label {
                        guard let match = items.first(where:{ $0.title.contains(label) }) else { return }
                        item = match
                    } else {
                        guard items.indices.contains(index) else { return }
                        item = items[index]
                    }
                    let itemIndex = menu.index(of:item)
                    let timer = Timer(timeInterval:0.12,repeats:false) { _ in
                        MainActor.assumeIsolated {
                            menu.performActionForItem(at:itemIndex)
                            invoked = true
                            menu.cancelTracking()
                        }
                    }
                    RunLoop.main.add(timer,forMode:.common)
                }
            }
            defer { NotificationCenter.default.removeObserver(token) }
            await click(point,in:target)
            await wait()
            if !invoked {
                let debug = target.contentView!
                let labels = SilverWorkspaceChecks.recognize(SilverWorkspaceChecks.snapshot(debug)).map(\.0).joined(separator:" • ")
                fatalError("No tracked menu | "+labels+" | windows "+NSApp.windows.filter(\.isVisible).map { String(describing:type(of:$0)) }.joined(separator:"+"))
            }
        }
        let editing = mode == "directory-edit"
        let locked = mode == "directory-locked"
        if locked { store.recording = true }
        let history = mode == "directory-history" || locked || editing
        window.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps:true); await wait()
        await ReadingWorkspaceChecks.press(history ? .history : .people,window:window,host:host)
        let popup = await popupWindow()
        capture(popup,to:target)
        if editing {
            let id = store.meetings[0].id, h = popup.contentView!.bounds.height
            let menu = CGPoint(x:350,y:h-191)
            await choose(0,at:menu,in:popup)
            input("重命名后的现场试音",in:popup)
            await click(CGPoint(x:315,y:h-190),in:popup)
            precondition(store.meetings.first(where:{ $0.id == id })?.title == "重命名后的现场试音","The row menu did not rename its exact meeting")
            await choose(1,at:menu,in:popup)
            input("夏季现场",in:popup)
            await click(CGPoint(x:315,y:h-190),in:popup)
            precondition(store.meetings.first(where:{ $0.id == id })?.project == "夏季现场","The row project was not saved")
            let projects = Set(store.meetings.compactMap(\.project)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            let chosen = projects.firstIndex(of:"夏季现场")!
            await choose(chosen+1,at:CGPoint(x:145,y:h-118),in:popup)
            let visible = SilverWorkspaceChecks.recognize(SilverWorkspaceChecks.snapshot(popup.contentView!)).map(\.0).joined()
            precondition(visible.contains("现场试音") && !visible.contains("项目进度同步"),"The native project filter did not narrow the rows: "+visible)
            await choose(2,at:menu,in:popup)
            precondition(store.meetings.first(where:{ $0.id == id })?.deletedAt != nil)
            await click(CGPoint(x:315,y:h-117),in:popup)
            precondition(store.showingTrash)
            capture(popup,to:target.deletingLastPathComponent().appendingPathComponent("mac-trash.png"))
            await choose(0,at:CGPoint(x:350,y:h-181),in:popup)
            precondition(!store.showingTrash && store.current?.id == id && store.current?.project == "夏季现场","Restore state: trash=\(store.showingTrash), matched=\(store.selected == id), deleted=\(store.current?.deletedAt != nil), project=\(store.current?.project ?? "-")")
            print("PASS: native row menu renamed, grouped, moved to trash and restored the same meeting")
            return
        }
        if history {
            input("项目进度",in:popup); await wait()
            precondition(store.visibleMeetings.count == 1)
            let result = store.visibleMeetings[0]
            let oldID = store.selected
            await click(point(.filteredMeeting,in:popup),in:popup)
            if locked {
                precondition(store.selected == oldID && store.recording && popup.isVisible)
                print("PASS: the native history list remains searchable and prevents switching away from a recording")
                return
            }
            precondition(store.selected == result.id)
            print("PASS: library rail, archive search, native row selection")
            return
        }
        if mode == "directory-add" {
            let h = popup.contentView!.bounds.height
            await click(CGPoint(x:330,y:h-40),in:popup)
            input("新参会人",in:popup); await wait()
            await click(point(.confirm,in:popup),in:popup)
            precondition(MeetingStore(root:store.directory).libraryPeople.contains { $0.name == "新参会人" && $0.canManage && $0.meetingIDs.isEmpty })
            print("PASS: added a reusable contact through the native form without a recording")
            return
        }
        let person = store.libraryPeople.first(where:{ $0.name == "林悦" && $0.favorite })!
        await click(point(.firstPerson,in:popup),in:popup)
        let folder = target.deletingLastPathComponent()
        capture(popup,to:folder.appendingPathComponent("mac-person.png"))
        if mode == "directory-merge" {
            let content = popup.contentView!
            func buttonNamed(_ fragment:String,belowHeader:Bool = false) -> CGPoint {
                let labels = SilverWorkspaceChecks.recognize(SilverWorkspaceChecks.snapshot(content))
                guard let match = labels.first(where:{ $0.0.contains(fragment) && (!belowHeader || $0.1.midY < 0.84) }) else {
                    fatalError("Missing native form control "+fragment+" in "+labels.map(\.0).joined(separator:" / "))
                }
                return .init(x:match.1.midX*content.bounds.width,y:match.1.midY*content.bounds.height)
            }
            await click(buttonNamed("参会人",belowHeader:true),in:popup)
            await choose(1,label:person.name,at:buttonNamed("保留"),in:popup)
            capture(popup,to:folder.appendingPathComponent("mac-merge.png"))
            let text = SilverWorkspaceChecks.recognize(SilverWorkspaceChecks.snapshot(popup.contentView!)).map(\.0).joined()
            precondition(text.contains("确认是同一人"),"Missing the impact confirmation: "+text)
            await click(buttonNamed("确认合"),in:popup)
            let saved = MeetingStore(root:store.directory)
            precondition(!saved.libraryPeople.contains(where:{ $0.id == person.id }),"Source still exists in reopened directory")
            precondition(saved.libraryPeople.contains(where:{ $0.name == "林悦" && $0.meetingIDs.count == 3 }),"The selected homonym was not retained with combined attendance")
            print("PASS: explicit native merge confirmation for same-name contacts preserved the chosen ID and all related meetings")
            return
        }
        await click(point(.favorite,in:popup),in:popup)
        precondition(store.libraryPeople.first(where:{ $0.id == person.id })?.favorite == false)
        await click(point(.rename,in:popup),in:popup)
        input("林悦（项目负责人）",in:popup); await wait()
        await click(point(.confirm,in:popup),in:popup)
        precondition(store.libraryPeople.first(where:{ $0.id == person.id })?.name == "林悦（项目负责人）")
        precondition(store.libraryPeople.contains(where:{ $0.id != person.id && $0.name == "林悦" }))
        let related = person.meetingIDs.last!
        await click(point(.secondAttendance,in:popup),in:popup)
        precondition(store.selected == related)
        let fresh = MeetingStore(root:store.directory)
        precondition(fresh.libraryPeople.contains(where:{ $0.id == person.id && $0.name == "林悦（项目负责人）" && !$0.favorite }))
        print("PASS: native contact, favorite, cross-meeting rename, distinct homonym, related meeting and persisted reload")
    }
}
