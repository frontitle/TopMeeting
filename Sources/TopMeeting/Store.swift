import SwiftUI
import AppKit
import AVFoundation

@MainActor final class MeetingStore: ObservableObject {
    @Published var meetings: [Meeting] = []
    @Published var selected: UUID? {
        didSet {
            guard oldValue != selected else { return }
            stopPlayback()
            correctionStatus = ""
            identityMessage = ""
            if voiceReady { voiceStatus = "本地声纹匹配与重叠检测已就绪" }
        }
    }
    @Published var recording = false { didSet { updateRecordingActivity() } }
    @Published var recordingPaused = false
    @Published var inputLevels: [Double] = Array(repeating:-90,count:28)
    @Published var starting = false { didSet { updateRecordingActivity() } }
    @Published var ending = false { didSet { updateRecordingActivity() } }
    private var recordingActivity: NSObjectProtocol?

    // Capture continues without a visible workspace, including pauses and the
    // final audio/transcript flush. Release the activity on a failed start too.
    private func updateRecordingActivity() {
        if starting || recording || ending {
            if recordingActivity == nil {
                recordingActivity = ProcessInfo.processInfo.beginActivity(
                    options:.userInitiatedAllowingIdleSystemSleep, reason:"Recording a meeting")
            }
        } else if let activity = recordingActivity {
            ProcessInfo.processInfo.endActivity(activity)
            recordingActivity = nil
        }
    }

    private var recordingVoiceSession: String?
    private var awaitingFinalVoice: String?
    @Published private(set) var reviewingOverlaps = Set<UUID>()
    private var pendingOverlapIDs: [UUID] = []
    private var overlapTasks: [UUID:Task<Void,Never>] = [:]
    @Published var inputLevel: Double = -90
    @Published var liveCaption = ""
    @Published var captureStatus = ""
    @Published var microphones = AudioDevices.inputs()
    @Published var microphoneID: UInt32 = UInt32(UserDefaults.standard.integer(forKey:"microphoneID"))
    @Published var recognitionGain: Double = UserDefaults.standard.object(forKey:"recognitionGain") as? Double ?? 3
    @Published var showingTrash = false
    @Published var search = ""
    @Published var meetingFilter: MeetingFilter = .all
    @Published var elapsed: TimeInterval = 0
    @Published var busy = false
    @Published var connectionChecked = false
    @Published private(set) var connectionFailed = false
    @Published var checking = false
    @Published var streaming = ""
    @Published var voiceReady = false
    @Published var voiceStatus = "声纹引擎准备中"
    @Published var voiceProfiles: [VoiceProfile] = []
    @Published private var identityMeeting: UUID?
    var identityBusy: Bool { identityMeeting != nil }
    @Published var replayingVoices = false
    @Published private(set) var playingLine: UUID?
    private var audition: AVAudioPlayer?
    private var auditionTimer: Timer?
    @Published var identityMessage = ""
    private let voice = VoiceRuntime()
    private var pendingManualPerson: (UUID,UUID)?
    private var voiceSessions: [String:(UUID,Double)] = [:]
    @Published var rememberedPeople: [VoiceProfile] = []
    @Published private(set) var peopleDirectory = PeopleDirectory()
    @Published var savedTerms: [TermCorrection] = []
    @Published var correctionStatus = ""
    @Published var documentPlatform = ExternalDocumentService.selected(in:.standard) {
        didSet { UserDefaults.standard.set(documentPlatform?.id ?? "local",forKey:"meetingDocumentPlatform") }
    }
    var automaticFeishu: Bool { documentPlatform == .feishu && feishuAutoSync }
    @Published var documentLabels = UserDefaults.standard.dictionary(forKey:"documentLabels") as? [String:String] ?? [:]
    @Published var documentAutomatic = UserDefaults.standard.dictionary(forKey:"documentAutomatic") as? [String:Bool] ?? [:]
    @Published var documentPending = Set<String>()
    @Published var settingsTab = "general"
    @Published var feishuReady = false
    @Published var feishuChecking = false
    @Published var feishuStatus = "飞书尚未连接"
    @Published var feishuLoginURL: URL?
    var feishuDeviceCode: String?
    @Published var feishuBusy: Set<UUID> = []
    @Published var feishuAutoSync = UserDefaults.standard.bool(forKey:"feishuAutoSync")
    @Published var feishuUploadAudio = UserDefaults.standard.object(forKey:"feishuUploadAudio") as? Bool ?? true
    var feishuClient: any DocumentConnector = FeishuCLI()
    var summaryProvider: any SummaryProvider = ChatCompletionsProvider()
    @Published var providerKind = SummaryProviderKind(rawValue:UserDefaults.standard.string(forKey:"summaryProvider") ?? "openclaw") ?? .openClaw {
        didSet { if providerKind != oldValue { clearConnectionEvidence() } }
    }
    @Published var speechLocale = UserDefaults.standard.string(forKey:"speechLocale") ?? "zh-CN"
    @Published var summaryLanguage = UserDefaults.standard.string(forKey:"summaryLanguage") ?? "zh-Hans"
    @Published var interfaceLanguage = UserDefaults.standard.string(forKey:"interfaceLanguage") ?? "zh-Hans"
    @Published var speechLocales: [String] = []
    @Published var notice: String?
    @Published var base = UserDefaults.standard.string(forKey:"gateway") ?? "" {
        didSet { if base != oldValue { clearConnectionEvidence() } }
    }
    @Published var agent = UserDefaults.standard.string(forKey:"agent") ?? "openclaw/default" {
        didSet { if agent != oldValue { clearConnectionEvidence() } }
    }
    @Published var token = "" {
        didSet { if token != oldValue { clearConnectionEvidence() } }
    }
    private var probeID: UUID?
    private let capture: SpeechCapture
    private var timer: Timer?
    private var recordingClock = RecordingClock()
    private var offset: TimeInterval = 0
    private var summaryTasks: [UUID: Task<Void,Never>] = [:]
    private var summaryRuns: [UUID: UUID] = [:]
    private var summaryInputs: [UUID: String] = [:]
    private var summaryDrafts: [UUID: String] = [:]
    let directory: URL
    var visibleMeetings: [Meeting] {
        meetings.filter { ($0.deletedAt != nil) == showingTrash && (showingTrash || meetingFilter.includes($0)) && $0.matchesSearch(search) }.sorted { $0.date > $1.date }
    }
    var meetingGroups: [MeetingGroup] {
        let calendar = Calendar.current
        let week = calendar.date(byAdding:.day,value:-7,to:calendar.startOfDay(for:Date())) ?? Date()
        let groups = Dictionary(grouping:visibleMeetings) { m in
            calendar.isDateInToday(m.date) ? "今天" : (m.date >= week ? "近 7 天" : "更早")
        }
        return ["今天","近 7 天","更早"].compactMap { title in groups[title].map { MeetingGroup(id:title,meetings:$0) } }
    }
    var listeningSpeaker: String {
        guard recording, !recordingPaused, voiceReady else { return "识别说话人…" }
        return current?.listeningSpeaker(at:elapsed) ?? "识别说话人…"
    }
    var current: Meeting? { meetings.first { $0.id == selected } }
    var canEditCurrentMeeting: Bool { current.map { $0.deletedAt == nil } ?? false }
    let reviewResources: URL?
    let archive: MeetingArchive
    @Published private(set) var archiveAvailable = false
    @Published private(set) var compactingMeetingID: UUID?
    init(root: URL? = nil, reviewResources: URL? = Bundle.main.resourceURL, speechCapture: SpeechCapture? = nil) {
        capture = speechCapture ?? SpeechCapture()
        self.reviewResources = reviewResources
        directory = root ?? FileManager.default.urls(for:.applicationSupportDirectory, in:.userDomainMask)[0].appendingPathComponent("TopMeeting")
        archive = MeetingArchive(directory:directory)
        if root == nil {
            base = UserDefaults.standard.string(forKey:providerKind.baseKey) ?? ""
            agent = UserDefaults.standard.string(forKey:providerKind.modelKey) ?? (providerKind == .openClaw ? "openclaw/main" : "")
            token = Vault.read(account:providerKind.credentialAccount)
            Task { speechLocales = await SpeechCapture.supportedLocales() }
        }
        do {
            try FileManager.default.createDirectory(at:directory, withIntermediateDirectories:true)
            meetings = try archive.load()
            archiveAvailable = true
            if archive.recovered { notice = "已从上一份快照恢复会议，原件保存在本机。" }
        } catch { notice = "会议资料读取失败：\(error.localizedDescription)" }
        do {
            peopleDirectory = try archive.loadPeopleDirectory()
            for i in meetings.indices where meetings[i].deletedAt == nil { peopleDirectory.apply(to:&meetings[i]) }
        } catch { notice = "常用参会人目录读取失败，已保留原件。" }
        for i in meetings.indices {
            for j in meetings[i].lines.indices { meetings[i].lines[j].live = false }
            if meetings[i].summaryState == "generating" { meetings[i].summaryState = "retry" }
        }
        if let data = try? Data(contentsOf:directory.appendingPathComponent("recognition-terms.json")), let terms = try? JSONDecoder().decode([TermCorrection].self,from:data) { savedTerms = terms }
        if let data = try? Data(contentsOf:directory.appendingPathComponent("people.json")), let people = try? JSONDecoder().decode([VoiceProfile].self,from:data) { rememberedPeople = people }
        selected = meetings.first(where:{$0.deletedAt == nil})?.id
        capture.onText = { [weak self] id,text,final,time in
            guard let self, self.recording else { return }
            if !self.recordingPaused && !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { self.liveCaption = text }
            self.update(persist:final) { $0.acceptSpeech(id:id,text:text,final:final,time:self.offset + time) }
        }
        capture.onWords = { [weak self] id,words in
            guard let self, self.recording else { return }
            let committed = self.current?.lines.first(where:{$0.id == id})?.live == false
            self.update(persist:committed) { m in
                if let i = m.lines.firstIndex(where:{$0.id == id}) {
                    m.lines[i].words = words.map { SpeechWord(text:$0.text,start:$0.start + self.offset,end:$0.end + self.offset) }
                }
            }
        }
        voice.onPacket = { [weak self] in self?.handleVoice($0) }
        voice.onFailure = { [weak self] message in self?.voiceReady = false; self?.identityMeeting = nil; self?.pendingManualPerson = nil; self?.replayingVoices = false; self?.voiceStatus = message }
        capture.onAudio = { [weak voice] data,rate in voice?.audio(data,rate:rate) }
        if root == nil {
            do { try voice.start(profiles:directory.appendingPathComponent("voice-profiles.json")) }
            catch { voiceStatus = error.localizedDescription }
        }
        capture.onLevel = { [weak self] level in
            guard let self, !self.recordingPaused else { return }
            self.inputLevel = level
            self.inputLevels = Array((self.inputLevels + [level]).suffix(28))
        }
        capture.onStatus = { [weak self] in self?.captureStatus = $0 }
        capture.onWriteFailure = { [weak self] in
            guard let self, self.recording, !self.ending else { return }
            self.notice = "录音文件写入失败，录音已停止。请检查磁盘空间和文件权限后继续录音。"
            self.toggleRecording()
        }
    }
    func handleVoice(_ packet: VoicePacket) {
        let previousProfileIDs = Set(voiceProfiles.map(\.id))
        if let profiles = packet.profiles { voiceProfiles = profiles }
        switch packet.type {
        case "ready":
            voiceReady = true; voiceStatus = "本地声纹匹配与重叠检测已就绪"
            sendPeopleDirectory()
        case "turns":
            voiceReady = true
            guard let session = packet.sessionID, let (meetingID,offset) = voiceSessions[session],
                  let i = meetings.firstIndex(where:{$0.id == meetingID}), let events = packet.events else { return }
            if let mappings = packet.mappings { meetings[i].voiceAliases = mappings }
            if let names = packet.names { meetings[i].voiceNames = (meetings[i].voiceNames ?? [:]).merging(names) { _,new in new } }
            let aligned = events.map { event -> VoiceTurn in var e = event; e.start += offset; e.end += offset; return e }
            meetings[i].replaceVoiceTurns(aligned,from:(packet.replaceFrom ?? 0) + offset)
            if !peopleDirectory.names.isEmpty || !peopleDirectory.aliases.isEmpty {
                var touched = Set(aligned.flatMap(\.speakerIDs))
                touched.formUnion((packet.mappings ?? [:]).values)
                peopleDirectory.apply(to:&meetings[i],identities:touched)
            }
            save()
            if packet.requestID == "final-flush" { finishAfterVoice(session) }
            if selected == meetingID {
                let recent = aligned.last
                voiceStatus = recent?.overlap == true ? "检测到多人重叠发言 · 混合语音不强行归属" : "最近发言：\(recent?.speakers.joined(separator:" + ") ?? "等待人声")"
            }
        case "flushed":
            if packet.requestID == "final-flush", let session = packet.sessionID { finishAfterVoice(session) }
        case "replayed":
            replayingVoices = false; voiceStatus = "已有录音分析完成，可试听、标记或合并说话人。"
        case "contact":
            identityMeeting = nil
            let pending = pendingManualPerson
            pendingManualPerson = nil
            if let (meetingID,lineID) = pending, packet.meetingID == meetingID.uuidString,
               let mi = meetings.firstIndex(where:{$0.id == meetingID && $0.deletedAt == nil}),
               let li = meetings[mi].lines.firstIndex(where:{$0.id == lineID}), let personID = packet.personID, let name = packet.personName {
                meetings[mi].lines[li].speaker = name; meetings[mi].lines[li].personID = personID
                var names = meetings[mi].voiceNames ?? [:]; names[personID] = name; meetings[mi].voiceNames = names
                save(); syncRecognitionTerms()
                if selected == meetingID { identityMessage = "人员已新建。此旧句没有声纹对齐，待后续确认单人声音后完善声纹。" }
            }
        case "identity":
            identityMeeting = nil
            guard let key = packet.meetingID, let id = UUID(uuidString:key), let index = meetings.firstIndex(where:{$0.id == id && $0.deletedAt == nil}) else { return }
            let mappings = packet.mappings ?? [:]
            let restored = Set(voiceProfiles.map(\.id))
            let globalMappings = packet.localOnly == true ? [:] : mappings.filter { previousProfileIDs.contains($0.key) }
            var nextDirectory = peopleDirectory
            for profile in packet.profiles ?? [] where nextDirectory.names[profile.id] != nil {
                nextDirectory.names[profile.id] = profile.name
            }
            for (source,target) in globalMappings where nextDirectory.names[source] != nil || nextDirectory.favorites.contains(source) {
                nextDirectory.aliases[source] = target; nextDirectory.names[source] = nil
                nextDirectory.names[target] = packet.names?[target]
                if nextDirectory.favorites.remove(source) != nil { nextDirectory.favorites.insert(target) }
            }
            if nextDirectory != peopleDirectory {
                do { try commitPeopleDirectory(nextDirectory) } catch { notice = error.localizedDescription }
            }
            for i in meetings.indices {
                var aliases = meetings[i].voiceAliases ?? [:]
                for identity in restored { aliases.removeValue(forKey:identity) }
                for (source,target) in globalMappings { aliases[source] = target }
                meetings[i].voiceAliases = aliases
                meetings[i].voiceNames = (meetings[i].voiceNames ?? [:]).merging(packet.names ?? [:]) { _,new in new }
            }
            meetings[index].voiceNames = packet.names
            meetings[index].voiceAliases = mappings
            meetings[index].canUndoIdentity = packet.canUndo
            save()
            syncRecognitionTerms()
            guard selected == id else { return }
            let learned = packet.learned ?? 0, excluded = packet.quarantined ?? 0
            identityMessage = packet.undone == true ? "已撤销上次标记或合并，声纹样本也已恢复。" : "身份已统一，已吸收 \(learned) 份可靠样本。\(excluded > 0 ? "另有 \(excluded) 份异常样本被隔离，未用于学习。" : "后续可靠发言将继续完善声纹。")"
        case "error":
            if packet.requestID == "identity" {
                if let id = identityMeeting, selected == id { identityMessage = packet.message ?? "身份更新失败。" }
                identityMeeting = nil; pendingManualPerson = nil
            }
            else { replayingVoices = false; voiceStatus = packet.message ?? "声纹分析失败。" }
        default: break
        }
    }
    private func finishAfterVoice(_ session: String) {
        guard awaitingFinalVoice == session else { return }
        let meetingID = voiceSessions[session]?.0
        awaitingFinalVoice = nil; ending = false
        if selected == meetingID { analyze(final:true) }
        if let meetingID { reviewOverlap(in:meetingID) }
    }
    var discoveredSpeakers: [VoiceProfile] {
        guard let meeting = current else { return [] }
        var speakers: [String:VoiceProfile] = [:]
        for turn in meeting.reviewedVoiceTurns {
            let identity = meeting.namesFor(turn)
            for id in identity.ids where id != "unknown" {
                let idx = turn.speakerIDs.firstIndex(of:id) ?? 0
                let name = meeting.voiceNames?[id] ?? (turn.speakers.indices.contains(idx) ? turn.speakers[idx] : "未标记")
                let old = speakers[id]?.seconds ?? 0
                speakers[id] = VoiceProfile(id:id,name:name,seconds:old + (turn.overlap ? 0 : turn.end-turn.start))
            }
        }
        return speakers.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    var meetingSpeakers: [VoiceProfile] {
        var people = discoveredSpeakers
        guard let meeting = current else { return people }
        for line in meeting.lines where !["未标记","unknown",""].contains(line.speaker) {
            let id = line.personID.map { meeting.resolvedSpeaker($0) } ?? "manual:"+line.id.uuidString
            guard !people.contains(where:{ $0.id == id || (line.personID == nil && $0.name == line.speaker) }) else { continue }
            people.append(VoiceProfile(id:id,name:meeting.voiceNames?[id] ?? line.speaker,seconds:0))
        }
        return people.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    /// Include human labels from saved transcripts even before the voice engine is ready.
    var allPeople: [VoiceProfile] {
        var result = peopleDirectory.projected(rememberedPeople.filter { LibraryPerson.stable($0.id) } + voiceProfiles)
        for person in discoveredSpeakers where !result.contains(where: { $0.id == person.id }) { result.append(person) }
        let ordered = current.map { [$0] } ?? []
        for meeting in ordered + meetings.filter({ $0.id != selected && $0.deletedAt == nil }) {
            for (id,name) in (meeting.voiceNames ?? [:]).sorted(by: { $0.key < $1.key }) {
                let resolved = meeting.resolvedSpeaker(id)
                guard (!id.hasPrefix("split:") || meeting.id == selected), resolved == id, peopleDirectory.resolved(id) == id, !result.contains(where: { $0.id == resolved }) else { continue }
                result.append(VoiceProfile(id:resolved,name:name,seconds:0))
            }
            for line in meeting.lines where !["未标记","", "unknown"].contains(line.speaker) {
                let id = line.personID.map { peopleDirectory.resolved(meeting.resolvedSpeaker($0)) } ?? "name:" + line.speaker
                if !result.contains(where:{ $0.id == id || (line.personID == nil && $0.name == line.speaker) }) {
                    result.append(VoiceProfile(id:id,name:peopleDirectory.names[id] ?? meeting.voiceNames?[id] ?? line.speaker,seconds:0))
                }
            }
        }
        for person in rememberedPeople where peopleDirectory.resolved(person.id) == person.id && !result.contains(where:{ $0.id == person.id || (!LibraryPerson.stable(person.id) && $0.name == person.name) }) { result.append(person) }
        return result.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func chooseSpeaker(source: String,person: VoiceProfile) {
        guard canEditCurrentMeeting, source != person.id else { return }
        if source.hasPrefix("manual:"), let lineID = UUID(uuidString:String(source.dropFirst(7))) {
            update { m in
                if let i = m.lines.firstIndex(where: { $0.id == lineID }) { m.lines[i].speaker = person.name; m.lines[i].personID = person.id }
                var names = m.voiceNames ?? [:]; names[person.id] = person.name; m.voiceNames = names
            }
            identityMessage = "已选择「\(person.name)」，已保留在人员列表中。"
            syncRecognitionTerms(); return
        }
        if person.id.hasPrefix("name:") { markSpeaker(source:source,name:person.name) }
        else { markSpeaker(source:source,name:"",target:person.id) }
    }
    var splitDestinations: [VoiceProfile] {
        let local = discoveredSpeakers
        let ids = Set(local.map(\.id))
        return local + voiceProfiles.filter { !ids.contains($0.id) }
    }
    var canSplitSpeaker: Bool {
        canEditCurrentMeeting && archiveAvailable && !recording && !starting && !ending && !identityBusy && !replayingVoices &&
            current?.recordingPaths.isEmpty == false
    }
    func applySpeakerSplit(snapshot: Meeting, edit: SpeakerSplitEdit) throws {
        guard canSplitSpeaker, let i = meetings.firstIndex(where:{ $0.id == selected && $0.id == snapshot.id }) else {
            throw Gateway.error("会议已变更，请重新选择。")
        }
        let meeting = meetings[i]
        guard meeting.voiceTurns == snapshot.voiceTurns, meeting.voiceAliases == snapshot.voiceAliases,
              meeting.speakerSplits == snapshot.speakerSplits, meeting.recordingPaths == snapshot.recordingPaths,
              meeting.lines == snapshot.lines, meeting.overlapPassages == snapshot.overlapPassages,
              !edit.name.isEmpty, meeting.resolvedSpeaker(edit.source) != meeting.resolvedSpeaker(edit.target),
              !edit.spans.isEmpty, Set(edit.spans).isSubset(of:Set(meeting.soloSpans(for:edit.source))) else {
            throw Gateway.error("发言归属已变更，请重新对比。")
        }
        var confirmed = edit
        // A listenable passage may bridge a tiny silence. Keep the exact
        // occupied intervals so a future replay won't label audio in the gap.
        let turns = meeting.reviewedVoiceTurns.sorted { $0.start < $1.start }
        var first = 0
        confirmed.spans = edit.spans.sorted { $0.start < $1.start }.flatMap { span -> [SpeakerSpan] in
            while first < turns.count && turns[first].end <= span.start { first += 1 }
            return turns[first...].prefix(while:{ $0.start < span.end }).compactMap { turn in
                guard !turn.overlap, meeting.namesFor(turn).ids == [edit.source] else { return nil }
                let start = max(span.start,turn.start), end = min(span.end,turn.end)
                return end > start ? SpeakerSpan(start:start,end:end) : nil
            }
        }
        var next = meetings
        next[i].speakerSplits = (meeting.speakerSplits ?? []) + [confirmed]
        if !meeting.notes.isEmpty { next[i].summaryState = "retry" }
        try archive.save(next)
        meetings = next
        syncRecognitionTerms()
    }
    func undoLastSpeakerSplit(in id: UUID) {
        guard canSplitSpeaker, selected == id, let i = meetings.firstIndex(where:{ $0.id == id }),
              meetings[i].speakerSplits?.isEmpty == false else { return }
        var next = meetings
        next[i].speakerSplits?.removeLast()
        if !next[i].notes.isEmpty { next[i].summaryState = "retry" }
        do { try archive.save(next); meetings = next; syncRecognitionTerms() }
        catch { notice = error.localizedDescription }
    }

    func canCompactRecordings(in meeting: Meeting) -> Bool {
        archiveAvailable && meeting.deletedAt == nil && !meeting.recordingPaths.isEmpty &&
            !recording && !starting && !ending && !replayingVoices &&
            !reviewingOverlaps.contains(meeting.id) && compactingMeetingID == nil
    }

    /// The recording path stays stable for playback, speaker edits and document attachments.
    /// An explicitly requested conversion may also include the older float PCM recordings.
    func compactRecordings(in id: UUID) async -> (saved: Int64, failed: Int)? {
        guard let meeting = meetings.first(where:{ $0.id == id }), canCompactRecordings(in:meeting) else { return nil }
        compactingMeetingID = id
        defer { compactingMeetingID = nil }
        let root = directory.resolvingSymlinksInPath().standardizedFileURL.path
        let shared = Set(meetings.filter { $0.id != id }.flatMap(\.recordingPaths).map {
            URL(fileURLWithPath:$0).resolvingSymlinksInPath().standardizedFileURL.path
        })
        var saved: Int64 = 0
        var failed = 0
        var visited = Set<URL>()
        for path in meeting.recordingPaths {
            let url = URL(fileURLWithPath:path).standardizedFileURL
            guard visited.insert(url).inserted else { continue }
            do {
                guard path.hasPrefix("/"), url.pathExtension.lowercased() == "caf",
                      url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path == root,
                      !shared.contains(url.resolvingSymlinksInPath().standardizedFileURL.path) else {
                    failed += 1; continue
                }
                let attributes = try FileManager.default.attributesOfItem(atPath:url.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular else { failed += 1; continue }
                saved += try await RecordingStorage.compact(url, includingLegacyPCM:true)
            } catch {
                failed += 1
            }
        }
        return (saved,failed)
    }

    func analyzeRecordedVoices() {
        guard voiceReady, !recording, !starting, !ending, !replayingVoices, let meeting = current, meeting.deletedAt == nil else { return }
        let paths = meeting.recordingPaths
        guard !paths.isEmpty else { return }
        let session = UUID().uuidString
        voiceSessions[session] = (meeting.id,0); replayingVoices = true
        voiceStatus = "正在从已有录音发现不同声音，原文和原音保持不变…"
        voice.command(["command":"replay","meetingID":meeting.id.uuidString,"sessionID":session,"paths":paths,"rebuild":true])
    }
    func reviewOverlap(in id: UUID) {
        guard #available(macOS 26, *), archiveAvailable, let snapshot = meetings.first(where:{ $0.id == id && $0.deletedAt == nil }),
              let resources = reviewResources,
              snapshot.recordingPaths.contains(where:{ !(snapshot.reviewedRecordings ?? []).contains($0) }) else { return }
        if !overlapTasks.isEmpty || recording || starting || ending {
            if !pendingOverlapIDs.contains(id) { pendingOverlapIDs.append(id) }
            return
        }
        pendingOverlapIDs.removeAll { $0 == id }
        let fallbackLocale = speechLocale
        reviewingOverlaps.insert(id)
        overlapTasks[id] = Task { [weak self] in
            guard let self else { return }
            defer {
                reviewingOverlaps.remove(id)
                overlapTasks[id] = nil
                continueOverlapQueue()
            }
            var offset = 0.0
            do {
                for path in snapshot.recordingPaths {
                    try Task.checkCancellation()
                    guard let index = meetings.firstIndex(where:{ $0.id == id && $0.deletedAt == nil }) else { return }
                    let url = URL(fileURLWithPath:path)
                    let file = try AVAudioFile(forReading:url)
                    let duration = Double(file.length)/file.processingFormat.sampleRate
                    defer { offset += duration }
                    if meetings[index].reviewedRecordings?.contains(path) == true { continue }
                    let passages = try await OverlapReview.passages(audio:url,offset:offset,meetingID:id,
                        locale:Locale(identifier:snapshot.recordingLocales?[path] ?? fallbackLocale),directory:directory,resources:resources,
                        useContext:meetings[index].lines.contains { $0.personID != nil && $0.live != true && $0.words?.isEmpty == false },
                        terms:recognitionTerms(savedTerms + (meetings[index].corrections ?? []),names:rememberedPeople.map(\.name)))
                    var committed = false
                    defer {
                        if !committed {
                            for clip in passages.flatMap(\.tracks).compactMap(\.clip) {
                                try? FileManager.default.removeItem(at:OverlapReview.clipURL(clip,in:directory))
                            }
                        }
                    }
                    guard !Task.isCancelled, let row = meetings.firstIndex(where:{
                        $0.id == id && $0.deletedAt == nil && $0.recordingPaths.contains(path) && !($0.reviewedRecordings ?? []).contains(path)
                    }) else { return }
                    var next = meetings
                    next[row].overlapPassages = ((next[row].overlapPassages ?? []) + passages).sorted { $0.start < $1.start }
                    next[row].reviewedRecordings = (next[row].reviewedRecordings ?? []) + [path]
                    try archive.save(next)
                    committed = true
                    meetings = next
                }
            } catch is CancellationError { }
            catch { if selected == id { notice = error.localizedDescription } }
        }
    }

    private func continueOverlapQueue() {
        while overlapTasks.isEmpty && !pendingOverlapIDs.isEmpty && !recording && !starting && !ending {
            let next = pendingOverlapIDs.removeFirst()
            reviewOverlap(in:next)
        }
    }

    func peopleForOverlap(in meeting: Meeting) -> [VoiceProfile] {
        var seen = Set<String>()
        let names = (meeting.voiceNames ?? [:]).map { id, label in
            let resolved = meeting.resolvedSpeaker(id)
            return VoiceProfile(id:resolved,name:meeting.voiceNames?[resolved] ?? label,seconds:0)
        }
        return (names + allPeople).filter { $0.id != "unknown" && seen.insert($0.id).inserted }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @discardableResult func correctOverlap(_ correction: OverlapPassage, in id: UUID) -> Bool {
        guard archiveAvailable, let i = meetings.firstIndex(where:{ $0.id == id && $0.deletedAt == nil }),
              let index = meetings[i].overlapPassages?.firstIndex(where:{ $0.id == correction.id }),
              let previous = meetings[i].overlapPassages?[index], previous.tracks.count == correction.tracks.count else { return false }
        var knownNames = meetings[i].voiceNames ?? [:]
        let updated = zip(correction.tracks,previous.tracks).map { track,old -> OverlapTrack in
            var result = track
            result.supported = old.supported ?? (previous.needsListening == false)
            result.original = old.original ?? (old.text != track.text ? old.text : nil)
            result.label = track.label?.trimmingCharacters(in:.whitespacesAndNewlines)
            if result.label == nil, result.speakerID == nil, let person = meetings[i].contextSpeaker(at:result.context) {
                result.speakerID = person.id
                result.label = person.name
            }
            if let label = result.label, !label.isEmpty {
                let matches = allPeople.filter { $0.name == label }
                let existing = matches.count == 1 ? matches[0].id : nil
                let identity = meetings[i].resolvedSpeaker(track.speakerID ?? existing ?? "name:" + label)
                result.speakerID = identity
                knownNames[identity] = label
            }
            if result.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty { result.verified = false }
            return result
        }
        var next = meetings
        next[i].voiceNames = knownNames
        next[i].overlapPassages?[index].needsListening = updated.contains { !previous.includesInTranscript($0) }
        next[i].overlapPassages?[index].tracks = updated
        do {
            try archive.save(next)
            meetings = next
            do { try persistSpeakerRoster() } catch { notice = error.localizedDescription }
            syncRecognitionTerms()
            return true
        } catch {
            notice = error.localizedDescription
            return false
        }
    }

    func confirmOverlapPair(_ pair: [OverlapParticipant], start: Double, end: Double,
                            in id: UUID, passageID: UUID?, lineID: UUID?) throws {
        guard archiveAvailable, let index = meetings.firstIndex(where:{ $0.id == id && $0.deletedAt == nil }) else {
            throw Gateway.error("会议已变更，请重新选择。")
        }
        let meeting = meetings[index]
        let people = pair.map { OverlapParticipant(id:meeting.resolvedSpeaker($0.id),name:$0.name.trimmingCharacters(in:.whitespacesAndNewlines)) }
        guard people.count == 2, people[0].id != people[1].id,
              people.allSatisfy({ !["","unknown"].contains($0.id) && !["","未标记","未知说话人"].contains($0.name) }) else {
            throw Gateway.error("请选择两位不同的说话人。")
        }
        var passages = meeting.overlapPassages ?? []
        if let passageID {
            guard let i = passages.firstIndex(where:{ $0.id == passageID && $0.start == start && $0.end == end }) else {
                throw Gateway.error("这段发言已变更，请重新选择。")
            }
            passages[i].participants = people
        } else {
            guard let line = meeting.lines.first(where:{ $0.id == lineID }), let bounds = meeting.overlapBounds(for:line),
                  start.isFinite, end.isFinite, bounds.contains(start), bounds.contains(end), end > start else {
                throw Gateway.error("请在这段发言内选择有效的起止时间。")
            }
            if let i = passages.firstIndex(where:{ abs($0.start-start) < 0.001 && abs($0.end-end) < 0.001 }) {
                passages[i].participants = people
            } else {
                passages.append(OverlapPassage(start:start,end:end,tracks:[],participants:people))
                passages.sort { $0.start < $1.start }
            }
        }
        var next = meetings
        var names = meeting.voiceNames ?? [:]
        for person in people where names[person.id] == nil { names[person.id] = person.name }
        next[index].voiceNames = names
        next[index].overlapPassages = passages
        try archive.save(next)
        meetings = next
    }

    func removeOverlapPair(_ passageID: UUID, in id: UUID) throws {
        guard archiveAvailable, let index = meetings.firstIndex(where:{ $0.id == id && $0.deletedAt == nil }),
              var passages = meetings[index].overlapPassages,
              let i = passages.firstIndex(where:{ $0.id == passageID && $0.participants != nil }) else {
            throw Gateway.error("这段发言已变更，请重新选择。")
        }
        if passages[i].tracks.isEmpty { passages.remove(at:i) }
        else { passages[i].participants = nil }
        var next = meetings
        next[index].overlapPassages = passages
        try archive.save(next)
        meetings = next
    }

    func discardOverlap(_ passageID: UUID, in meetingID: UUID) {
        guard let index = meetings.firstIndex(where:{ $0.id == meetingID && $0.deletedAt == nil }),
              let passage = meetings[index].overlapPassages?.first(where:{ $0.id == passageID }) else { return }
        let clips = passage.tracks.compactMap(\.clip)
        if let playingLine, clips.contains(playingLine) { stopPlayback() }
        var next = meetings
        if passage.participants?.count == 2,
           let i = next[index].overlapPassages?.firstIndex(where:{ $0.id == passageID }) {
            next[index].overlapPassages?[i].tracks = []
            next[index].overlapPassages?[i].needsListening = nil
        } else {
            next[index].overlapPassages?.removeAll { $0.id == passageID }
        }
        do {
            try archive.save(next)
            meetings = next
            for clip in clips { try FileManager.default.removeItem(at:OverlapReview.clipURL(clip,in:directory)) }
        } catch { notice = error.localizedDescription }
    }

    func playOverlapClip(_ clip: UUID) {
        if playingLine == clip { stopPlayback(); return }
        guard !recording, !starting, !ending,
              current?.overlapPassages?.contains(where:{ $0.tracks.contains(where:{ $0.clip == clip }) }) == true else { return }
        stopPlayback()
        do {
            let player = try AVAudioPlayer(contentsOf:OverlapReview.clipURL(clip,in:directory))
            guard player.play() else { throw Gateway.error("无法播放分轨录音。") }
            audition = player; playingLine = clip
            auditionTimer = Timer.scheduledTimer(withTimeInterval:player.duration,repeats:false) { [weak self] timer in
                Task { @MainActor in if self?.auditionTimer === timer { self?.stopPlayback() } }
            }
        } catch { notice = error.localizedDescription }
    }

    func stopPlayback() {
        auditionTimer?.invalidate()
        auditionTimer = nil
        audition?.stop()
        audition = nil
        if playingLine != nil { playingLine = nil }
    }

    func playLine(_ line: Line, from time: Double? = nil) {
        if playingLine == line.id { stopPlayback(); return }
        guard let meeting = current, line.live != true else { return }
        playRecording(meeting, from:time ?? line.time, until:meeting.endOfSpeech(line), lineID:line.id)
    }

    func playOverlapMix(in id: UUID, range: ClosedRange<Double>, playbackID: UUID) {
        guard let meeting = current, meeting.id == id else { return }
        if playingLine == playbackID { stopPlayback(); return }
        playRecording(meeting,from:range.lowerBound,until:range.upperBound,lineID:playbackID)
    }

    func auditionSpeaker(_ identity: String) {
        guard let meeting = current,
              let turn = meeting.reviewedVoiceTurns.filter({ !$0.overlap && meeting.namesFor($0).ids.contains(identity) && $0.end - $0.start >= 0.8 })
                .max(by:{ $0.end - $0.start < $1.end - $1.start }) else { return }
        playRecording(meeting, from:turn.start, until:min(turn.end, turn.start + 4))
    }

    func playRecording(_ meeting: Meeting, from start: Double, until end: Double?, lineID: UUID? = nil) {
        guard !recording, !starting, !ending else { return }
        stopPlayback()
        do {
            let clip = try RecordingClip.locate(paths:meeting.recordingPaths, from:start, until:end)
            let player = try AVAudioPlayer(contentsOf:clip.url)
            player.currentTime = clip.offset
            guard player.play() else { throw Gateway.error("无法播放录音，请检查声音输出设备。") }
            audition = player
            playingLine = lineID
            auditionTimer = Timer.scheduledTimer(withTimeInterval:clip.duration, repeats:false) { [weak self] timer in
                Task { @MainActor in
                    guard let self, self.auditionTimer === timer else { return }
                    self.stopPlayback()
                }
            }
        } catch { notice = error.localizedDescription }
    }
    func renameInlineSpeaker(_ identity: String,name: String) {
        let name = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 60, canEditCurrentMeeting else { return }
        if identity.hasPrefix("split:") {
            update { meeting in
                for i in (meeting.speakerSplits ?? []).indices where meeting.speakerSplits?[i].target == identity {
                    meeting.speakerSplits?[i].name = name
                }
                if meeting.voiceNames?[identity] != nil { meeting.voiceNames?[identity] = name }
                if !meeting.notes.isEmpty { meeting.summaryState = "retry" }
            }
            syncRecognitionTerms(); return
        }
        if identity.hasPrefix("manual:"), let id = UUID(uuidString:String(identity.dropFirst(7))) {
            update { m in if let i = m.lines.firstIndex(where:{$0.id == id}) { m.lines[i].speaker = name; m.lines[i].personID = nil } }
            syncRecognitionTerms()
            identityMessage = "已修改本段姓名，未改动声纹。"
        } else { markSpeaker(source:identity,name:name) }
    }
    func createPersonFromSpeaker(_ speakerID: String,name: String) {
        guard voiceReady, !identityBusy, let meeting = current, meeting.deletedAt == nil else { return }
        identityMeeting = meeting.id
        if speakerID.hasPrefix("manual:"), let lineID = UUID(uuidString:String(speakerID.dropFirst(7))) {
            pendingManualPerson = (meeting.id,lineID)
            voice.command(["command":"contact","name":name,"meetingID":meeting.id.uuidString,"requestID":"identity"])
            return
        }
        let rawID = (meeting.voiceTurns ?? []).reversed().flatMap { $0.sourceIDs ?? $0.speakerIDs }.first { meeting.resolvedSpeaker($0) == speakerID } ?? speakerID
        identityMessage = "正在新建人员并建立本场声纹…"
        voice.command(["command":"label","source":rawID,"name":name,"meetingID":meeting.id.uuidString,"requestID":"identity","newPerson":true])
    }
    func markSpeaker(source: String,name: String,target: String? = nil) {
        guard voiceReady, !identityBusy, let meeting = current, meeting.deletedAt == nil else { return }
        if source.hasPrefix("manual:"), let lineID = UUID(uuidString:String(source.dropFirst(7))), let target {
            let person = (discoveredSpeakers + voiceProfiles).first { $0.id == target }
            if let person {
                update { m in if let i = m.lines.firstIndex(where:{$0.id == lineID}) { m.lines[i].speaker = person.name; m.lines[i].personID = target }; var names = m.voiceNames ?? [:]; names[target] = person.name; m.voiceNames = names }
                identityMessage = "已标记本段姓名，未使用缺少对齐的旧录音训练声纹。"
            }
            return
        }
        identityMeeting = meeting.id; identityMessage = "正在统一身份并筛选可学习的声纹样本…"
        var command: [String:Any] = ["command":"label","source":source,"name":name,"meetingID":meeting.id.uuidString,"requestID":"identity"]
        if let target, !target.isEmpty { command["target"] = target }
        voice.command(command)
    }
    func undoSpeakerIdentity() {
        guard voiceReady, !identityBusy, let meeting = current, meeting.deletedAt == nil else { return }
        identityMeeting = meeting.id
        voice.command(["command":"undo","meetingID":meeting.id.uuidString,"requestID":"identity"])
    }
    var activeRecognitionTerms: [String] {
        recognitionTerms(savedTerms + (current?.corrections ?? []),names:allPeople.map(\.name))
    }
    private func syncRecognitionTerms() { capture.setContextualTerms(activeRecognitionTerms) }
    func correctWord(lineID: UUID,expected: String,range: NSRange,replacement: String,remember: Bool) throws {
        guard let mi = meetings.firstIndex(where:{$0.id == selected}), meetings[mi].deletedAt == nil,
              let li = meetings[mi].lines.firstIndex(where:{$0.id == lineID}) else { throw Gateway.error("这段实录已不可编辑。") }
        let old = try meetings[mi].lines[li].replaceSelection(range,with:replacement,expected:expected)
        guard old != replacement else { return }
        let correction = TermCorrection(heard:old,preferred:replacement)
        meetings[mi].corrections = (meetings[mi].corrections ?? []) + [correction]
        finishWordCorrection(correction,remember:remember)
        save()
    }
    func correctOverlapWord(_ row: SeparatedSpeech, in id: UUID, expected: String, range: NSRange,
                            replacement: String, remember: Bool) throws {
        guard archiveAvailable, selected == id, let m = meetings.firstIndex(where:{ $0.id == id && $0.deletedAt == nil }),
              let p = meetings[m].overlapPassages?.firstIndex(where:{ $0.id == row.passage.id }),
              let passage = meetings[m].overlapPassages?[p], passage.tracks.indices.contains(row.index) else {
            throw Gateway.error("这段实录已不可编辑。")
        }
        let track = passage.tracks[row.index]
        var line = Line(time:row.time,speaker:"",text:track.text)
        let old = try line.replaceSelection(range,with:replacement,expected:expected)
        guard old != replacement else { return }
        var next = meetings
        next[m].overlapPassages?[p].tracks[row.index].text = line.text
        next[m].overlapPassages?[p].tracks[row.index].original = track.original ?? track.text
        let correction = TermCorrection(heard:old,preferred:replacement)
        next[m].corrections = (next[m].corrections ?? []) + [correction]
        try archive.save(next)
        meetings = next
        finishWordCorrection(correction,remember:remember)
    }
    private func finishWordCorrection(_ correction: TermCorrection, remember: Bool) {
        let old = correction.heard, replacement = correction.preferred
        if remember {
            savedTerms.removeAll { $0.heard == old }; savedTerms.append(correction)
            savedTerms = Array(savedTerms.suffix(300))
            do { try JSONEncoder().encode(savedTerms).write(to:directory.appendingPathComponent("recognition-terms.json"),options:.atomic) }
            catch { notice = "文字已纠正，但常用术语保存失败：\(error.localizedDescription)" }
        }
        syncRecognitionTerms()
        correctionStatus = "已纠正「\(old)」为「\(replacement)」· 后续识别将参考\(remember ? "常用术语" : "本场术语")"
    }
    func update(persist: Bool = true,_ change: (inout Meeting) -> Void) {
        guard let index = meetings.firstIndex(where:{$0.id == selected && $0.deletedAt == nil}) else { return }
        change(&meetings[index]); if persist { save() }
    }
    func commitPeopleDirectory(_ next: PeopleDirectory) throws {
        guard next != peopleDirectory else { return }
        try archive.savePeopleDirectory(next)
        peopleDirectory = next
        for i in meetings.indices where meetings[i].deletedAt == nil { next.apply(to:&meetings[i]) }
        rememberedPeople = next.projected(rememberedPeople)
        sendPeopleDirectory()
        syncRecognitionTerms()
    }
    private func sendPeopleDirectory() {
        guard voiceReady, !peopleDirectory.names.isEmpty || !peopleDirectory.aliases.isEmpty else { return }
        voice.command(["command":"directory","names":peopleDirectory.names,"aliases":peopleDirectory.aliases])
    }
    func save() {
        guard archiveAvailable else { notice = "会议资料尚未成功读取，保存已暂停"; return }
        do {
            try archive.save(meetings)
            try persistSpeakerRoster()
        }
        catch { notice = "保存失败：\(error.localizedDescription)" }
    }
    private func persistSpeakerRoster() throws {
        let roster = allPeople.filter { !$0.id.hasPrefix("split:") && !$0.id.hasPrefix("guest") && !$0.name.hasPrefix("说话人 ") && $0.name != "未标记" }
        rememberedPeople = roster
        try JSONEncoder().encode(roster).write(to:directory.appendingPathComponent("people.json"),options:.atomic)
    }
    func create() {
        guard !recording && !starting && !ending && !replayingVoices else { return }
        busy = false; streaming = ""
        showingTrash = false; search = ""
        var m = Meeting(); m.summaryLanguage = summaryLanguage; meetings.insert(m, at:0); selected = m.id; elapsed = 0; save()
    }
    private func clearConnectionEvidence() {
        probeID = nil
        checking = false; connectionChecked = false; connectionFailed = false
    }
    private func recordConnection(_ connection: SummaryConnection, succeeded: Bool) {
        guard connection == summaryConnection else { return }
        if connectionChecked != succeeded { connectionChecked = succeeded }
        if connectionFailed == succeeded { connectionFailed = !succeeded }
    }
    func probe() {
        let requestID = UUID(), connection = summaryConnection
        probeID = requestID; checking = true; connectionFailed = false
        Task {
            defer { if probeID == requestID { checking = false; probeID = nil } }
            do {
                let result = try await Gateway.probe(base:connection.base,token:connection.token,agent:connection.model)
                guard probeID == requestID else { return }
                recordConnection(connection,succeeded:true)
                notice = result == .catalog ? "Gateway 认证与模型目录连接正常。模型推理仍需通过生成纪要验证。" : "Gateway 认证与对话 HTTP 接口已确认。模型推理仍需通过生成纪要验证。"
            } catch {
                guard probeID == requestID else { return }
                recordConnection(connection,succeeded:false); notice = error.localizedDescription
            }
        }
    }
    var summaryConnection: SummaryConnection { SummaryConnection(kind:providerKind,base:base,token:token,model:agent) }
    func selectProvider(_ kind: SummaryProviderKind) {
        guard kind != providerKind, !busy, !checking else { return }
        // Preserve the current configuration before changing extension.
        do { try Vault.save(token,account:providerKind.credentialAccount) }
        catch { notice = error.localizedDescription; return }
        UserDefaults.standard.set(base,forKey:providerKind.baseKey); UserDefaults.standard.set(agent,forKey:providerKind.modelKey)
        providerKind = kind; UserDefaults.standard.set(kind.rawValue,forKey:"summaryProvider")
        base = UserDefaults.standard.string(forKey:kind.baseKey) ?? ""
        agent = UserDefaults.standard.string(forKey:kind.modelKey) ?? (kind == .openClaw ? "openclaw/main" : "")
        token = Vault.read(account:kind.credentialAccount); connectionChecked = false
    }
    func saveSettings() {
        do {
            _ = try Gateway.endpoint(base)
            try Vault.save(token,account:providerKind.credentialAccount)
            UserDefaults.standard.set(base,forKey:providerKind.baseKey); UserDefaults.standard.set(agent,forKey:providerKind.modelKey)
            UserDefaults.standard.set(recognitionGain,forKey:"recognitionGain")
            notice = "连接配置已保存，令牌存放于系统钥匙串。"
        } catch { notice = error.localizedDescription }
    }
    func saveLanguageSettings() {
        UserDefaults.standard.set(interfaceLanguage,forKey:"interfaceLanguage")
        UserDefaults.standard.set([interfaceLanguage],forKey:"AppleLanguages")
        UserDefaults.standard.set(speechLocale,forKey:"speechLocale")
        UserDefaults.standard.set(summaryLanguage,forKey:"summaryLanguage")
        if !recording { update { $0.summaryLanguage = summaryLanguage } }
    }
    var canRestartForUpdate: Bool {
        compactingMeetingID == nil && !recording && !starting && !ending && !busy && summaryTasks.isEmpty &&
            documentPending.isEmpty && feishuBusy.isEmpty && !replayingVoices && reviewingOverlaps.isEmpty
    }
    func toggleRecordingPause() {
        guard recording, !starting, !ending else { return }
        if recordingPaused {
            do { try capture.resume(); recordingClock.resume(); recordingPaused = false }
            catch { notice = "无法继续录音：\(error.localizedDescription)" }
        } else if capture.pause() {
            recordingClock.pause(); elapsed = offset + recordingClock.elapsed()
            recordingPaused = true; inputLevel = -90; inputLevels = Array(repeating:-90,count:28)
            update { $0.duration = elapsed }
        }
    }
    func startNewRecording() {
        guard archiveAvailable, !recording, !starting, !ending, !replayingVoices else { return }
        if let draft = current, draft.isEmptyRecordingDraft {
            startCapture(for:draft,insertOnStart:false)
            return
        }
        var meeting = Meeting()
        meeting.summaryLanguage = summaryLanguage
        startCapture(for:meeting,insertOnStart:true)
    }
    var canResumeMeeting: Bool {
        guard archiveAvailable, !starting, !recording, !ending, !replayingVoices, !identityBusy,
              let meeting = current, meeting.deletedAt == nil, compactingMeetingID != meeting.id else { return false }
        return meeting.duration > 0 || !meeting.recordingPaths.isEmpty || !meeting.lines.isEmpty || !meeting.notes.isEmpty
    }
    func resumeMeeting() {
        guard canResumeMeeting, let meeting = current else { return }
        startCapture(for:meeting,insertOnStart:false)
    }
    func toggleRecording() {
        if recording {
            guard !ending else { return }
            ending = true; timer?.invalidate()
            Task { [self] in
                // Keep accepting final recognizer results until it has drained.
                let recordingPath = current?.audioPath
                let savedDuration = await capture.stop()
                if savedDuration > 0, let recordingPath {
                    Task { _ = try? await RecordingStorage.compact(URL(fileURLWithPath:recordingPath)) }
                }
                elapsed = offset + savedDuration
                update { $0.duration = elapsed }
                recording = false; recordingPaused = false; inputLevel = -90; captureStatus = "录音已结束"
                let session = recordingVoiceSession
                recordingVoiceSession = nil
                if voice.isRunning, let session {
                    awaitingFinalVoice = session; voice.flush()
                    try? await Task.sleep(nanoseconds:3_000_000_000)
                    finishAfterVoice(session)
                } else { ending = false; analyze(final:true); if let id = selected { reviewOverlap(in:id) } }
            }
            return
        }
        guard archiveAvailable, !starting, !ending, !replayingVoices else { return }
        guard let meeting = current else { startNewRecording(); return }
        guard meeting.deletedAt == nil, compactingMeetingID != meeting.id else { return }
        startCapture(for:meeting,insertOnStart:false)
    }
    private func startCapture(for meeting: Meeting,insertOnStart: Bool) {
        let id = meeting.id
        stopPlayback()
        starting = true
        liveCaption = ""
        UserDefaults.standard.set(recognitionGain,forKey:"recognitionGain")
        UserDefaults.standard.set(Int(microphoneID),forKey:"microphoneID")
        let url = directory.appendingPathComponent("\(id)-\(UUID()).caf")
        Task { [self] in
            defer { starting = false }
            do {
                offset = meeting.duration
                if !meeting.recordingPaths.isEmpty {
                    // After an interrupted recording, the last saved clock can lag the audio on disk.
                    let paths = meeting.recordingPaths
                    if let savedAudio = await Task.detached(priority:.userInitiated,operation:{
                        RecordingClip.totalDuration(of:paths)
                    }).value {
                        offset = max(offset,savedAudio)
                    }
                }
                if voice.isRunning {
                    let session = UUID().uuidString
                    recordingVoiceSession = session
                    voiceSessions[session] = (id,offset); voice.session(session,meetingID:id.uuidString,offset:offset)
                }
                capture.setContextualTerms(recognitionTerms(savedTerms + (meeting.corrections ?? []),names:allPeople.map(\.name)))
                try await capture.start(url:url,gain:Float(recognitionGain),device:microphoneID,localeIdentifier:speechLocale)
                // Commit a new meeting only after the device and recognizer
                // have started. A denied permission leaves history untouched.
                if insertOnStart {
                    meetings.insert(meeting,at:0); selected = id
                    showingTrash = false; search = ""
                } else {
                    // A final summary from the previous session must not mark the resumed meeting complete.
                    cancelSummary(for:id)
                    if let session = recordingVoiceSession {
                        voiceSessions = voiceSessions.filter { $0.key == session || $0.value.0 != id }
                    }
                }
                busy = false; streaming = ""
                recordingClock.start(); recordingPaused = false; inputLevels = Array(repeating:-90,count:28); elapsed = offset; recording = true
                update { meeting in
                    meeting.duration = offset; meeting.summaryState = "live"; meeting.summaryError = nil
                    meeting.appendRecording(at:url.path)
                    var locales = meeting.recordingLocales ?? [:]; locales[url.path] = speechLocale
                    meeting.recordingLocales = locales
                }
                startDocumentLinks(id:id)
                if automaticFeishu {
                    Task {
                        do { feishuReady = try await feishuClient.status()
                            if feishuReady { await performFeishuSync(id:id,final:false) }
                            else { feishuStatus = "请先登录已绑定的飞书应用" }
                        } catch { feishuStatus = error.localizedDescription }
                    }
                }
                timer = Timer.scheduledTimer(withTimeInterval:1, repeats:true) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, self.recording, self.selected == id, !self.recordingPaused, !self.ending else { return }
                        self.elapsed = self.offset + self.recordingClock.elapsed()
                        if Int(self.elapsed) % 15 == 0 { self.update { $0.duration = self.elapsed } }
                        if Int(self.elapsed) % 60 == 0, self.automaticFeishu, self.feishuReady { self.syncFeishu(final:false) }
                    }
                }
            } catch {
                if let session = recordingVoiceSession { voiceSessions.removeValue(forKey:session); recordingVoiceSession = nil }
                if (try? AVAudioFile(forReading:url).length) == 0 { try? FileManager.default.removeItem(at:url) }
                notice = error.localizedDescription
            }
        }
    }
    func canMoveMeetingToTrash(_ id: UUID) -> Bool {
        archiveAvailable && !recording && !starting && !ending && !replayingVoices && identityMeeting != id && compactingMeetingID != id
    }
    func trash(_ id: UUID) {
        guard canMoveMeetingToTrash(id), let i = meetings.firstIndex(where:{$0.id == id && $0.deletedAt == nil}) else { return }
        var next = meetings
        next[i].deletedAt = Date()
        do { try archive.save(next) } catch { notice = error.localizedDescription; return }
        cancelSummary(for:id)
        overlapTasks[id]?.cancel()
        pendingOverlapIDs.removeAll { $0 == id }
        meetings = next
        if selected == id { busy = false; streaming = ""; selected = visibleMeetings.first?.id }
        do { try persistSpeakerRoster() } catch { notice = error.localizedDescription }
    }
    private func cancelSummary(for id:UUID) {
        summaryTasks.removeValue(forKey:id)?.cancel()
        summaryRuns[id] = nil; summaryInputs[id] = nil; summaryDrafts[id] = nil
    }
    func restore(_ id: UUID) {
        guard canManageLibrary, let i = meetings.firstIndex(where:{$0.id == id && $0.deletedAt != nil}) else { return }
        var next = meetings
        next[i].deletedAt = nil; peopleDirectory.apply(to:&next[i])
        do { try archive.save(next) } catch { notice = error.localizedDescription; return }
        meetings = next; showingTrash = false; selected = id
        do { try persistSpeakerRoster() } catch { notice = error.localizedDescription }
    }
    func showTrash(_ value: Bool) {
        guard !recording && !starting && !ending && !replayingVoices else { return }
        busy = false; streaming = ""
        showingTrash = value; selected = visibleMeetings.first?.id
    }
    func deleteLine(_ id: UUID) {
        busy = false; streaming = ""
        update { $0.lines.removeAll { $0.id == id } }
    }
    func renameSpeaker(from old: String,to name: String) {
        let clean = name.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        update { m in for i in m.lines.indices where m.lines[i].speaker == old { m.lines[i].speaker = clean } }
    }
    func add(_ text: String, speaker: String) {
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
        if current == nil { create() }
        guard current?.deletedAt == nil else { return }
        update { $0.lines.append(Line(time:elapsed, speaker:speaker, text:text)) }
    }
    func correct(id: UUID, text: String, speaker: String) {
        update { meeting in
            guard let i = meeting.lines.firstIndex(where:{$0.id == id}) else { return }
            if meeting.lines[i].text != text { meeting.lines[i].original = meeting.lines[i].original ?? meeting.lines[i].text }
            if meeting.lines[i].speaker != speaker { meeting.lines[i].personID = nil }
            meeting.lines[i].text = text; meeting.lines[i].speaker = speaker
        }
    }
    func analyze(final: Bool = false) {
        guard var meeting = current, meeting.deletedAt == nil, meeting.hasShareableTranscript else { return }
        meeting.lines = meeting.lines.filter { $0.live != true }
        let isFinal = final || !recording
        guard !base.isEmpty, !token.isEmpty else {
            if isFinal { update { $0.summaryState = "connection" }; if automaticFeishu && feishuReady { syncFeishu(final:true) } }
            else { notice = "请先配置 OpenClaw 连接。" }
            return
        }
        let connection = summaryConnection, provider = summaryProvider
        let cacheSuffix = ":" + connection.cacheKey
        let fingerprint = Gateway.notesSignature(meeting:meeting,final:isFinal) + cacheSuffix
        guard summaryInputs[meeting.id] != fingerprint else { return }
        let oldFingerprintMatches = meeting.summaryFingerprint.map { stored in
            !stored.hasPrefix("v2:") && stored.hasSuffix(cacheSuffix) && stored == Gateway.notesSignature(meeting:meeting,final:isFinal,legacy:true) + cacheSuffix
        } ?? false
        if (meeting.summaryFingerprint == fingerprint || oldFingerprintMatches) && !meeting.notes.isEmpty {
            if oldFingerprintMatches { update { $0.summaryFingerprint = fingerprint } }
            if isFinal {
                if meeting.summaryState != "complete" { update { $0.summaryState = "complete" } }
                if automaticFeishu && feishuReady { syncFeishu(final:true) }
            }
            return
        }
        summaryInputs[meeting.id] = fingerprint
        summaryTasks[meeting.id]?.cancel()
        let run = UUID(); summaryRuns[meeting.id] = run
        busy = true; streaming = ""; summaryDrafts[meeting.id] = nil
        update { $0.summaryState = "generating"; $0.summaryError = nil }
        let capturedLines = meeting.lines
        summaryTasks[meeting.id] = Task {
            defer {
                if summaryRuns[meeting.id] == run {
                    summaryInputs[meeting.id] = nil; summaryTasks[meeting.id] = nil
                    summaryDrafts[meeting.id] = nil; summaryRuns[meeting.id] = nil
                }
            }
            do {
                var result = ""
                try await provider.stream(connection:connection,meeting:meeting,final:isFinal) { chunk in
                    guard self.summaryRuns[meeting.id] == run, !chunk.isEmpty else { return }
                    self.recordConnection(connection,succeeded:true)
                    result += chunk
                    self.summaryDrafts[meeting.id] = result
                    if self.selected == meeting.id { self.streaming = result }
                }
                try Task.checkCancellation()
                guard summaryRuns[meeting.id] == run,
                      let i = meetings.firstIndex(where:{$0.id == meeting.id}), meetings[i].deletedAt == nil else { return }
                var latest = meetings[i]
                latest.lines = Array(latest.lines.filter { $0.live != true }.prefix(capturedLines.count))
                guard connection == summaryConnection, Gateway.notesSignature(meeting:latest,final:isFinal) + cacheSuffix == fingerprint else {
                    meetings[i].summaryState = "retry"; save()
                    if selected == meeting.id { busy = false; streaming = "" }; return
                }
                guard !result.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw Gateway.error("模型未返回纪要正文。") }
                meetings[i].notes = result; meetings[i].summaryState = isFinal ? "complete" : "live"
                meetings[i].summarizedAt = Date(); meetings[i].summaryFingerprint = fingerprint; save()
                if automaticFeishu && feishuReady { syncFeishu(id:meeting.id,final:isFinal) }
                if selected == meeting.id { busy = false; streaming = "" }
            } catch {
                guard summaryRuns[meeting.id] == run else { return }
                let connectivity = Gateway.isConnectionFailure(error)
                if connectivity { recordConnection(connection,succeeded:false) }
                if let i = meetings.firstIndex(where:{$0.id == meeting.id}) {
                    meetings[i].summaryState = "retry"
                    meetings[i].summaryError = connectivity ? "无法连接模型，请检查连接设置。" : "未收到完整纪要，可重试。"
                    save()
                }
                if isFinal && automaticFeishu && feishuReady { syncFeishu(id:meeting.id,final:true) }
                if selected == meeting.id { busy = false; streaming = "" }
            }
        }
    }
    func select(_ id: UUID) {
        guard !recording && !starting && !ending && !replayingVoices else { return }
        selected = id; streaming = summaryDrafts[id] ?? ""
        elapsed = current?.duration ?? 0; busy = current?.summaryState == "generating"; syncRecognitionTerms()
    }
    func export() {
        guard let m = current else { return }
        let panel = NSSavePanel(); panel.nameFieldStringValue = "\(m.title).md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try m.markdown.write(to:url, atomically:true, encoding:.utf8) } catch { notice = error.localizedDescription }
    }
}
