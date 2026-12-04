import AppKit
import SwiftUI
import Vision

/// Exercises a real workspace and real AppKit popovers with isolated synthetic data.
@MainActor enum SilverWorkspaceChecks {
    static func configure(_ meeting: inout Meeting, store: MeetingStore, mode: String) {
        meeting.title = "产品周会"; meeting.duration = 504
        meeting.lines = [
            Line(time:492,speaker:"林悦",text:"首版先把会议实录做好。"),
            Line(time:498,speaker:mode == "silver-picker" ? "说话人 2" : "陈晨",text:"周五由我负责连调，完成后发验收记录。"),
            Line(time:505,speaker:"周宁",text:"可以。验收记录发给大家。")
        ]
        for index in meeting.lines.indices {
            let line = meeting.lines[index]
            meeting.lines[index].words = [SpeechWord(text:line.text,start:line.time,end:line.time + 2)]
        }
        meeting.notes = "## 决议\n- 先完成会议实录。[08:12]\n\n## 待办\n- 周五联调，陈晨负责。[08:18]"
        meeting.overlapPassages = [OverlapPassage(start:501,end:504,tracks:[
            OverlapTrack(text:"我们周五联调。"),OverlapTrack(text:"验收记录我来发。")
        ],needsListening:true)]
        if mode == "silver-picker" {
            // This source has an acoustic cluster, while a named voice from the
            // same meeting is also available to select as the merge target.
            meeting.lines[1].speaker = "未标记"
            meeting.lines[2].speaker = "陈晨"
            meeting.voiceTurns = [VoiceTurn(start:498,end:500,speakers:["说话人 2"],speakerIDs:["guest:2"],confidence:0.96,overlap:false),
                                  VoiceTurn(start:505,end:507,speakers:["陈晨"],speakerIDs:["chen"],confidence:0.94,overlap:false)]
            meeting.voiceNames = ["chen":"陈晨","guest:2":"说话人 2"]
        } else {
            meeting.lines.removeLast()
            meeting.voiceTurns = [VoiceTurn(start:487,end:490,speakers:["周宁"],speakerIDs:["zhou"],confidence:0.96,overlap:false)]
        }
        if mode == "silver-held" || mode == "silver-scroll" {
            for index in 1...30 { meeting.lines.append(Line(time:510+Double(index*6),speaker:"周宁",text:"验收进度更新，第 \(index) 段。")) }
        }
        // These fields select connected/recording UI states; the fixture never
        // invokes capture or networking.
        store.base = "http://127.0.0.1"; store.token = "fixture"; store.connectionChecked = true
        store.voiceProfiles = [VoiceProfile(id:"chen",name:"陈晨",seconds:10),
                               VoiceProfile(id:"long",name:"陈晨所在研发部门的交付与集成项目负责人",seconds:0)]
        store.recording = mode != "silver-library"; store.elapsed = max(504,(meeting.lines.last?.time ?? 502)+2)
    }

    static func run(mode:String,store:MeetingStore,host:NSView,window:NSWindow,target:URL) async {
        guard ["silver-held","silver-picker","silver-scroll","silver-library"].contains(mode) else { return }
        if mode == "silver-library" {
            await ReadingWorkspaceChecks.press(.history,window:window,host:host)
            guard let popup = NSApp.windows.first(where:{ $0 !== window && $0.isVisible && $0.contentView != nil && $0.frame.width < 400 }),
                  let field = popup.firstResponder as? NSTextView else { fatalError("Library search did not take focus") }
            field.insertText("项目进度",replacementRange:field.selectedRange()); await wait()
            precondition(store.visibleMeetings.count == 1 && store.visibleMeetings[0].title.contains("项目进度"))
            let id = store.visibleMeetings[0].id, content = popup.contentView!
            let match = recognize(snapshot(content)).first { $0.0.contains("项目进度同步") }!
            click(popup,at:CGPoint(x:match.1.midX*content.bounds.width,y:match.1.midY*content.bounds.height))
            await wait(); precondition(store.selected == id,"Clicking the filtered library row did not switch meetings")
            print("PASS: rail search focused, filtered and navigated to the selected meeting")
            return
        }
        await ReadingWorkspaceChecks.press(.transcript,window:window,host:host)
        let line = descendants(of:host).compactMap { $0 as? CorrectionTextView }
            .first(where:{ $0.string.contains("周五由我负责") })!
        let frame = line.convert(line.bounds,to:nil)
        if mode == "silver-scroll" {
            store.meetings[0].lines.append(Line(time:785,speaker:"周宁",text:"First anchor at the bottom."))
            await wait()
            guard let view = descendants(of:host).compactMap({ $0 as? CorrectionTextView }).first(where:{ $0.string.contains("First anchor") }),
                  let pane = view.enclosingScrollView else { fatalError("The followed transcript did not reach its last paragraph") }
            let original = pane.contentView.bounds.minY
            let point = pane.convert(NSPoint(x:pane.bounds.midX,y:pane.bounds.midY),to:nil)
            let screen = window.convertPoint(toScreen:point)
            let phases = CommandLine.arguments.contains("wheel-only") ? [0,0,0] : [1,2,2,4]
            for phase in phases {
                let wheel = CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:1,wheel1:phase == 4 ? 0 : 160,wheel2:0,wheel3:0)!
                wheel.location = CGPoint(x:screen.x,y:NSScreen.screens.first!.frame.maxY-screen.y)
                wheel.setIntegerValueField(.scrollWheelEventScrollPhase,value:Int64(phase))
                pane.scrollWheel(with:NSEvent(cgEvent:wheel)!)
                try? await Task.sleep(for:.milliseconds(70))
            }
            await wait()
            let held = pane.contentView.bounds.minY
            precondition(held < original-60,"The wheel did not reach earlier speech")
            store.meetings[0].lines.append(Line(time:800,speaker:"林悦",text:"Manual scroll final checkpoint"))
            await wait()
            precondition(abs(held - pane.contentView.bounds.minY) < 1,"New speech pulled a reader away from an earlier passage")
            let cue = recognize(snapshot(host)).first { $0.0.contains("1") && $0.0.contains("新发言") }!
            click(window,at:CGPoint(x:cue.1.midX*host.bounds.width,y:cue.1.midY*host.bounds.height))
            await wait()
            precondition(recognize(snapshot(host)).contains { $0.0.contains("Manual scroll final") },"Return to latest failed after scrolling")
            print("PASS: native wheel held the screen on older dialogue, one queued line, return reached latest")
        } else if mode == "silver-picker" {
            click(window,at:CGPoint(x:frame.minX+23,y:frame.maxY+16))
            await wait()
            guard let popup = NSApp.windows.first(where:{ $0 !== window && $0.isVisible && $0.contentView != nil && $0.frame.width < 420 }),
                  let field = popup.firstResponder as? NSTextView else { fatalError("Speaker search did not open or take focus") }
            field.insertText("陈",replacementRange:field.selectedRange()); await wait()
            let labels = recognize(snapshot(popup.contentView!)).map(\.0).joined()
            precondition(labels.contains("陈") && labels.contains("添加") && labels.contains("本场") && labels.contains("同一声纹"),"Search must offer both existing people and a new name")
            precondition(popup.frame.width < 320,"A long participant name widened the popup")
            try! composite(host:host,window:window,popup:popup).write(to:target)
            print("PASS: native speaker search, long name and add action in compact workspace")
        } else {
            let range = (line.string as NSString).range(of:"连调")
            window.makeFirstResponder(line); line.setSelectedRange(range); await wait()
            guard let popup = line.correctionPopover, popup.isShown else { fatalError("Word selection did not open a correction: range \(line.selectedRange()); editable \(line.canCorrect); visible \(line.visibleRect); popover \(line.correctionPopover as Any); window \(line.window as Any)") }
            store.meetings[0].lines += [Line(time:800,speaker:"林悦",text:"第一条新发言。"),
                                      Line(time:810,speaker:"周宁",text:"已经到最新发言。"),
                                      Line(time:816,speaker:"周宁",text:"还在识别",live:true)]
            await wait()
            precondition(popup.isShown && line.selectedRange() == range,"Pending speech interrupted the correction")
            precondition(abs(frame.midY-line.convert(line.bounds,to:nil).midY) < 1,"The selected paragraph moved")
            guard let editor = popup.contentViewController?.view.window?.firstResponder as? NSTextView else { fatalError("Missing native correction field") }
            editor.selectAll(nil); editor.insertText("联调",replacementRange:editor.selectedRange()); await wait()
            let bitmap = snapshot(host)
            let words = recognize(bitmap)
            guard words.contains(where:{ $0.0.contains("2") && $0.0.contains("新发言") }) else { fatalError("Missing two-passage return cue: "+String(describing:words)) }
            let visiblePopup = popup.contentViewController!.view.window!
            try! composite(host:host,window:window,popup:visiblePopup).write(to:target)
            let key = NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:visiblePopup.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36)!
            visiblePopup.sendEvent(key); await wait()
            precondition(store.meetings[0].lines[1].text.contains("负责联调"),"Return did not commit the selected term")
            let cue = recognize(snapshot(host)).first { $0.0.contains("2") && $0.0.contains("新发言") }!
            click(window,at:CGPoint(x:cue.1.midX*host.bounds.width,y:cue.1.midY*host.bounds.height))
            await wait()
            precondition(recognize(snapshot(host)).contains(where:{ $0.0.contains("已经到最新发言") }),"Return to latest did not reveal the new paragraph")
            print("PASS: correction remained open and stationary, two finalized lines counted, partial excluded, return reached latest")
        }
    }

    static func snapshot(_ view:NSView) -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
        view.cacheDisplay(in:view.bounds,to:bitmap)
        return bitmap
    }

    private static func descendants(of view:NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    private static func wait() async { try? await Task.sleep(for:.milliseconds(650)) }
    static func click(_ window:NSWindow,at point:CGPoint) {
        for kind in [NSEvent.EventType.leftMouseDown,.leftMouseUp] {
            let event = NSEvent.mouseEvent(with:kind,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
                                           windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
            window.sendEvent(event)
        }
    }
    static func recognize(_ image:NSBitmapImageRep) -> [(String,CGRect)] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate; request.recognitionLanguages = ["zh-Hans","en-US"]
        try! VNImageRequestHandler(cgImage:image.cgImage!).perform([request])
        return (request.results ?? []).compactMap { item in item.topCandidates(1).first.map { ($0.string,item.boundingBox) } }
    }

    // Capture only the fixture window and its attached popup. Without screen
    // capture permission, fall back to both views at their native coordinates.
    static func composite(host:NSView,window:NSWindow,popup:NSWindow) -> Data {
        if CGPreflightScreenCaptureAccess() {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".png")
            defer { try? FileManager.default.removeItem(at:file) }
            let capture = Process()
            capture.executableURL = URL(fileURLWithPath:"/usr/sbin/screencapture")
            capture.arguments = ["-x","-o","-l" + String(window.windowNumber),file.path]
            if (try? capture.run()) != nil {
                capture.waitUntilExit()
                if capture.terminationStatus == 0, let data = try? Data(contentsOf:file),
                   let raw = NSBitmapImageRep(data:data)?.cgImage {
                    let content = window.convertToScreen(host.convert(host.bounds,to:nil))
                    let scale = CGFloat(raw.width)/window.frame.width
                    let rect = CGRect(x:(content.minX-window.frame.minX)*scale,y:(window.frame.maxY-content.maxY)*scale,
                                      width:content.width*scale,height:content.height*scale)
                    if let cropped = raw.cropping(to:rect),
                       let result = NSBitmapImageRep(cgImage:cropped).representation(using:.png,properties:[:]) {
                        return result
                    }
                }
            }
        }
        let result = NSImage(size:host.bounds.size)
        result.lockFocus()
        snapshot(host).draw(in:host.bounds)
        if let view = popup.contentView {
            let screen = popup.convertToScreen(view.convert(view.bounds,to:nil))
            snapshot(view).draw(in:window.convertFromScreen(screen))
        }
        result.unlockFocus()
        return NSBitmapImageRep(data:result.tiffRepresentation!)!.representation(using:.png,properties:[:])!
    }
}
