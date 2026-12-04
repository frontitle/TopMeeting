import AppKit
import SwiftUI

@MainActor
enum AgentNotesChecks {
    static func configure(_ meeting:inout Meeting,store:MeetingStore,mode:String) {
        store.base = "https://127.0.0.1"; store.token = "offline-fixture"
        store.documentLabels = [:]; store.documentPlatform = nil
        store.connectionChecked = true
        meeting.title = "版本发布前的最后一轮试听"
        meeting.notes = """
        这周的计划很简单：先保证会议室另一端的人也能被听清，再决定周五能否发布。[00:12]

        ## 怎么判断能不能发
        大家会重听**同一段原音**，对照两个位置的表现。[00:48] [01:32]

        | 试听位置 | 本轮关注点 |
        | :--- | :--- |
        | 窗边 | 尾音是否保留 |
        | 白板旁 | 插话能否分清 |

        > 周宁：先把听感交给真正开会的人判断。[02:18]

        1. 林悦整理原音。
        2. 陈晨在两台电脑上复核。

        ```text
        notes = compare(window, board)
        ```
        """
        if mode == "agent-plain" { meeting.notes = "今天没有形成结论。\n下一次带上现场原音，一起听完再决定。" }
        if mode == "agent-reconnect" {
            store.base = "fixture-invalid://no-network"; store.connectionChecked = false
            meeting.summaryState = "complete"
            meeting.summaryFingerprint = Gateway.notesSignature(meeting:meeting,final:true)+":"+store.summaryConnection.cacheKey
        }
        if mode == "agent-empty" { meeting.notes = ""; store.base = ""; store.token = "" }
        if mode == "agent-wait" { meeting.notes = ""; store.busy = true }
        if mode == "agent-first-stream" { meeting.notes = ""; store.busy = true; store.streaming = "刚听完第一轮原音，窗边的声音在句尾" }
        if mode == "agent-refresh" { store.busy = true; store.streaming = "这段流式重写尚未定稿" }
        if mode == "agent-error" { meeting.summaryState = "retry"; meeting.summaryError = "未收到完整纪要，可重试。" }
        verifyDocument(meeting)
    }

    static func verifyReconnect(store:MeetingStore,window:NSWindow,host:NSView,at target:URL) async {
        let saved = store.current!.notes
        await ReadingWorkspaceChecks.press(.notesAction,window:window,host:host)
        for _ in 0..<20 {
            if store.connectionFailed { break }
            try? await Task.sleep(for:.milliseconds(75))
        }
        precondition(store.connectionFailed && store.current?.notes == saved && store.current?.summaryState == "complete",
                     "The retained, up-to-date summary must still be able to test connectivity")
        try! SilverWorkspaceChecks.snapshot(host).representation(using:.png,properties:[:])!.write(to:target)
        print("PASS: real reconnect action with saved notes and a matching cache fingerprint surfaced the endpoint failure and kept the notes")
    }

    private static func verifyDocument(_ meeting:Meeting) {
        let timeline = NoteTimeline(meeting)
        let input = """
        无标题的两行
        第二行有 **bold**；来源 [00:12] 和 [00:48–01:32]，字面 `[00:12]`、未知 [80:01]。

        ## How

        > - first
        >   - next

        | A | B | C |
        |---|---|---|
        | **deep** | | [01:32] |

        ```swift
        if x < 2 { print("[00:12]") }
        ```

        <aside>preserved</aside>

        [web](https://example.org) [discard](file:///tmp/permanent) ![图示](https://example.org/a.png)
        """
        let blocks = AgentNotesDocument(input,timeline:timeline).blocks
        precondition(blocks.count == 8)
        precondition(blocks[0].kind == .prose && String(blocks[0].text.characters).hasPrefix("无标题的两行\n第二行"))
        let sourceRuns = blocks[0].text.runs.compactMap(\.link)
        precondition(sourceRuns.count == 2 && sourceRuns.map(\.lastPathComponent) == meeting.lines.prefix(2).map { $0.id.uuidString })
        precondition(blocks[0].text.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        precondition(blocks[1].kind == .heading(2))
        precondition(blocks[2].quoted && blocks[2].marker == "•" && blocks[3].depth == 2)
        precondition(blocks[4].kind == .table && blocks[4].rows.count == 2 && blocks[4].rows[1].count == 3)
        precondition(blocks[4].rows[1][1].characters.isEmpty && blocks[4].rows[1][2].link?.lastPathComponent == meeting.lines[2].id.uuidString)
        precondition(blocks[5].kind == .code("swift") && blocks[5].text.link == nil && String(blocks[5].text.characters).contains("print(\"[00:12]\")"))
        precondition(String(blocks[6].text.characters).contains("<aside>preserved</aside>"))
        precondition(blocks[7].text.runs.compactMap(\.link).compactMap(\.scheme) == ["https","https"])
        precondition(!blocks[7].text.runs.contains { $0.imageURL != nil })
        precondition(MeetingNotes.visibleNotes(saved:"保留上次结果",streaming:"重写",busy:true) == "保留上次结果")
        precondition(MeetingNotes.visibleNotes(saved:"",streaming:"首稿",busy:true) == "首稿")
        precondition(MeetingNotes.visibleNotes(saved:"",streaming:"过期缓存",busy:false) == "")
        func status(_ busy:Bool = false,_ streaming:Bool = false, _ checking:Bool = false,
                    _ configured:Bool = true, _ checked:Bool = true, _ error:Bool = false, _ state:String? = nil) -> AgentNotesStatus {
            AgentNotesStatus(configured:configured,checking:checking,checked:checked,connectionFailed:error,busy:busy,streaming:streaming,summaryState:state)
        }
        precondition(status(true) == .connecting && status(true,true) == .writing && status(false,false,true) == .connecting)
        precondition(status(false,false,false,false) == .unconfigured && status(false,false,false,true,false) == .unverified)
        precondition(status(false,false,false,true,false,true) == .offline && status(false,false,false,true,true,false,"retry") == .failed)
        precondition(status() == .ready)
        print("PASS: free text, Markdown blocks and inline attributes, exact citation target, safe links, retained notes and seven independent states")
    }
}
