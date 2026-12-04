import AppKit
import SwiftUI

/// Send real AppKit mouse events to the controls in the isolated preview window.
@MainActor enum ReadingWorkspaceChecks {
    final class SilentCapture: SpeechCapture {
        override func start(url:URL,gain:Float,device:UInt32,localeIdentifier:String) async throws {}
        override func pause() -> Bool { true }
        override func resume() throws {}
        override func stop() async -> TimeInterval { 3 }
    }

    enum Control { case notes, transcript, history, people, notesAction, newRecording, pause, end }

    static func press(_ control:Control,window:NSWindow,host:NSView) async {
        let w = host.bounds.width, h = host.bounds.height
        let sidebar:CGFloat = w < 1000 ? 190 : 230
        let readerWidth = min(w-sidebar-1,920)
        let left = sidebar+1+(w-sidebar-1-readerWidth)/2, right = left+readerWidth
        let point:CGPoint
        switch control {
        case .notes: point = .init(x:left+48,y:h-130)
        case .transcript: point = .init(x:left+121,y:h-130)
        case .history: point = .init(x:sidebar-32,y:h-176)
        case .people: point = .init(x:58,y:26)
        case .notesAction: point = .init(x:right-37,y:h-130)
        case .newRecording: point = .init(x:sidebar/2,y:h-84)
        case .pause: point = .init(x:right-88,y:34)
        case .end: point = .init(x:right-53,y:34)
        }
        SilverWorkspaceChecks.click(window,at:point)
        try? await Task.sleep(for:.milliseconds(350))
    }

    static func clickLabel(_ label:String,window:NSWindow,host:NSView,leftSide:Bool = false) async {
        let boxes = SilverWorkspaceChecks.recognize(SilverWorkspaceChecks.snapshot(host))
        guard let match = boxes.first(where:{ $0.0.contains(label) && (!leftSide || $0.1.midX < 0.24) }) else {
            fatalError("Missing rendered label: "+label)
        }
        SilverWorkspaceChecks.click(window,at:.init(x:match.1.midX*host.bounds.width,y:match.1.midY*host.bounds.height))
        try? await Task.sleep(for:.milliseconds(350))
    }

    static func run(store:MeetingStore,window:NSWindow,host:NSView,target:URL) async {
        let meeting = store.current!, other = store.meetings[1]
        func capture(_ name:String) {
            try! SilverWorkspaceChecks.snapshot(host).representation(using:.png,properties:[:])!
                .write(to:target.deletingLastPathComponent().appendingPathComponent(name))
        }
        func texts(_ view:NSView) -> [CorrectionTextView] {
            (view as? CorrectionTextView).map { [$0] } ?? view.subviews.flatMap(texts)
        }
        precondition(texts(host).isEmpty, "A meeting with notes should open in the notes reader")
        await press(.transcript,window:window,host:host)
        guard let first = texts(host).first(where:{ $0.string == meeting.lines[0].text }) else {
            fatalError("Switching readers did not reveal the finalized speech")
        }
        capture("mac-transcript.png")
        let person = store.voiceProfiles[0]
        let frame = first.convert(first.bounds,to:nil)
        SilverWorkspaceChecks.click(window,at:.init(x:frame.minX+23,y:frame.maxY+16))
        try? await Task.sleep(for:.milliseconds(400))
        guard let popup = NSApp.windows.first(where:{ $0 !== window && $0.isVisible && $0.firstResponder is NSTextView }),
              let field = popup.firstResponder as? NSTextView, let content = popup.contentView else { fatalError("Speaker search did not take focus") }
        field.insertText(person.name,replacementRange:field.selectedRange())
        try? await Task.sleep(for:.milliseconds(300))
        try! SilverWorkspaceChecks.composite(host:host,window:window,popup:popup).write(to:target.deletingLastPathComponent().appendingPathComponent("mac-speaker.png"))
        SilverWorkspaceChecks.click(popup,at:.init(x:85,y:content.bounds.height-62))
        try? await Task.sleep(for:.milliseconds(400))
        precondition(store.current?.lines.first?.personID == person.id, "Selecting a name did not persist the speaker ID")
        precondition(!first.visibleRect.isEmpty,"Naming a speaker moved the source paragraph offscreen")
        await clickLabel("项目进度",window:window,host:host,leftSide:true)
        precondition(store.selected == other.id)
        await clickLabel(String(meeting.title.prefix(4)),window:window,host:host,leftSide:true)
        precondition(store.selected == meeting.id && texts(host).isEmpty,"Returning to the meeting did not restore its notes reader")
        // Editing a suggested title must begin with an empty field. Focusing and
        // blurring it must not commit the speech preview to the meeting archive.
        store.update { $0.title = "未命名会议" }
        try? await Task.sleep(for:.milliseconds(160))
        let sidebar:CGFloat = host.bounds.width < 1000 ? 190 : 230
        func focusTitle() async -> NSTextView {
            SilverWorkspaceChecks.click(window,at:.init(x:sidebar+100,y:host.bounds.height-76))
            try? await Task.sleep(for:.milliseconds(180))
            guard let field = window.firstResponder as? NSTextView else { fatalError("The title did not enter editing") }
            return field
        }
        var title = await focusTitle()
        precondition(title.string.isEmpty && store.current?.sidebarTitle == Meeting(lines:meeting.lines).sidebarTitle)
        window.makeFirstResponder(nil)
        precondition(store.current?.title == "未命名会议")
        title = await focusTitle()
        title.insertText("新会议",replacementRange:title.selectedRange())
        title.insertText("复盘",replacementRange:title.selectedRange())
        window.makeFirstResponder(nil)
        precondition(store.current?.title == "新会议复盘","The title placeholder replaced a typed prefix")
        store.update { $0.title = meeting.title }
        await press(.newRecording,window:window,host:host)
        guard let active = store.current?.id, active != meeting.id, store.recording else {
            fatalError("The primary action did not open a separate recording")
        }
        store.liveCaption = "我来负责窗边这段原音的复听。"
        try? await Task.sleep(for:.milliseconds(300))
        capture("mac-recording.png")
        await press(.pause,window:window,host:host)
        precondition(store.recordingPaused && store.current?.id == active,"The compact recorder did not pause")
        await press(.pause,window:window,host:host)
        precondition(!store.recordingPaused && store.recording,"The compact recorder did not resume")
        await press(.end,window:window,host:host)
        precondition(!store.recording && store.current?.id == active,"The compact recorder did not finish")
        precondition(store.meetings.first(where:{ $0.id == meeting.id })?.recordingPaths == meeting.recordingPaths)
        let firstSession = store.current!.recordingPaths
        capture("mac-stopped.png")
        await clickLabel("继续会议",window:window,host:host)
        precondition(store.recording && store.current?.id == active && store.elapsed >= 3,
                     "The visible resume action did not restart the same meeting")
        precondition(store.current?.recordingPaths.count == 2 && store.current?.recordingPaths.first == firstSession.first,
                     "The resume action replaced the existing recording")
        await press(.end,window:window,host:host)
        precondition(store.current?.duration == 6,"Second stop did not preserve cumulative meeting time")
        print("PASS: notes default, transcript switch, speaker search and assignment, direct recent navigation")
        print("PASS: preview title edits, sidebar start, embedded pause, resume and finish controls with isolated capture; the prior recording kept its files")
        print("PASS: visible resume meeting action after stop appended a second recording to the same meeting")
    }
}
