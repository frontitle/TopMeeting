import Foundation
import AVFoundation

actor FeishuMock {
    var calls: [[String]] = []
    var payloads: [String] = []
    var fail = false
    func failNext() { fail = true }
    func count() -> Int { calls.count }
    func respond(_ args: [String],_ input: Data?) throws -> Data {
        calls.append(args)
        if let input { payloads.append(String(decoding:input,as:UTF8.self)) }
        if fail { fail = false; throw Gateway.error("Simulated response lost after sending") }
        if args.contains("+create") { return Data(#"{"ok":true,"data":{"document":{"document_id":"test-doc","url":"https://example.feishu.cn/docx/test-doc"}}}"#.utf8) }
        return Data(#"{"ok":true}"#.utf8)
    }
}

@MainActor private final class TestCapture: SpeechCapture {
    var denied = true
    var starts = 0
    override func start(url: URL, gain: Float, device: UInt32, localeIdentifier: String) async throws {
        starts += 1
        if denied { throw Gateway.error("Test microphone permission denied") }
        let format = AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
        let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:48000)!
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].update(repeating:0.05,count:Int(buffer.frameLength))
        try RecordingStorage.makeCaptureFile(at:url,inputFormat:format).write(from:buffer)
    }
    override func stop() async -> TimeInterval { 3 }
}

@MainActor private final class ResumeNotes: SummaryProvider {
    var firstRequest: CheckedContinuation<Void,Never>?
    var transcripts: [[String]] = []
    func stream(connection:SummaryConnection,meeting:Meeting,final:Bool,delta:@escaping @MainActor (String) -> Void) async throws {
        let text = meeting.lines.map(\.text)
        transcripts.append(text)
        if transcripts.count == 1 {
            await withCheckedContinuation { firstRequest = $0 }
        }
        delta(text.joined(separator:"，"))
    }
}

@main struct CoreChecks {
    static func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw NSError(domain:"CoreChecks",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }
    }

    @MainActor static func checkHistoricalRecordingCompression(at root: URL) async throws {
        let store = MeetingStore(root:root)
        store.create()
        let id = store.current!.id
        let clips = ["first","second"].map { root.appendingPathComponent($0 + ".caf") }
        let shared = root.appendingPathComponent("shared.caf")
        let external = root.deletingLastPathComponent().appendingPathComponent("external.caf")
        let link = root.appendingPathComponent("link.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate:48000,channels:1)!
        let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:96000)!
        buffer.frameLength = buffer.frameCapacity
        buffer.floatChannelData![0].update(repeating:0.125,count:Int(buffer.frameLength))
        for url in clips + [shared,external] {
            let file = try AVAudioFile(forWriting:url,settings:format.settings)
            try file.write(from:buffer)
            file.close()
        }
        try FileManager.default.createSymbolicLink(at:link,withDestinationURL:external)
        let originals = try [shared,external].map { try Data(contentsOf:$0) }
        let before = try clips.reduce(0) { try $0 + Data(contentsOf:$1).count }
        let paths = (clips + [clips[0],shared,link,external,root.appendingPathComponent("missing.caf")]).map(\.path)
        store.update { $0.audioSegments = paths; $0.lines = [Line(time:0,speaker:"A",text:"Keep this text")] }
        store.create(); store.update { $0.audioPath = shared.path }
        store.selected = id
        store.recording = true
        let blocked = await store.compactRecordings(in:id)
        try check(blocked == nil,"Active recording allowed archive compression")
        store.recording = false
        async let first = store.compactRecordings(in:id)
        async let second = store.compactRecordings(in:id)
        let completed = await [first,second].compactMap { $0 }
        let after = try clips.reduce(0) { try $0 + Data(contentsOf:$1).count }
        try check(completed.count == 1 && completed[0].saved == before - after && before > after && completed[0].failed == 4,
                  "Duplicate request or failed segments distorted the reclaimed space")
        let preserved = try [shared,external].map { try Data(contentsOf:$0) }
        let linkTarget = try FileManager.default.destinationOfSymbolicLink(atPath:link.path)
        try check(preserved == originals && linkTarget == external.path,"Compression changed a shared or external recording")
        let archived = MeetingStore(root:root).meetings.first(where:{ $0.id == id })
        try check(archived?.recordingPaths == paths && archived?.lines.first?.text == "Keep this text","Compression changed meeting metadata")
        let repeatRun = await store.compactRecordings(in:id)
        try check(repeatRun?.saved == 0 && repeatRun?.failed == 4 && store.compactingMeetingID == nil,
                  "Retry recompressed finished audio or left the meeting locked")
    }

    @MainActor static func checkDirectory(at root: URL) throws {
        let store = MeetingStore(root:root)
        let first = try store.addLibraryPerson("张宁"), second = try store.addLibraryPerson("张宁")
        store.create()
        let meetingID = store.current!.id
        store.update {
            $0.lines = [Line(time:1,speaker:"张宁",text:"甲",personID:first),Line(time:2,speaker:"张宁",text:"旧标签")]
            $0.voiceNames = [first:"张宁",second:"张宁"]
        }
        try store.renameLibraryMeeting(meetingID,to:"产品周会")
        let beforeProject = Gateway.notesSignature(meeting:store.current!,final:true)
        try store.setLibraryProject(meetingID,to:" 产品实验 ")
        try check(store.current?.matchesSearch("产品实验 甲") == true && Gateway.notesSignature(meeting:store.current!,final:true) == beforeProject,"Project metadata was not searchable or invalidated agent notes")
        try store.renameLibraryPerson(first,to:"张宁（设计）")
        try store.setLibraryFavorite(first,true)
        try check(store.current?.title == "产品周会" && store.current?.attributedLines.map(\.speaker) == ["张宁（设计）","张宁"],"Contact rename changed an unlinked same-name speaker")
        try check(store.libraryPeople.first?.id == first && store.libraryPeople.first?.meetingIDs == [meetingID],"Favorite or attendance index missing")
        try check(store.libraryPeople.first(where:{ $0.id == second })?.meetingIDs.isEmpty == true,"Model roster alone counted as attendance")
        try check(store.libraryPeople.contains(where:{ $0.name == "张宁" && !$0.canManage && $0.meetingIDs == [meetingID] }),"Legacy text label gained a voice identity")
        let stale = MeetingStore(root:root)
        try store.mergeLibraryPerson(first,into:second)
        do { _ = try stale.addLibraryPerson("并发写入"); throw Gateway.error("stale directory write accepted") }
        catch { try check(error.localizedDescription != "stale directory write accepted","Stale writer replaced contact edits") }
        let loaded = MeetingStore(root:root)
        try check(!loaded.libraryPeople.contains(where:{ $0.id == first }) && loaded.libraryPeople.first?.id == second && loaded.libraryPeople.first?.favorite == true && loaded.current?.resolvedSpeaker(first) == second,"Person merge or favorite lost on restart")
        loaded.trash(meetingID)
        try check(loaded.libraryPeople.first?.meetingIDs.isEmpty == true,"Trash leaked into person history")
        loaded.recording = true; loaded.restore(meetingID)
        try check(loaded.meetings.first?.deletedAt != nil && !loaded.canManageLibrary,"Restoring while recording switched sessions")
        loaded.recording = false; loaded.restore(meetingID)
        try check(loaded.libraryPeople.first?.meetingIDs == [meetingID],"Restoring a meeting did not restore its person relationship")
    }

    @MainActor static func checkTrashWriteConflicts(at root: URL) throws {
        let store = MeetingStore(root:root)
        store.create()
        let id = store.current!.id
        let audio = root.appendingPathComponent("original.caf")
        let bytes = Data([1,2,3,4])
        try bytes.write(to:audio)
        store.update { $0.audioPath = audio.path; $0.notes = "确认的纪要" }
        store.add("原文",speaker:"甲")
        for restoring in [false,true] {
            let stale = MeetingStore(root:root)
            if restoring { stale.showTrash(true) }
            let writer = MeetingArchive(directory:root)
            var edited = try writer.load()
            edited[0].title += "!"
            try writer.save(edited)
            if restoring { stale.restore(id) } else { stale.trash(id) }
            try check(stale.selected == id && stale.showingTrash == restoring && (stale.current?.deletedAt != nil) == restoring,"Failed trash change switched the UI")
            try check(stale.current?.title != edited[0].title && stale.notice?.isEmpty == false,"An external archive change was lost or hidden")
            let fresh = MeetingStore(root:root)
            if restoring { fresh.showTrash(true); fresh.restore(id) } else { fresh.trash(id) }
            try check(restoring ? fresh.selected == id : fresh.selected == nil,"Deleting the last meeting or restoring it left a stale selection")
            let saved = try MeetingArchive(directory:root).load()[0]
            try check((saved.deletedAt != nil) != restoring && saved.lines.first?.text == "原文" && saved.notes == "确认的纪要" && saved.recordingPaths == [audio.path],"Trash lost the recording reference, transcript or notes")
            let original = try Data(contentsOf:audio)
            try check(original == bytes,"Moving the meeting damaged its original audio")
        }
    }

    @MainActor static func checkNewRecording(at root: URL) async throws {
        let capture = TestCapture()
        let store = MeetingStore(root:root,reviewResources:nil,speechCapture:capture)
        store.feishuAutoSync = false
        store.documentAutomatic = [:]
        store.create()
        let existing = store.current!.id
        store.update { $0.project = "保留项目" }
        for _ in 0..<2 {
            store.startNewRecording()
            while store.starting { await Task.yield() }
            try check(!store.recording && store.selected == existing && store.meetings.count == 1,"A denied recording created a draft or changed the selected meeting")
        }
        let archived = try MeetingArchive(directory:root).load()
        try check(archived.count == 1 && archived[0].recordingPaths.isEmpty,"A failed capture reached the archive")
        capture.denied = false
        store.startNewRecording(); store.startNewRecording()
        while store.starting { await Task.yield() }
        try check(store.recording && store.meetings.count == 2 && store.selected != existing && capture.starts == 3,"New recording appended to history or a double click opened two sessions")
        try check(store.current?.recordingPaths.count == 1 && store.meetings.last?.project == "保留项目","The recent meeting lost its metadata")
        store.toggleRecording()
        while store.ending { await Task.yield() }
        store.create()
        let draft = store.current!.id
        store.startNewRecording()
        while store.starting { await Task.yield() }
        try check(store.selected == draft && store.meetings.count == 3,"Starting from a blank draft duplicated it")
        store.toggleRecording()
        while store.ending { await Task.yield() }
        var unnamed = Meeting()
        unnamed.lines = [Line(time:0,speaker:"甲",text:"临时字幕",live:true),Line(time:1,speaker:"乙",text:"  预算\n调整  ")]
        try check(unnamed.sidebarTitle == "预算 调整" && unnamed.title == "未命名会议","Recent recordings used partial captions or overwrote the title")
        unnamed.title = " 研发例会 "
        try check(unnamed.sidebarTitle == "研发例会","An authored title was displaced by speech")
        var labeled = Meeting()
        labeled.voiceNames = ["participant":"已标记"]
        try check(!labeled.isEmptyRecordingDraft,"A meeting with a named participant qualified as an unused draft")
    }

    @MainActor static func checkResumeMeeting(at root:URL) async throws {
        func waitUntil(line: Int = #line, _ condition:() -> Bool) async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while !condition() {
                guard ContinuousClock.now < deadline else { throw Gateway.error("Timed out waiting for resume state at line \(line)") }
                try await Task.sleep(for:.milliseconds(5))
            }
        }
        let capture = TestCapture(), notes = ResumeNotes()
        let store = MeetingStore(root:root,reviewResources:nil,speechCapture:capture)
        store.documentAutomatic = [:]; store.feishuAutoSync = false
        store.summaryProvider = notes; store.base = "https://example.invalid"; store.token = "fixture"
        store.create()
        try check(!store.canResumeMeeting,"An empty draft offered to resume")
        capture.denied = false
        store.startNewRecording()
        try await waitUntil { !store.starting }
        let id = store.current!.id, oldPath = store.current!.recordingPaths[0]
        let oldURL = URL(fileURLWithPath:oldPath)
        let beforeSize = try oldURL.resourceValues(forKeys:[.fileSizeKey]).fileSize!
        let oldAudio = try decodedFixture(oldURL)
        let first = UUID(), second = UUID()
        capture.onText?(first,"上半场",true,0.5)
        store.update {
            $0.title = "项目复盘"; $0.notes = "已保存纪要"; $0.voiceNames = ["guest":"林悦"]
        }
        store.toggleRecording()
        try await waitUntil { !store.ending && notes.firstRequest != nil }
        try await waitUntil {
            let size = (try? FileManager.default.attributesOfItem(atPath:oldPath)[.size]) as? NSNumber
            return size.map { $0.intValue < beforeSize } ?? false
        }
        try check(store.canResumeMeeting && store.current?.duration == 3,"A stopped meeting could not be resumed")
        capture.denied = true; store.resumeMeeting()
        try await waitUntil { !store.starting }
        try check(store.canResumeMeeting && store.current?.recordingPaths == [oldPath] && store.current?.notes == "已保存纪要" && store.busy,
                  "A denied resume modified the meeting or canceled its pending summary")
        capture.denied = false
        store.resumeMeeting(); store.resumeMeeting()
        try await waitUntil { !store.starting }
        store.resumeMeeting()
        try check(store.recording && store.selected == id && store.meetings.count == 1 && capture.starts == 3 && !store.canResumeMeeting,
                  "Repeat resume created another meeting, ended capture or opened a second session")
        notes.firstRequest?.resume(); notes.firstRequest = nil
        await Task.yield()
        try check(store.current?.summaryState == "live" && store.current?.notes == "已保存纪要" && !store.busy,
                  "A late final summary replaced the state or notes of a resumed meeting")
        capture.onText?(second,"下半场",true,0.25)
        capture.onWords?(second,[SpeechWord(text:"下半场",start:0.25,end:1)])
        store.toggleRecording()
        try await waitUntil { !store.ending && !store.busy }
        let saved = try MeetingArchive(directory:root).load()[0]
        let audioAfterResume = try decodedFixture(oldURL)
        try check(saved.id == id && saved.title == "项目复盘" && saved.voiceNames?["guest"] == "林悦" &&
                  saved.duration == 6 && saved.recordingPaths.count == 2 && saved.recordingPaths.first == oldPath && audioAfterResume == oldAudio,
                  "Resuming replaced the original audio, identity, duration or metadata")
        try check(saved.lines.map(\.id) == [first,second] && saved.lines.last?.time == 3.25 && saved.lines.last?.words?.last?.end == 4 &&
                  saved.notes == "上半场，下半场" && notes.transcripts == [["上半场"],["上半场","下半场"]],
                  "The resumed transcript or final notes did not span both sessions")
        let clip = try RecordingClip.locate(paths:saved.recordingPaths,from:3.25,until:4)
        try check(clip.url.path == saved.recordingPaths.last && clip.offset == 0.25,"Resumed transcript played the wrong audio")

        // An interruption can leave a clock checkpoint older than the saved CAF frames.
        store.update { $0.summaryState = "live"; $0.duration = 4 }
        let loaded = MeetingStore(root:root,reviewResources:nil,speechCapture:capture)
        loaded.documentAutomatic = [:]; loaded.feishuAutoSync = false; loaded.base = ""; loaded.token = ""
        loaded.resumeMeeting()
        try await waitUntil { !loaded.starting }
        try check(loaded.recording && loaded.selected == id && loaded.elapsed == 6,"Resuming after restart overlapped saved audio")
        loaded.toggleRecording()
        try await waitUntil { !loaded.ending }
        try check(loaded.current?.duration == 9,"Recovered recording checkpoint did not carry through stop")
        loaded.trash(id); loaded.showTrash(true); loaded.resumeMeeting()
        try check(!loaded.canResumeMeeting && !loaded.recording && !loaded.starting && capture.starts == 4,"A deleted meeting resumed")
    }

    @MainActor static func checkReviewedSpeakerSplit(at root: URL) throws {
        let store = MeetingStore(root:root)
        store.create()
        func turn(_ a: Double, _ b: Double, _ ids: [String], overlap: Bool = false) -> VoiceTurn {
            VoiceTurn(start:a,end:b,speakers:ids,speakerIDs:ids,confidence:0.8,overlap:overlap)
        }
        let raw = [turn(0,2,["guest"]),turn(2,4,["guest"]),turn(4,6,["guest","third"],overlap:true),
                   turn(6,8,["third"]),turn(8,10,["guest"]),turn(10,12,["guest"]),turn(12,14,["unknown"])]
        store.update { m in
            m.duration = 14; m.audioPath = "example.wav"; m.voiceTurns = raw; m.voiceAliases = ["guest":"named"]
            m.voiceNames = ["named":"Original"]
            m.lines = [Line(time:0,speaker:"未标记",text:"speech",words:[SpeechWord(text:"speech",start:0,end:1)]),
                       Line(time:10,speaker:"Manual",text:"edited",words:[SpeechWord(text:"edited",start:10,end:11)])]
        }
        let before = store.current!, spans = before.soloSpans(for:"named")
        try check(spans == [SpeakerSpan(start:0,end:4),SpeakerSpan(start:8,end:10),SpeakerSpan(start:11,end:12)],"Split candidates included protected or unrelated speech")
        var interrupted = before
        interrupted.overlapPassages = [OverlapPassage(start:1,end:1.5,tracks:[])]
        try check(interrupted.soloSpans(for:"named").prefix(2) == [SpeakerSpan(start:0,end:1),SpeakerSpan(start:1.5,end:4)],"Dropped clean speech adjacent to an interruption")
        let audioURL = root.appendingPathComponent("part-one.caf")
        let format = AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
        let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:16000)!
        buffer.frameLength = 16000
        try AVAudioFile(forWriting:audioURL,settings:format.settings).write(from:buffer)
        var resumed = before
        resumed.audioSegments = [audioURL.path,"part-two.caf"]; resumed.audioPath = nil
        try check(resumed.soloSpans(for:"named").prefix(2) == [SpeakerSpan(start:0,end:1),SpeakerSpan(start:1,end:4)],"An anchor straddled two recording files")
        let edit = SpeakerSplitEdit(source:"named",target:"split:test",name:"Second",spans:[spans[0]])
        try store.applySpeakerSplit(snapshot:before,edit:edit)
        let after = store.current!
        try check(after.voiceTurns == raw && after.lines == before.lines && after.soloSpans(for:"split:test") == [spans[0]],"Split changed raw evidence")
        try check(after.transcriptParagraphs.first?.speaker == "Second" && after.transcriptParagraphs.last?.speaker == "Manual","Visible transcript lost the split or a manual label")
        let loaded = try MeetingArchive(directory:root).load().first!
        try check(loaded.reviewedVoiceTurns == after.reviewedVoiceTurns && Array(loaded.reviewedVoiceTurns.dropFirst(2)) == Array(raw.dropFirst(2)),"Split did not round-trip or touched another speaker/overlap")
        var replayed = loaded
        replayed.voiceTurns = [turn(0,1,["new-guest"]),turn(1,3,["a","b"],overlap:true),turn(3,5,["new-guest"])]
        let replayedIDs = replayed.reviewedVoiceTurns.map { replayed.namesFor($0).ids }
        try check(replayedIDs == [["split:test"],["a","b"],["split:test"],["new-guest"]],"Replay discarded the approved split or relabeled overlap/outside speech")
        var staleAccepted = false
        do { try store.applySpeakerSplit(snapshot:before,edit:edit); staleAccepted = true } catch {}
        try check(!staleAccepted,"Applied a stale or repeated speaker split")
        store.undoLastSpeakerSplit(in:before.id)
        try check(store.current?.reviewedVoiceTurns == raw && store.current?.transcriptParagraphs.first?.speaker == "Original","Undo lost the previous attribution")
    }

    @MainActor static func checkSpeakerEditsAcrossMeetings(at root: URL) throws {
        let store = MeetingStore(root:root)
        store.create()
        let first = store.current!.id
        store.add("初稿",speaker:"甲")
        let line = store.current!.lines[0]
        let manual = "manual:" + line.id.uuidString
        let person = VoiceProfile(id:"profile-b",name:"乙",seconds:0)
        try store.correctWord(lineID:line.id,expected:line.text,range:NSRange(location:0,length:2),replacement:"定稿",remember:false)
        store.chooseSpeaker(source:manual,person:person)
        store.select(first)
        try check(!store.correctionStatus.isEmpty && !store.identityMessage.isEmpty,"Reselecting the same meeting lost feedback")
        store.create()
        let second = store.current!.id
        try check(store.correctionStatus.isEmpty && store.identityMessage.isEmpty,"The new meeting exposed a previous correction")

        store.voiceReady = true
        store.select(first)
        store.createPersonFromSpeaker(manual,name:"丙")
        store.select(second)
        store.trash(first)
        try check(store.identityBusy && store.meetings.first(where:{$0.id == first})?.deletedAt == nil,"Removed a meeting while its identity write was in flight")
        store.handleVoice(VoicePacket(type:"contact",meetingID:first.uuidString,personID:"profile-c",personName:"丙"))
        try check(!store.identityBusy && store.identityMessage.isEmpty && store.meetings.first(where:{$0.id == first})?.lines.first?.speaker == "丙","Late contact receipt updated or appeared in the wrong meeting")
        store.select(first)
        store.undoSpeakerIdentity()
        store.select(second)
        store.handleVoice(VoicePacket(type:"error",message:"旧会议错误",requestID:"identity"))
        try check(!store.identityBusy && store.identityMessage.isEmpty,"Late identity failure appeared in another meeting")

        store.trash(first)
        store.showTrash(true)
        let before = store.current!
        try check(before.id == first && !store.canEditCurrentMeeting && !store.meetingSpeakers.isEmpty,"Deleted meeting roster cannot be inspected")
        store.voiceProfiles = [person]
        store.chooseSpeaker(source:manual,person:person)
        store.renameInlineSpeaker(manual,name:"丁")
        store.renameSpeaker(from:"丙",to:"丁")
        store.correct(id:line.id,text:"已改",speaker:"丁")
        store.markSpeaker(source:manual,name:"",target:person.id)
        store.markSpeaker(source:"anonymous",name:"",target:person.id)
        store.createPersonFromSpeaker(manual,name:"丁")
        store.undoSpeakerIdentity()
        try check(!store.identityBusy && store.identityMessage.isEmpty,"Deleted meeting submitted an identity change")
        let reopened = try MeetingArchive(directory:root).load().first { $0.id == first }
        try check(store.current?.lines == before.lines && reopened?.lines == before.lines && reopened?.voiceNames == before.voiceNames,"Editing a deleted participant changed the archive")
        store.restore(first)
        store.chooseSpeaker(source:manual,person:person)
        try check(store.canEditCurrentMeeting && store.current?.lines.first?.personID == person.id,"Restoring the meeting did not restore speaker editing")
    }
    @MainActor static func checkSeparatedTranscript(at root: URL) throws {
        let words = [
            SpeechWord(text:"先听。",start:1,end:2),
            SpeechWord(text:"预算",start:2.1,end:2.45), SpeechWord(text:"确定。",start:2.5,end:3.1),
            SpeechWord(text:"再说。",start:3.2,end:4)
        ]
        let mix = Line(time:1,speaker:"未标记",text:words.map(\.text).joined(),words:words)
        let later = Line(time:8,speaker:"陈老师",text:"下个议题。")
        let trackA = OverlapTrack(text:"预算确定。",speakerID:"a",label:"张老师",start:2.1,end:3.1,supported:true)
        let trackB = OverlapTrack(text:"稍等。",speakerID:nil,label:nil,start:2.4,end:2.7,supported:true)
        let passage = OverlapPassage(start:2.45,end:2.6,tracks:[trackA,trackB],needsListening:false)
        var meeting = Meeting()
        meeting.lines = [mix,later]
        meeting.overlapPassages = [passage]
        func rows(_ m: Meeting) -> [TranscriptItem] { m.transcriptItems(m.transcriptParagraphs) }
        func texts(_ m: Meeting) -> [String] { rows(m).compactMap {
            switch $0 { case .speech(let row): return row.text; case .separated(let row): return row.track.text; case .review: return nil }
        } }
        let result = rows(meeting)
        try check(texts(meeting) == ["先听。","预算确定。","稍等。","再说。","下个议题。"],"Requeue duplicated or swallowed part of a long mixed paragraph")
        try check(result.map(\.time) == [1,2.1,2.4,3.2,8] && Set(result.map(\.id)).count == result.count,"Recovered clock or row IDs were unstable")
        guard case .speech(let suffix) = result[3], let span = suffix.sourceRange,
              case .separated(let secondary) = result[2] else { throw Gateway.error("Missing editable suffix or secondary track") }
        try check((mix.text as NSString).substring(with:span) == suffix.text && secondary.index == 1 && meeting.trackName(secondary.track) == nil,"Wrong source range or invented speaker")
        let reopened = try JSONDecoder().decode(Meeting.self,from:JSONEncoder().encode(meeting))
        try check(rows(reopened).map(\.id) == result.map(\.id) && meeting.lines == [mix,later],"Reading or reopening rewrote source evidence")
        try check(!meeting.markdown.contains("稍等。") && meeting.markdown.contains(mix.text),"Unverified draft became shared text")

        let store = MeetingStore(root:root)
        store.create()
        store.update { $0.lines = meeting.lines; $0.overlapPassages = meeting.overlapPassages }
        let id = store.selected!
        try store.correctOverlapWord(secondary,in:id,expected:"稍等。",range:NSRange(location:0,length:2),replacement:"请稍等",remember:false)
        var staleRejected = false
        do { try store.correctOverlapWord(secondary,in:id,expected:"稍等。",range:NSRange(location:0,length:2),replacement:"再等等",remember:false) }
        catch { staleRejected = true }
        guard var edit = store.current?.overlapPassages?.first else { throw Gateway.error("Lost saved recovery") }
        edit.tracks[0].verified = true; edit.tracks[1].verified = true
        try check(store.correctOverlap(edit,in:id) && staleRejected,"Could not confirm result, or stale range overwrote a newer word")
        let saved = try MeetingArchive(directory:root).load().first { $0.id == id }!
        try check(saved.overlapPassages?.first?.tracks[1].original == "稍等。" && saved.corrections?.last?.preferred == "请稍等","Inline correction lost original words or meeting vocabulary")
        let expected = ["先听。","预算确定。","请稍等。","再说。","下个议题。"]
        for content in [saved.markdown,FeishuCLI.content(saved,final:true)] {
            let ranges = expected.compactMap { content.range(of:$0)?.lowerBound }
            try check(ranges.count == expected.count && ranges == ranges.sorted() && content.components(separatedBy:"预算确定。").count == 2,"Export duplicated or misplaced a verified interruption")
        }
        try check(rows(saved).map(\.id) == result.map(\.id),"Correction or reload duplicated a queued turn")
        edit.tracks[0].text = "先确定预算。"
        try check(store.correctOverlap(edit,in:id) && !texts(store.current!).contains("预算确定。"),"Correcting the recovered quote resurrected its duplicate in the mix")
        try check(store.current?.lines.first == mix,"Correction modified the raw primary mix")
        store.discardOverlap(passage.id,in:id)
        try check(texts(store.current!) == [mix.text,later.text],"Removing separation did not restore the original paragraph")

        meeting.lines[0].original = "人工修订前的词"
        try check(texts(meeting).contains(mix.text),"A human-edited primary paragraph was suppressed")
        meeting.lines = []
        meeting.overlapPassages?[0].needsListening = true
        meeting.overlapPassages?[0].tracks[0].supported = false
        meeting.overlapPassages?[0].tracks[1].supported = false
        meeting.overlapPassages?[0].participants = [OverlapParticipant(id:"a",name:"张"),OverlapParticipant(id:"b",name:"陈")]
        try check(texts(meeting).isEmpty && rows(meeting).count == 1,"Pair-only confirmation promoted unverified words")
        meeting.overlapPassages?[0].tracks[1].verified = true
        try check(texts(meeting) == ["稍等。"] && rows(meeting).count == 2,"Confirmed secondary speech missing or uncertain sibling counted")
        func lexical(_ scores: [Double]) -> [SpeechWord] {
            scores.enumerated().map { i, score in SpeechWord(text:"字",start:Double(i),end:Double(i)+1,confidence:score) }
        }
        let weak = OverlapReview.supportsQuote(lexical([0.207,0.540,0.787,0.990]))
        let strong = OverlapReview.supportsQuote(lexical([0.6,0.6,0.8,0.8,0.7,0.9]))
        try check(!weak && strong && !OverlapReview.supportsQuote([]),"A few confident syllables promoted a low-evidence quote")
        meeting.overlapPassages?[0].tracks[0].supported = strong
        meeting.overlapPassages?[0].tracks[1].supported = weak
        meeting.overlapPassages?[0].tracks[1].verified = nil
        try check(texts(meeting) == ["预算确定。"] && rows(meeting).count == 2,"A weak stem entered the queue or kept its supported sibling out")
        try check(!meeting.hasShareableTranscript,"Unreviewed detached stems made notes eligible")
        meeting.overlapPassages?[0].tracks[0].verified = true
        try check(meeting.hasShareableTranscript,"A meeting with only reviewed separated speech could not export or summarize")
        let clip = UUID()
        meeting.overlapPassages?[0].tracks[0].clip = clip
        try check(NoteTimeline(meeting).lineID(at:2) == clip && NoteTimeline(meeting).lineID(at:10) == nil,"A verified detached quote did not resolve to its audio row")
        meeting.overlapPassages?[0].tracks[0].clip = nil
        try check(NoteTimeline(meeting).lineID(at:2) == passage.id,"A legacy separated quote without a clip lost its anchor")
        meeting.lines = [mix]
        try check(NoteTimeline(meeting).lineID(at:2) == mix.id,"A separated citation superseded an existing primary source")
        store.update { $0.overlapPassages = [passage] }
        let external = MeetingArchive(directory:root)
        var newer = try external.load()
        newer[0].title = "另一窗口已更新"
        try external.save(newer)
        var conflict = passage
        conflict.tracks[1].text = "退回的校正"
        conflict.tracks[1].verified = true
        try check(!store.correctOverlap(conflict,in:id) && store.current?.overlapPassages == [passage],"Failed archive write displayed a verified phantom row")
        let padded = OverlapReview.passageWords(words,origin:10,start:12.1,end:13.1)
        try check(padded.map(\.text) == ["预算","确定。"],"Neighbouring solo speech leaked from padded stem into a quote")
    }

    // Run in a child process so the write limit only applies to the fixture.
    static func checkLimitedRecording(at url: URL) throws {
        signal(SIGXFSZ, SIG_IGN)
        var limit = rlimit()
        try check(getrlimit(RLIMIT_FSIZE, &limit) == 0, "Cannot read file size limit")
        limit.rlim_cur = 80 * 1024
        try check(setrlimit(RLIMIT_FSIZE, &limit) == 0, "Cannot set fixture write limit")
        let format = AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
        let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:4096)!
        buffer.frameLength = 4096
        let sink = AudioSink()
        sink.configure(file:try RecordingStorage.makeCaptureFile(at:url,inputFormat:format),gain:1)
        var failed = false
        for _ in 0..<20 {
            do { try sink.append(buffer) } catch { failed = true; break }
        }
        let duration = sink.closeRecording()
        let saved = try AVAudioFile(forReading:url)
        try check(failed && duration > 0 && duration == Double(saved.length)/format.sampleRate, "Partial disk write lost the retained recording duration")
    }
    /// Exercise the same store action as the transcript toolbar against real bundled runtimes.
    /// The caller supplies a recording and gets an isolated local archive to inspect.
    @MainActor static func reviewRecording(_ file: URL, app: URL, archive: URL) async throws {
        let resources = app.appendingPathComponent("Contents/Resources",isDirectory:true)
        try check(!FileManager.default.fileExists(atPath:archive.appendingPathComponent("meetings.json").path),"Choose a fresh test archive")
        let store = MeetingStore(root:archive,reviewResources:resources)
        store.create()
        let audio = try AVAudioFile(forReading:file)
        store.update { meeting in
            meeting.appendRecording(at:file.path)
            meeting.duration = Double(audio.length)/audio.processingFormat.sampleRate
            meeting.recordingLocales = [file.path:ProcessInfo.processInfo.environment["TOPMEETING_TEST_LOCALE"] ?? "zh-CN"]
        }
        let meetingID = store.selected!
        store.reviewOverlap(in:meetingID)
        while store.reviewingOverlaps.contains(meetingID) { try await Task.sleep(nanoseconds:100_000_000) }
        let saved = try MeetingArchive(directory:archive).load().first
        try check(saved?.reviewedRecordings == [file.path],store.notice ?? "Recording review did not commit")
        for track in (saved?.overlapPassages ?? []).flatMap(\.tracks) {
            guard let id = track.clip else { throw Gateway.error("Separated track missing from archive") }
            let clip = try AVAudioFile(forReading:OverlapReview.clipURL(id,in:archive))
            try check(clip.length > 0 && clip.processingFormat.channelCount == 1,"Cannot replay stored track")
        }
        store.reviewOverlap(in:meetingID)
        try check(store.reviewingOverlaps.isEmpty,"Retry reprocessed a committed recording")
        print("Reviewed \(saved?.overlapPassages?.count ?? 0) interruptions; archive at \(archive.path)")
    }

    @MainActor static func main() async throws {
        if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--review-recording" {
            let paths = CommandLine.arguments.dropFirst(2).map { URL(fileURLWithPath:$0) }
            try await reviewRecording(paths[1],app:paths[0],archive:paths[2])
            return
        }
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--limited-recording" {
            try checkLimitedRecording(at:URL(fileURLWithPath:CommandLine.arguments[2]))
            return
        }
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        defaults.set(["ding":true],forKey:"documentAutomatic")
        try check(ExternalDocumentService.selected(in:defaults) == .ding,"Single destination migration")
        defaults.set(true,forKey:"feishuAutoSync")
        try check(ExternalDocumentService.selected(in:defaults) == nil,"Multiple legacy destinations require a choice")
        defaults.set("feishu",forKey:"meetingDocumentPlatform")
        try check(ExternalDocumentService.selected(in:defaults) == .feishu,"Explicit destination takes priority")
        defaults.set("local",forKey:"meetingDocumentPlatform")
        try check(ExternalDocumentService.selected(in:defaults) == nil,"Local-only selection survives restart")
        let archiveRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:archiveRoot,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:archiveRoot) }
        try await checkRecordingStorage(at:archiveRoot)
        try checkDirectory(at:archiveRoot.appendingPathComponent("library-directory"))
        try await checkNewRecording(at:archiveRoot.appendingPathComponent("new-recording"))
        try await checkResumeMeeting(at:archiveRoot.appendingPathComponent("resume-recording"))
        let archive = MeetingArchive(directory:archiveRoot), staleArchive = MeetingArchive(directory:archiveRoot)
        _ = try archive.load(); _ = try staleArchive.load()
        var original = Meeting(); original.title = "First snapshot"
        try archive.save([original])
        var staleRejected = false
        do { try staleArchive.save([]) } catch { staleRejected = true }
        try check(staleRejected,"Stale writer replaced a newer meeting file")
        var updated = original; updated.title = "Second snapshot"
        try archive.save([updated])
        let broken = Data("incomplete".utf8)
        try broken.write(to:archiveRoot.appendingPathComponent("meetings.json"))
        let recovery = MeetingArchive(directory:archiveRoot)
        let restored = try recovery.load()
        try check(restored.first?.title == original.title && recovery.recovered,"Previous snapshot was not recovered")
        try FileManager.default.removeItem(at:archiveRoot.appendingPathComponent("meetings.previous.json"))
        try broken.write(to:archiveRoot.appendingPathComponent("meetings.json"))
        let unreadable = MeetingArchive(directory:archiveRoot)
        do { _ = try unreadable.load() } catch {}
        do { try unreadable.save([]) } catch {}
        let remaining = try Data(contentsOf:archiveRoot.appendingPathComponent("meetings.json"))
        try check(remaining == broken,"Unreadable library was overwritten")
        let clockStart = Date(timeIntervalSince1970:100)
        var recordingClock = RecordingClock(); recordingClock.start(at:clockStart)
        recordingClock.pause(at:clockStart.addingTimeInterval(10))
        try check(recordingClock.elapsed(at:clockStart.addingTimeInterval(100)) == 10,"Recording time advanced during pause")
        recordingClock.pause(at:clockStart.addingTimeInterval(90))
        recordingClock.resume(at:clockStart.addingTimeInterval(110))
        try check(recordingClock.elapsed(at:clockStart.addingTimeInterval(115)) == 15,"Resume included paused wall time")
        recordingClock.resume(at:clockStart.addingTimeInterval(120))
        recordingClock.pause(at:clockStart.addingTimeInterval(125))
        try check(recordingClock.elapsed(at:clockStart.addingTimeInterval(200)) == 25,"Second pause corrupted audio timeline")
        var gainControl = RecognitionGain()
        var quietGain: Float = 1
        for _ in 0..<50 { quietGain = gainControl.next(level:-48,peak:0.01,base:3,duration:0.05) }
        try check(quietGain > 5.5 && quietGain <= 6,"Distant voice compensation failed")
        let loudGain = gainControl.next(level:-8,peak:0.8,base:3,duration:0.05)
        try check(loudGain * 0.8 <= 0.98001,"Nearby voice clips after quiet speaker")
        for _ in 0..<100 { quietGain = gainControl.next(level:-80,peak:0.0001,base:3,duration:0.05) }
        try check(quietGain < 3.01,"Silence increased automatic gain")
        for base in ["https://meeting.example", "https://meeting.example/", "https://meeting.example/v1", "https://meeting.example/v1/", "https://meeting.example/v1/chat/completions"] {
            let value = try Gateway.endpoint(base).absoluteString
            try check(value == "https://meeting.example/v1/chat/completions","Gateway URL normalization failed")
        }
        for invalid in ["ws://meeting.example", "https://user:secret@meeting.example", "https://meeting.example?token=secret", "invalid"] {
            var rejected = false
            do { _ = try Gateway.endpoint(invalid) } catch { rejected = true }
            try check(rejected,"Unsafe URL accepted")
        }
        try check(!UtteranceBoundary.shouldFinish(hasText:true,age:10,silence:1.2,stable:3),"Brief breath split continuous speech")
        try check(!UtteranceBoundary.shouldFinish(hasText:true,age:3,silence:2.5,stable:2.5),"Short partial phrase ended too early")
        try check(!UtteranceBoundary.shouldFinish(hasText:true,age:12,silence:3,stable:0.5),"Changing caption was cut off")
        try check(UtteranceBoundary.shouldFinish(hasText:true,age:12,silence:2.3,stable:2.1),"Sustained pause never finalized")
        try check(UtteranceBoundary.shouldFinish(hasText:true,age:45,silence:0,stable:0),"Continuous speech never rotated")
        var m = Meeting(); m.context = "金额单位为万元"
        m.lines = [Line(time:12,speaker:"小王",text:"晓艾",original:"小爱")]
        m.audioSegments = ["one.caf","two.caf"]
        let decoded = try JSONDecoder().decode(Meeting.self,from:JSONEncoder().encode(m))
        try check(decoded.lines == m.lines && decoded.context == m.context && decoded.audioSegments == m.audioSegments,"Meeting persistence lost correction or audio segments")
        var continued = Meeting()
        continued.audioPath = "original.caf"
        continued.appendRecording(at:"resumed.caf")
        continued.appendRecording(at:"last.caf")
        let restoredAudio = try JSONDecoder().decode(Meeting.self,from:JSONEncoder().encode(continued))
        try check(restoredAudio.recordingPaths == ["original.caf","resumed.caf","last.caf"] && restoredAudio.audioPath == "last.caf","Continuing a legacy meeting lost the original recording")
        let audioURL = archiveRoot.appendingPathComponent("saved.caf")
        let audioFormat = AVAudioFormat(standardFormatWithSampleRate:16000,channels:1)!
        let frames = AVAudioPCMBuffer(pcmFormat:audioFormat,frameCapacity:1200)!
        frames.frameLength = 1200
        let sink = AudioSink()
        sink.configure(file:try RecordingStorage.makeCaptureFile(at:audioURL,inputFormat:audioFormat),gain:1)
        try sink.append(frames)
        try sink.append(frames)
        let savedDuration = sink.closeRecording()
        try sink.append(frames)
        let savedAudio = try AVAudioFile(forReading:audioURL)
        try check(savedAudio.length == 2400 && abs(savedDuration - Double(savedAudio.length)/16000) < 0.00001,"Duration did not match frames retained on disk")
        let limited = Process()
        limited.executableURL = URL(fileURLWithPath:CommandLine.arguments[0])
        limited.arguments = ["--limited-recording", archiveRoot.appendingPathComponent("limited.caf").path]
        try limited.run()
        limited.waitUntilExit()
        try check(limited.terminationStatus == 0,"Limited recording regression")
        let resumedURL = archiveRoot.appendingPathComponent("resumed.caf")
        try FileManager.default.copyItem(at:audioURL,to:resumedURL)
        let recordings = [audioURL.path,resumedURL.path]
        let firstClip = try RecordingClip.locate(paths:recordings, from:0.05, until:0.09)
        try check(firstClip.url == audioURL && abs(firstClip.duration - 0.04) < 0.0001,"Passage ignored the requested end")
        let boundaryClip = try RecordingClip.locate(paths:recordings, from:savedDuration, until:nil)
        try check(boundaryClip.url == resumedURL && boundaryClip.offset == 0,"Passage at a session boundary played the old recording")
        let laterClip = try RecordingClip.locate(paths:recordings, from:savedDuration + 0.05, until:4)
        try check(laterClip.url == resumedURL && abs(laterClip.offset - 0.05) < 0.0001 && abs(laterClip.duration - 0.1) < 0.0001,"Resumed passage exceeded segment bounds")
        try check((try? RecordingClip.locate(paths:recordings, from:4, until:nil)) == nil,"Out-of-range passage replayed unrelated audio")
        try check(NoteSection.parse("").isEmpty,"Empty notes produced invented board content")
        let sections = NoteSection.parse("## 决策\n尚未决定\n## 待办\n负责人待确认")
        try check(sections.map(\.title) == ["决策","待办"],"Board headings changed")
        try check(sections.last?.body == "负责人待确认","Board lost uncertainty")
        try check(clock(-1) == "00:00" && clock(3661) == "61:01","Clock formatting failed")
        for interleaved in [false,true] {
            let format = AVAudioFormat(commonFormat:.pcmFormatFloat32,sampleRate:16000,channels:2,interleaved:interleaved)!
            let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:1600)!
            buffer.frameLength = 1600
            let planes = interleaved ? 1 : 2, samples = interleaved ? 3200 : 1600
            for channel in 0..<planes { for frame in 0..<samples { buffer.floatChannelData![channel][frame] = 0.0003 } }
            let before = AudioSamples.level(buffer)
            let enhanced = AudioSamples.amplified(buffer,gain:3)!
            try check(AudioSamples.level(enhanced) > before + 9,"Quiet audio was not enhanced")
            try check(buffer.floatChannelData![0][0] == 0.0003,"Gain modified original recording buffer")
            try check(enhanced.frameLength == buffer.frameLength,"Quiet frames were dropped")
            buffer.floatChannelData![0][0] = 1
            buffer.floatChannelData![0][1] = .nan
            let limited = AudioSamples.amplified(buffer,gain:6)!
            try check(limited.floatChannelData![0][0] <= 0.98 && limited.floatChannelData![0][1] == 0,"Limiter failed")
        }
        let utterance = UUID()
        var live = Meeting()
        live.acceptSpeech(id:utterance,text:"第一位",final:false,time:0)
        live.acceptSpeech(id:utterance,text:"第一位说话人",final:false,time:0)
        live.acceptSpeech(id:utterance,text:"第一位说话人。",final:true,time:0)
        try check(live.lines.count == 1 && live.lines[0].live == false,"Streaming produced duplicate or unfinished rows")
        live.lines[0].original = live.lines[0].text; live.lines[0].text = "人工纠正"
        live.acceptSpeech(id:utterance,text:"迟到的识别结果",final:true,time:0)
        try check(live.lines[0].text == "人工纠正","Late result overwrote manual correction")
        live.acceptSpeech(id:UUID(),text:"另一位较远的发言",final:true,time:3)
        try check(live.lines.count == 2 && live.lines[1].speaker == "未标记","A second utterance was lost or falsely identified")
        var attributed = Meeting()
        let continuous = UUID()
        attributed.lines = [Line(id:continuous,time:0,speaker:"未标记",text:"甲说预算乙说进度",words:[SpeechWord(text:"甲说预算",start:0.5,end:1.5),SpeechWord(text:"乙说进度",start:2.5,end:3.5)])]
        attributed.replaceVoiceTurns([
            VoiceTurn(start:0,end:2,speakers:["甲"],speakerIDs:["a"],confidence:0.84,overlap:false),
            VoiceTurn(start:2,end:4,speakers:["乙"],speakerIDs:["b"],confidence:0.83,overlap:false)
        ],from:0)
        try check(attributed.attributedLines.map(\.speaker) == ["甲","乙"],"Continuous ASR utterance did not split by voice identity")
        try check(attributed.listeningSpeaker(at:1) == "甲","Listening label used a future speaker")
        try check(attributed.listeningSpeaker(at:3) == "乙","Listening label missed current speaker")
        try check(attributed.listeningSpeaker(at:8) == "识别说话人…","Listening label reused stale speaker after silence")
        var namedListening = attributed
        namedListening.voiceAliases = ["b":"named-b"]
        namedListening.voiceNames = ["named-b":"张经理"]
        try check(namedListening.listeningSpeaker(at:3) == "张经理","Listening label ignored renamed canonical identity")
        namedListening.voiceTurns = [VoiceTurn(start:0,end:4,speakers:["未标记"],speakerIDs:["unknown"],confidence:0,overlap:false)]
        try check(namedListening.listeningSpeaker(at:2) == "说话人待确认","Uncertain voice was presented as identified")
        namedListening.voiceTurns = [VoiceTurn(start:0,end:1.28,speakers:["未知说话人","未知说话人"],speakerIDs:["unknown","unknown"],confidence:0,overlap:true)]
        try check(namedListening.listeningSpeaker(at:1) == "重叠发言 · 说话人待确认","Unknown voices hid confirmed overlapping speech in the listening panel")
        let paragraphID = attributed.transcriptParagraphs.first?.id
        try check(attributed.transcriptParagraphs.count == 1 && attributed.transcriptParagraphs.first?.text == attributed.lines[0].text,"Voice changes fragmented the finalized paragraph")
        try check(attributed.transcriptParagraphs.first?.speakerIDs == ["a","b"],"Whole paragraph lost speaker annotations")
        try check(attributed.transcriptParagraphs.first?.speakerNames == ["a":"甲","b":"乙"],"Paragraph header lost individual names")
        attributed.lines[0].live = true
        try check(attributed.transcriptParagraphs.isEmpty,"Provisional recognition leaked into editable transcript")
        attributed.lines[0].live = false
        attributed.replaceVoiceTurns([VoiceTurn(start:2,end:4,speakers:["甲","乙"],speakerIDs:["a","b"],confidence:0.8,overlap:true)],from:2)
        try check(attributed.listeningSpeaker(at:3).hasPrefix("重叠"),"Listening label lost overlapping voices")
        try check(attributed.attributedLines.last?.overlap == true,"Overlap flag was lost in transcript alignment")
        try check(attributed.transcriptParagraphs.count == 1 && attributed.transcriptParagraphs.first?.id == paragraphID && attributed.transcriptParagraphs.first?.overlap == true,"Later overlap detection changed paragraph boundary or lost warning")
        try check(attributed.voiceTurns?.first?.speakerIDs == ["a"],"Sliding window update erased earlier speaker history")
        var interrupted = attributed
        interrupted.voiceTurns = [
            VoiceTurn(start:0,end:1.7,speakers:["甲"],speakerIDs:["a"],confidence:0.8,overlap:false),
            VoiceTurn(start:1.7,end:2.2,speakers:["甲","乙"],speakerIDs:["a","b"],confidence:0.8,overlap:true),
            VoiceTurn(start:2.2,end:4,speakers:["甲"],speakerIDs:["a"],confidence:0.8,overlap:false)
        ]
        try check(interrupted.attributedLines.allSatisfy { $0.speakerIDs == ["a"] },"An acoustic-only interruption was assigned words")
        let interruption = interrupted.transcriptParagraphs.first!
        try check(interruption.overlap && interruption.speakerIDs == ["a","b"],"A simultaneous voice between recognized words disappeared from the paragraph")
        var uncertain = interrupted
        uncertain.voiceTurns![1] = VoiceTurn(start:1.7,end:2.2,speakers:["甲","未知说话人"],speakerIDs:["a","unknown"],confidence:0,overlap:true)
        let mixed = uncertain.transcriptParagraphs[0]
        try check(mixed.hasUnconfirmedSpeech && mixed.speakerIDs == ["a"] && mixed.speakerNames == ["a":"甲"],"An unconfirmed interruption needs a hint without creating a selectable identity")
        try check(uncertain.markdown.contains("甲（部分发言身份待确认）"),"The exported mixed paragraph credited all speech to the known speaker")
        uncertain.lines[0].speaker = "手工标记"
        try check(!uncertain.transcriptParagraphs[0].hasUnconfirmedSpeech,"A reviewed speaker name is authoritative")
        try check(!uncertain.markdown.contains("部分发言身份待确认"),"Export discarded the human speaker review")
        uncertain.lines[0].personID = "manual-id"
        try check(!uncertain.transcriptParagraphs[0].hasUnconfirmedSpeech && uncertain.transcriptParagraphs[0].speakerIDs == ["manual-id"],"A reviewed person is authoritative")
        uncertain.lines[0] = attributed.lines[0]
        uncertain.voiceTurns = [VoiceTurn(start:0,end:1.7,speakers:["甲"],speakerIDs:["a"],confidence:0.8,overlap:false)]
        try check(!uncertain.transcriptParagraphs[0].hasUnconfirmedSpeech,"Missing acoustic coverage is not evidence of an unknown speaker")
        uncertain.voiceTurns?.append(VoiceTurn(start:2.2,end:4,speakers:["未知说话人"],speakerIDs:["unknown"],confidence:0,overlap:false))
        try check(uncertain.transcriptParagraphs[0].hasUnconfirmedSpeech && !uncertain.transcriptParagraphs[0].overlap,"Sequential known and unidentified speech needs a hint independently of overlap")
        uncertain.voiceTurns?.removeFirst()
        try check(uncertain.transcriptParagraphs[0].speakerIDs.isEmpty && !uncertain.transcriptParagraphs[0].hasUnconfirmedSpeech,"An entirely unidentified passage should not claim partial attribution")
        interrupted.lines[0].speaker = "人工指定"
        interrupted.lines[0].personID = "manual-id"
        try check(interrupted.transcriptParagraphs.first?.speakerIDs == ["manual-id"] && interrupted.transcriptParagraphs.first?.overlap == true,"An acoustic-only interruption overrode manually assigned identity")
        interrupted.lines[0] = attributed.lines[0]
        interrupted.voiceTurns = [VoiceTurn(start:3.49,end:5,speakers:["甲","乙"],speakerIDs:["a","b"],confidence:0.8,overlap:true)]
        try check(interrupted.transcriptParagraphs.first?.overlap == false,"A few milliseconds from the adjacent paragraph claimed overlap")
        interrupted.voiceTurns = [
            VoiceTurn(start:0,end:2,speakers:["同名"],speakerIDs:["a"],confidence:0.8,overlap:false),
            VoiceTurn(start:2,end:4,speakers:["同名"],speakerIDs:["b"],confidence:0.8,overlap:false)
        ]
        try check(interrupted.transcriptParagraphs.first?.speakerIDs == ["a","b"],"Distinct speakers with the same display name collapsed into one")
        attributed.lines[0].speaker = "人工指定"
        try check(attributed.attributedLines.first?.speaker == "人工指定","Voice matching overwrote manual speaker assignment")
        try check(attributed.transcriptParagraphs.first?.speaker == "人工指定","Paragraph annotation overrode manual speaker")
        attributed.lines[0].speaker = "未标记"
        attributed.voiceTurns = [VoiceTurn(start:0,end:4,speakers:["甲"],speakerIDs:["person-a"],confidence:0.84,overlap:false,sourceIDs:["guest-original"])]
        attributed.voiceAliases = ["guest-original":"person-a"]
        attributed.voiceNames = ["person-a":"甲","guest-original":"说话人 2"]
        try check(attributed.attributedLines.first?.speaker == "甲","Quick naming did not update historical transcript")
        var review = attributed
        review.lines.append(Line(time:4,speaker:"未标记",text:"临时字幕",live:true))
        try check(review.markdown.contains("**甲**") && !review.markdown.contains("临时字幕"),"Export lost the named speaker or exposed unfinished speech")
        review.voiceNames?["other-meeting"] = "外部人员"
        review.messages = [ChatMessage(role:"user",text:"核对发票")]
        try check(review.matchesSearch("甲 发票") && !review.matchesSearch("外部人员"),"Search included people who never spoke or ignored meeting context")
        review.lines = [Line(time:1,speaker:"甲",text:"开场"),Line(time:3,speaker:"乙",text:"继续")]
        try check(review.endOfSpeech(review.lines[0]) == 3 && review.endOfSpeech(review.lines[1]) == nil,"Legacy untimed words cannot be reviewed")
        attributed.voiceAliases = [:]
        try check(attributed.attributedLines.first?.speaker == "说话人 2","Undo could not recover pre-merge identity provenance")
        let legacyJSON = Data("{\"id\":\"00000000-0000-0000-0000-000000000001\",\"title\":\"旧会议\",\"date\":0,\"lines\":[],\"notes\":\"\",\"context\":\"\",\"duration\":0}".utf8)
        let legacy = try JSONDecoder().decode(Meeting.self,from:legacyJSON)
        try check(legacy.voiceTurns == nil,"Legacy meeting migration failed")
        var repeated = Line(time:0,speaker:"未标记",text:"小爱讨论小爱。",live:false,words:[SpeechWord(text:"小爱",start:0,end:1),SpeechWord(text:"讨论",start:1,end:2),SpeechWord(text:"小爱",start:2,end:3)])
        let originalText = repeated.text
        _ = try repeated.replaceSelection(NSRange(location:4,length:2),with:"晓艾科技",expected:originalText)
        try check(repeated.text == "小爱讨论晓艾科技。" && repeated.original == originalText,"Selected occurrence correction changed another occurrence")
        try check(repeated.words?.last?.text == "晓艾科技" && repeated.words?.last?.start == 2,"Word correction lost timestamp")
        var correctedMeeting = Meeting(); correctedMeeting.lines = [repeated]
        correctedMeeting.voiceTurns = [VoiceTurn(start:0,end:1.8,speakers:["甲"],speakerIDs:["a"],confidence:0.9,overlap:false),VoiceTurn(start:1.8,end:4,speakers:["乙"],speakerIDs:["b"],confidence:0.9,overlap:false)]
        try check(correctedMeeting.attributedLines.map(\.speaker) == ["甲","乙"],"Word correction erased speaker segmentation")
        try check(correctedMeeting.attributedLines.map(\.text).joined() == repeated.text,"Display ranges lost punctuation or corrected words")
        try check(correctedMeeting.transcriptParagraphs.count == 1 && correctedMeeting.transcriptParagraphs.first?.text == repeated.text,"Correction fragmented or truncated paragraph")
        try check(correctedMeeting.transcriptParagraphs.first?.sourceRange == NSRange(location:0,length:(repeated.text as NSString).length),"Paragraph selection no longer addresses full source")
        var rejectedStale = false
        do { _ = try repeated.replaceSelection(NSRange(location:0,length:2),with:"晓艾",expected:originalText) } catch { rejectedStale = true }
        try check(rejectedStale,"Stale text selection was applied")
        var emoji = Line(time:0,speaker:"测试",text:"你好🙂小爱")
        _ = try emoji.replaceSelection(NSRange(location:4,length:2),with:"晓艾",expected:emoji.text)
        try check(emoji.text == "你好🙂晓艾","UTF16 selection corrupted emoji")
        var liveLine = Line(time:0,speaker:"测试",text:"识别中",live:true)
        var rejectedLive = false
        do { _ = try liveLine.replaceSelection(NSRange(location:0,length:2),with:"修改",expected:liveLine.text) } catch { rejectedLive = true }
        try check(rejectedLive,"Unstable live text was modified")
        let termList = (0..<120).map { TermCorrection(heard:"错词\($0)",preferred:"术语\($0)") }
        try check(recognitionTerms(termList).count == 100 && recognitionTerms(termList).first == "术语119","ASR vocabulary order or limit failed")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        try checkSeparatedTranscript(at:root.appendingPathComponent("separated-transcript"))
        try checkTrashWriteConflicts(at:root.appendingPathComponent("meeting-trash"))
        try await checkHistoricalRecordingCompression(at:root.appendingPathComponent("legacy-audio"))
        try checkReviewedSpeakerSplit(at:root.appendingPathComponent("speaker-split"))
        try checkSpeakerEditsAcrossMeetings(at:root.appendingPathComponent("speaker-editing"))
        let store = MeetingStore(root:root)
        store.create(); let first = store.selected!
        store.add("保留原文",speaker:"测试")
        store.create(); let second = store.selected!
        store.trash(first)
        try check(store.visibleMeetings.count == 1 && store.selected == second,"Deleting another meeting changed selection")
        store.showTrash(true)
        try check(store.visibleMeetings.count == 1 && store.current?.id == first,"Deleted meeting missing from trash")
        store.restore(first)
        try check(store.current?.lines.first?.text == "保留原文" && store.visibleMeetings.count == 2,"Restore lost meeting content")
        store.recording = true; store.trash(first)
        try check(store.current?.deletedAt == nil,"Recording meeting could be deleted")
        store.recording = false; store.trash(first)
        let reloaded = MeetingStore(root:root)
        try check(reloaded.meetings.first(where:{$0.id == first})?.deletedAt != nil,"Trash state did not survive restart")
        store.create()
        store.add("小爱与小爱",speaker:"测试")
        let correctedID = store.current!.lines[0].id
        try store.correctWord(lineID:correctedID,expected:"小爱与小爱",range:NSRange(location:3,length:2),replacement:"晓艾",remember:true)
        try check(store.activeRecognitionTerms.contains("晓艾"),"Corrected term did not reach ASR hints")
        let termReload = MeetingStore(root:root)
        try check(termReload.savedTerms.contains(where:{$0.preferred == "晓艾"}),"ASR vocabulary was not persisted")
        try check(Gateway.prompt(meeting:store.current!,transcript:store.current!.lines[0].text,final:true).contains("小爱 → 晓艾"),"Correction did not reach AI meeting context")
        // All previously labelled people are selectable before the acoustic engine starts.
        store.update { $0.lines.append(Line(time:9,speaker:"张老师",text:"测试")) }
        try check(store.allPeople.contains(where: { $0.name == "张老师" }),"Manual speaker missing from shared picker")
        let known = store.allPeople.first { $0.name == "张老师" }!
        let unlabelled = Line(time:10,speaker:"未标记",text:"再发言")
        store.update { $0.lines.append(unlabelled) }
        store.chooseSpeaker(source:"manual:"+unlabelled.id.uuidString,person:known)
        try check(store.current!.lines.last?.speaker == "张老师","Existing manual speaker not reusable without voice engine")
        let peopleReload = MeetingStore(root:root)
        try check(peopleReload.allPeople.contains(where: { $0.name == "张老师" }),"People list did not survive restart")
        // A separated voice can be corrected without overwriting the original mix or
        // creating a second copy of a meeting participant. Unreviewed text stays local.
        let trackA = OverlapTrack(text:"第一路草稿",speakerID:known.id,label:known.name)
        let trackB = OverlapTrack(text:"需要校对",speakerID:nil,label:nil)
        var exchange = OverlapPassage(start:10.2,end:11.5,tracks:[trackA,trackB],needsListening:true)
        store.update { m in m.duration = 15; m.overlapPassages = [exchange] }
        let originalLine = store.current!.lines.last!
        try check(store.current!.groupedOverlapPassages[originalLine.id]?.first?.id == exchange.id,"Legacy paragraph lost its overlap review")
        try check(!store.current!.markdown.contains("第一路草稿"),"Export presented draft words as verified")
        let draftSignature = Gateway.notesSignature(meeting:store.current!,final:true)
        exchange.tracks[1].text = "确认后的第二路"
        exchange.tracks[1].label = "陈老师"
        exchange.tracks[1].verified = true
        store.correctOverlap(exchange,in:store.current!.id)
        let reviewed = try MeetingArchive(directory:root).load().first(where:{ $0.id == store.current!.id })!
        try check(reviewed.overlapPassages?.first?.needsListening == true && !reviewed.markdown.contains("第一路草稿") && reviewed.lines.last == originalLine,"A track correction promoted the other draft or overwrote the source")
        try check(reviewed.overlapPassages?.first?.tracks.last?.verified == true && reviewed.markdown.contains("确认后的第二路"),"Corrected speech was lost in export")
        try check(Gateway.notesSignature(meeting:reviewed,final:true) != draftSignature && FeishuCLI.content(reviewed,final:true).contains("确认后的第二路"),"Confirmed tracks were missing from notes or documents")
        try check(reviewed.matchesSearch("陈老师 第二路") && store.allPeople.contains(where:{ $0.name == "陈老师" }),"Corrected track participant cannot be found")
        let pair = [OverlapParticipant(id:known.id,name:known.name),OverlapParticipant(id:"name:陈老师",name:"陈老师")]
        try store.confirmOverlapPair(pair,start:exchange.start,end:exchange.end,in:reviewed.id,passageID:exchange.id,lineID:nil)
        let paired = try MeetingArchive(directory:root).load().first(where:{ $0.id == reviewed.id })!
        try check(paired.confirmedOverlapText.contains("00:10.20–00:11.50") && paired.confirmedOverlapText.contains("张老师 + 陈老师 同时发言") && !paired.confirmedOverlapText.contains("第一路草稿") && paired.lines.last == originalLine,"Group confirmation lost the time or attributed draft words")
        try store.removeOverlapPair(exchange.id,in:reviewed.id)
        try check(store.current?.overlapPassages?.first?.tracks == reviewed.overlapPassages?.first?.tracks,"Removing pair label removed separated tracks")
        var rejectedDuplicate = false
        do { try store.confirmOverlapPair([pair[0],pair[0]],start:10.4,end:10.8,in:reviewed.id,passageID:nil,lineID:originalLine.id) }
        catch { rejectedDuplicate = true }
        try check(rejectedDuplicate,"Accepted one person as two participants")
        try store.confirmOverlapPair(pair,start:10.4,end:10.8,in:reviewed.id,passageID:nil,lineID:originalLine.id)
        try store.confirmOverlapPair(pair,start:10.4,end:10.8,in:reviewed.id,passageID:nil,lineID:originalLine.id)
        let manual = store.current!.overlapPassages!.first(where:{ $0.tracks.isEmpty })!
        try check(store.current?.overlapPassages?.count == 2 && manual.participants == pair,"Manual interval was duplicated or lost its pair")
        try store.removeOverlapPair(manual.id,in:reviewed.id)
        try store.confirmOverlapPair(pair,start:exchange.start,end:exchange.end,in:reviewed.id,passageID:exchange.id,lineID:nil)
        store.discardOverlap(exchange.id,in:reviewed.id)
        try check(store.current?.overlapPassages?.first?.participants == pair && store.current?.overlapPassages?.first?.tracks.isEmpty == true,"Discarding separated tracks erased a confirmed pair")
        try store.removeOverlapPair(exchange.id,in:reviewed.id)
        try check(store.current!.overlapPassages?.isEmpty == true && store.current!.lines.last == originalLine,"Dismissing a false interruption damaged the source")
        var anchorMeeting = Meeting()
        let before = Line(time:31,speaker:"许老师",text:"前文",words:[SpeechWord(text:"前文",start:31,end:32)],personID:"named")
        let after = Line(time:38,speaker:"许老师",text:"后文",words:[SpeechWord(text:"后文",start:38,end:39)],personID:"named")
        anchorMeeting.lines = [before,after]
        try check(anchorMeeting.contextSpeaker(at:[31.5,38.5])?.id == "named","Two independently labelled anchors lost their person's identity")
        try check(anchorMeeting.contextSpeaker(at:[31.1,31.8]) == nil,"The same paragraph supplied both identity anchors")
        anchorMeeting.lines[1].personID = nil
        try check(anchorMeeting.contextSpeaker(at:[31.5,38.5]) == nil,"An automatic or unlabelled anchor supplied a person's name")
        anchorMeeting.lines[1].personID = "different"
        try check(anchorMeeting.contextSpeaker(at:[31.5,38.5]) == nil,"Two disagreeing anchors supplied a name")
        let evidence = [SpeechWord(text:"词",start:1,end:2,confidence:0.9)]
        try check(OverlapReview.wordRanges(evidence,origin:2,start:3.5,end:5) == [3.5...4],"Word timing escaped the supported region")
        try check(OverlapReview.wordRanges(evidence,origin:2,start:4,end:5).isEmpty,"Context outside the interruption was attributed")
        try check(OverlapReview.wordRanges([SpeechWord(text:"嗯",start:1,end:2,confidence:0.2)],origin:0,start:0,end:3).isEmpty,"Uncertain text promoted a speaker")
        try check(OverlapReview.simultaneousWords([[1...2,3...4],[2.1...2.9]]) == nil,"A pause between words was counted as overlapping speech")
        try check(OverlapReview.simultaneousWords([[1...2,3...4],[1.6...2.2,2.5...3.2]]) == 1.6...2,"Shared word timing was not clipped to the strongest concurrent speech")
        let fakeCLI = root.appendingPathComponent("fake-feishu")
        let fakeProgram = """
        #!/usr/bin/env python3
        import json,os,sys
        print(json.dumps({'ok':True,'args':sys.argv[1:],'input':sys.stdin.read() if '--content' in sys.argv else '', 'file_exists':os.path.isfile(sys.argv[sys.argv.index('--file')+1]) if '--file' in sys.argv else False}))
        """
        try Data(fakeProgram.utf8).write(to:fakeCLI)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:fakeCLI.path)
        let nativeCLI = FeishuCLI(executable:fakeCLI,boundAppID:"cli_fixture")
        let stdinProbe = try FeishuCLI.receipt(await nativeCLI.run(["--content","-"],Data("会议<&>\n第二行".utf8)))
        try check(Array(((stdinProbe["args"] as? [String]) ?? []).prefix(2)) == ["--profile","topmeeting-cli_fixture"],"Feishu command escaped the chosen app profile")
        try check(stdinProbe["input"] as? String == "会议<&>\n第二行","Native CLI stdin lost Unicode or newlines")
        let pathProbe = root.appendingPathComponent("附件 含空格.caf"); try Data([1]).write(to:pathProbe)
        let fileProbe = try FeishuCLI.receipt(await nativeCLI.run(["--file",pathProbe.path],nil))
        try check(fileProbe["file_exists"] as? Bool == true,"CLI relative attachment path failed")
        var missingReceiptRejected = false
        do { _ = try FeishuCLI.receipt(Data("{}".utf8)) } catch { missingReceiptRejected = true }
        try check(missingReceiptRejected,"Missing cloud receipt falsely accepted")
        let identityStore = MeetingStore(root:root.appendingPathComponent("identity-ui"))
        identityStore.create()
        identityStore.update { m in
            m.voiceAliases = ["guest-shadow":"guest-a"]
            m.voiceNames = ["guest-a":"甲","guest-b":"乙","guest-c":"丙"]
            m.voiceTurns = [VoiceTurn(start:0,end:1,speakers:["甲"],speakerIDs:["guest-a"],confidence:0.9,overlap:false),
                            VoiceTurn(start:1,end:2,speakers:["乙"],speakerIDs:["guest-b"],confidence:0.9,overlap:false),
                            VoiceTurn(start:2,end:3,speakers:["丙"],speakerIDs:["guest-c"],confidence:0.9,overlap:false),
                            VoiceTurn(start:3,end:4,speakers:["重复候选"],speakerIDs:["guest-shadow"],confidence:0.9,overlap:false)]
        }
        try check(identityStore.discoveredSpeakers.count == 3,"Canonical duplicate counted as another meeting participant")
        let mock = FeishuMock()
        store.feishuClient = FeishuCLI(run: { try await mock.respond($0,$1) })
        store.feishuReady = true; store.feishuAutoSync = false; store.feishuUploadAudio = true
        let fakeAudio = root.appendingPathComponent("录音 空格.caf"); try Data([1,2,3]).write(to:fakeAudio)
        store.update { $0.notes = "## 已明确决策\n保留原文 <script>&\n## 行动待办\n负责人待确认"; $0.summaryState = "complete"; $0.audioSegments = [fakeAudio.path] }
        let syncID = store.current!.id
        await store.performFeishuSync(id:syncID,final:true)
        try check(store.current!.feishu?.id == "test-doc" && store.current!.feishu?.pending == nil,"Feishu state not persisted")
        try check(store.current!.feishu?.attachments == [fakeAudio.path],"Audio receipt missing")
        let count = await mock.count()
        try check(count == 4,"Expected create, transcript, board and audio")
        await store.performFeishuSync(id:syncID,final:true)
        let afterRepeat = await mock.count()
        try check(afterRepeat == count,"Unchanged sync duplicated cloud content")
        try check(FeishuCLI.content(store.current!,final:true).contains("&lt;script&gt;&amp;"),"Transcript XML not escaped")
        try check(!FeishuCLI.board(Meeting()).contains("whiteboard"),"Empty notes invented board")
        try check(FeishuCLI.safeDocumentURL("https://evil.example/docx/test") == nil,"Untrusted recovery link accepted")
        await mock.failNext()
        store.update { $0.lines.append(Line(time:15,speaker:"张老师",text:"修订后的内容")) }
        await store.performFeishuSync(id:syncID,final:true)
        try check(store.current!.feishu?.pending == "追加会议记录","Uncertain write was falsely acknowledged")
        let failedCount = await mock.count()
        await store.performFeishuSync(id:syncID,final:true)
        let afterBlocked = await mock.count()
        try check(afterBlocked == failedCount,"Uncertain write was automatically resent")
        store.acceptFeishuPending()
        await store.performFeishuSync(id:syncID,final:true)
        let afterConfirmed = await mock.count()
        try check(afterConfirmed == failedCount,"Confirmed write was duplicated")
        let syncReload = MeetingStore(root:root)
        try check(syncReload.current?.feishu?.attachments == [fakeAudio.path],"Cloud receipts lost on restart")
        store.feishuReady = false
        let base = "http://127.0.0.1:" + (ProcessInfo.processInfo.environment["TOPMEETING_TEST_GATEWAY_PORT"] ?? "19876")
        try await Gateway.probe(base:base,token:"local-test-only")
        let legacyProbe = try await Gateway.probe(base:base+"/legacy",token:"local-test-only")
        try check(legacyProbe == .chatEndpoint,"Chat-only gateway incorrectly rejected")
        for (path,expected) in [("auth","认证失败"),("off","未提供对话 HTTP 接口"),("html","网页")] {
            var message = ""
            do { try await Gateway.probe(base:base+"/"+path,token:"local-test-only") } catch { message = error.localizedDescription }
            try check(message.contains(expected),"Connection error did not distinguish \(path)")
        }
        var result = ""
        try await Gateway.stream(base:base,token:"local-test-only",agent:"openclaw/default",meeting:m) { result += $0 }
        try check(result == "## 决策\n尚未决定","SSE stream did not preserve content")
        var compatibleResult = ""
        try await Gateway.stream(base:base,token:"local-test-only",agent:"compatible-test",meeting:m,provider:.compatible) { compatibleResult += $0 }
        try check(compatibleResult == result,"Compatible model stream failed")
        var oneShot = ""
        try await Gateway.stream(base:base,token:"local-test-only",agent:"one-shot",meeting:m) { oneShot += $0 }
        try check(oneShot == "  一句话。\n\n| 名称 | 值 |\n| --- | --- |\n| 试验 | 3 |\n","Agent body or whitespace changed, or a private content block leaked")
        var englishMeeting = m; englishMeeting.summaryLanguage = "en"
        try check(Gateway.prompt(meeting:englishMeeting,transcript:"晓艾",final:true).contains("English"),"English summary instruction missing")
        for meeting in [m,englishMeeting] {
            let instructions = Gateway.prompt(meeting:meeting,transcript:"晓艾",final:true)
            try check(!instructions.contains("使用二级标题") && !instructions.contains("use headings:"),"Agent still receives a fixed notes schema")
        }
        let connection = SummaryConnection(kind:.compatible,base:base,token:"secret-a",model:"a")
        try check(connection.cacheKey == SummaryConnection(kind:.compatible,base:base,token:"secret-b",model:"a").cacheKey,"Credential leaked into cache identity")
        try check(connection.cacheKey != SummaryConnection(kind:.compatible,base:base,token:"secret-a",model:"b").cacheKey,"Model changes reuse summary identity")
        var searchable = Meeting(); searchable.title = "产品讨论"; searchable.notes = "负责人林悦"
        try check(searchable.matchesSearch("产品 林悦"),"Library search did not combine title and notes")
        try check(!searchable.matchesSearch("产品 不存在"),"Library search ignored a term")
        for agent in ["fail","limited"] {
            var rejected = false
            do { try await Gateway.stream(base:base,token:"local-test-only",agent:agent,meeting:m) { _ in } } catch { rejected = true }
            try check(rejected,"Truncated stream was accepted for \(agent)")
        }
        store.base = base; store.token = "local-test-only"; store.select(second)
        store.update { $0.lines = m.lines }
        store.recording = true
        store.toggleRecording()
        for _ in 0..<150 {
            if store.current?.summaryState == "complete" { break }
            try await Task.sleep(nanoseconds:20_000_000)
        }
        try check(!store.recording && store.current?.summaryState == "complete","Ending meeting did not trigger a final summary")
        try check(store.connectionChecked && !store.connectionFailed,"An actual agent response did not confirm connectivity")
        let summarizedAt = store.current!.summarizedAt
        store.analyze(final:true)
        try check(!store.busy && store.current!.summarizedAt == summarizedAt,"Unchanged summary was resubmitted")
        let legacyFingerprint = Gateway.notesSignature(meeting:store.current!,final:true,legacy:true) + ":" + store.summaryConnection.cacheKey
        store.update { $0.summaryFingerprint = legacyFingerprint }
        store.analyze(final:true)
        try check(!store.busy && store.current!.summarizedAt == summarizedAt && store.current!.summaryFingerprint?.hasPrefix("v2:") == true,"Upgrading re-submitted a saved summary")
        let reloadedSummary = MeetingStore(root:root)
        reloadedSummary.select(second); reloadedSummary.base = base; reloadedSummary.token = "local-test-only"
        reloadedSummary.analyze(final:true)
        try check(!reloadedSummary.busy,"Summary deduplication was lost on reload")
        let archivedText = "历史对话仅用于本地导出"
        store.update { $0.messages = [ChatMessage(role:"assistant",text:archivedText)] }
        let oldMeeting = MeetingStore(root:root).meetings.first(where:{$0.id == second})!
        try check(oldMeeting.markdown.contains(archivedText),"Legacy conversation lost on a local archive round trip")
        try check(!Gateway.prompt(meeting:oldMeeting,transcript:"晓艾",final:true).contains(archivedText),"An archived conversation reached the notes request")
        store.update { $0.lines.append(Line(time:90,speaker:"张宁",text:"核对后再决定。")) }
        store.analyze(final:true)
        let inFlightState = store.current?.summaryState
        store.analyze(final:true)
        try check(store.current?.summaryState == inFlightState,"Repeated summary changed in-flight request")
        store.create()
        for _ in 0..<150 {
            if store.meetings.first(where:{$0.id == second})?.summaryState == "complete" { break }
            try await Task.sleep(nanoseconds:20_000_000)
        }
        try check(store.meetings.first(where:{$0.id == second})?.summaryState == "complete","Switching meetings cancelled final summary")
        store.select(second)
        let previous = store.current!.notes
        store.agent = "empty"; try check(!store.connectionChecked,"Editing provider details retained stale connectivity evidence")
        store.analyze(final:true)
        for _ in 0..<150 { if !store.busy { break }; try await Task.sleep(nanoseconds:20_000_000) }
        try check(store.current?.summaryState == "retry" && store.current?.notes == previous && store.current?.summaryError != nil && !store.connectionFailed,"Empty completions overwrote notes or marked the network offline")
        store.base = base + "/off"; store.analyze(final:true)
        for _ in 0..<150 { if !store.busy { break }; try await Task.sleep(nanoseconds:20_000_000) }
        try check(store.connectionFailed && store.current?.summaryState == "retry" && store.current?.notes == previous,"An unavailable endpoint discarded notes or reported the wrong state")
        store.token = ""; store.select(second); store.recording = true; store.toggleRecording()
        for _ in 0..<100 { if !store.ending { break }; try await Task.sleep(nanoseconds:20_000_000) }
        try check(store.current?.summaryState == "connection","Missing connection was falsely marked as a successful final summary")
        try check(Gateway.prompt(meeting:m,transcript:"晓艾",final:true).contains("会议已经结束"),"Final summary prompt missing whole-meeting instruction")
        print("PASS: separated voices requeued by time, per-track confidence, chronological exports, source-safe deduplication and corrections, complete finalized paragraphs, stable rows across voice changes, full-source corrections, persistent summary deduplication, async recognition drain, reusable historical people, persisted roster, Feishu stage receipts, duplicate prevention, uncertain-write blocking/reconciliation, XML escaping, final-only board, selection-only correction, UTF16/emoji safety, stale/live protection, timestamp retention, persisted ASR vocabulary, AI correction context, acoustic turn/word alignment, overlap UI flags, sliding-window retention, legacy migration, end-of-meeting summary, archive-only legacy dialogue, background finalization, missing-connection state, quiet-input gain, raw-buffer preservation, multichannel/interleaved audio, limiter, streaming upsert, manual-correction protection, meeting deletion/restore/reload, recording deletion guard, URL validation, correction persistence, audio segments, board provenance, clock, authenticated probe, SSE streaming, truncated-stream rejection")
    }
}
