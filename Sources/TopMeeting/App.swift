import SwiftUI
import UniformTypeIdentifiers
typealias ViewState<Value> = SwiftUI.State<Value>

@main struct TopMeetingApp: App {
    @Environment(\.openWindow) private var openWindow
    @StateObject private var store = MeetingStore()
    #if canImport(Sparkle)
    @StateObject private var softwareUpdate = SoftwareUpdate()
    #endif
    @StateObject private var listeningPanel = ListeningPanelController()

    init() {
        MeetingStyle.applyAppearance()
    }

    var body: some Scene {
        WorkspaceWindow {
            Workspace().environmentObject(store).environment(\.locale,Locale(identifier:store.interfaceLanguage)).frame(minWidth:830, minHeight:570)
                .background(ListeningWindowReader(observe:listeningPanel.observeWorkspace))
                .onAppear {
                    #if canImport(Sparkle)
                    softwareUpdate.start(store:store)
                    #endif
                    listeningPanel.connect(store,showMain: {
                        openWindow(id:"main",value:WorkspaceDestination.meeting)
                        NSApp.activate(ignoringOtherApps:true)
                    })
                    NSApp.setActivationPolicy(.regular)
                    AppArtwork.installDockIcon()
                    NSApp.activate(ignoringOtherApps:true)
                }
        }
        #if canImport(Sparkle)
        .commands {
            CommandGroup(after:.appInfo) {
                Button(L10n.tr("检查更新…"),action:softwareUpdate.check)
                    .disabled(!softwareUpdate.canCheck || !store.canRestartForUpdate)
            }
        }
        #endif
        Settings { ConnectionSettings().environmentObject(store).environment(\.locale,Locale(identifier:store.interfaceLanguage)) }
    }
}
struct Workspace: View {
    private enum ReadingPage { case notes, transcript }
    private struct TranscriptJump: Equatable {
        let lineID: UUID
        let request = UUID()
    }
    @EnvironmentObject var store: MeetingStore
    @ViewState<Bool> private var paste = false
    @ViewState<Bool> private var voices = false
    @ViewState private var compressionTarget: UUID?
    @ViewState<String> private var input = ""
    @ViewState<String> private var speaker = "说话人 1"
    @ViewState<Line?> private var editing: Line? = nil
    @ViewState<Line?> private var overlapLine: Line?
    @ViewState private var chosenPage: ReadingPage?
    @FocusState private var titleFocused: Bool
    @ViewState private var titleDraft: String?
    @ViewState private var editingTitle = false
    @ViewState<Set<String>?> private var heldLines: Set<String>? = nil
    @ViewState<MeetingRail.Panel?> private var libraryPanel: MeetingRail.Panel? = nil
    @ViewState<TranscriptJump?> private var jump = nil
    @ViewState private var userScrolling = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let accent = MeetingStyle.accent
    var body: some View {
        GeometryReader { geometry in
            HStack(spacing:0) {
                MeetingRail(panel:$libraryPanel)
                    .padding(8).frame(width:geometry.size.width < 1000 ? 190 : 230)
                if let m = store.current {
                    let page = chosenPage ?? (m.notes.isEmpty && store.streaming.isEmpty ? .transcript : .notes)
                    VStack(spacing:0) {
                        VStack(alignment:.leading,spacing:0) {
                            header(m)
                            HStack(spacing:16) {
                                pageTab(.notes,current:page,title:"智能纪要")
                                pageTab(.transcript,current:page,title:"会议实录")
                                Spacer(minLength:2)
                                if page == .notes { MeetingNotesTools(m:m) }
                                else {
                                    OverlapReviewControl(meeting:m)
                                    if store.recording || heldLines != nil { followButton(m) }
                                }
                            }.padding(.horizontal,MeetingStyle.gutter)
                            Divider().padding(.horizontal,MeetingStyle.gutter)
                        }.frame(maxWidth:920)
                        Group {
                            if page == .notes {
                                MeetingNotes(m:m) { lineID in
                                    holdPosition(in:m)
                                    jump = TranscriptJump(lineID:lineID)
                                    chosenPage = .transcript
                                }
                            } else { transcript(m).id(m.id) }
                        }.frame(maxWidth:920,maxHeight:.infinity)
                        if store.recording || store.ending {
                            WorkspaceListeningStrip(store:store).padding(.horizontal,MeetingStyle.gutter).padding(.bottom,12).frame(maxWidth:920)
                        }
                    }.frame(maxWidth:.infinity,maxHeight:.infinity)
                } else {
                    MeetingEmptyState(symbol:store.showingTrash ? "trash" : "waveform",
                                      title:store.showingTrash ? "最近删除中没有会议" : "开始第一场会议",
                                      detail:store.showingTrash ? "已删除的会议会显示在这里。" : "开始录音后，在这里阅读实录与纪要。")
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }.background(MeetingStyle.canvas)
        }
        .tint(MeetingStyle.accent)
        .onDisappear { store.stopPlayback() }
        .onChange(of:store.selected) { _,_ in
            compressionTarget = nil
            chosenPage = nil; heldLines = nil; userScrolling = false; jump = nil; titleDraft = nil; editingTitle = false
        }
        .sheet(isPresented:$voices) { SpeakerPeopleView().environmentObject(store) }
        .sheet(isPresented:$paste) {
            VStack(alignment:.leading, spacing:16) {
                Text(L10n.tr("添加会议文字")).font(.title2.bold())
                Text(L10n.tr("粘贴已有转写，或补充没有被录到的发言。")).foregroundStyle(.secondary)
                TextField(L10n.tr("说话人"), text:$speaker)
                TextEditor(text:$input).font(.body).frame(height:220).border(.quaternary)
                HStack { Button(L10n.tr("取消")) { paste = false }; Spacer(); Button(L10n.tr("添加")) { store.add(input, speaker:speaker); input = ""; paste = false }.buttonStyle(.borderedProminent).disabled(input.isEmpty) }
            }.padding(28).frame(width:580)
        }
        .sheet(item:$editing) { line in LineEditor(line:line) { text, name in store.correct(id:line.id,text:text,speaker:name) } }
        .sheet(item:$overlapLine) { line in
            if let meeting = store.current, let bounds = meeting.overlapBounds(for:line) {
                OverlapPairEditor(meeting:meeting,bounds:bounds,lineID:line.id).environmentObject(store)
            }
        }
        .disabled(!store.archiveAvailable)
        .alert("TopMeeting", isPresented:Binding(get:{store.notice != nil},set:{if !$0 { store.notice = nil }})) { Button(L10n.tr("好")) { store.notice = nil } } message: { Text(L10n.tr(store.notice ?? "")) }
    }
    private func holdPosition(in meeting: Meeting) {
        chosenPage = .transcript
        guard heldLines == nil else { return }
        heldLines = Set(meeting.transcriptItems(meeting.transcriptParagraphs).map(\.id))
    }

    private func pageTab(_ tab:ReadingPage,current:ReadingPage,title:String) -> some View {
        Button {
            chosenPage = tab
        } label: {
            Text(L10n.tr(title)).font(.system(size:13,weight:tab == current ? .semibold : .medium))
                .foregroundStyle(tab == current ? MeetingStyle.ink : MeetingStyle.detail)
                .padding(.horizontal,1).frame(height:39)
                .overlay(alignment:.bottom) {
                    if tab == current { Capsule().fill(accent).frame(height:2) }
                }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(tab == current ? [.isSelected] : [])
            .accessibilityIdentifier(tab == .notes ? "view.notes" : "view.transcript")
    }

    private func header(_ m: Meeting) -> some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:8) {
                title(m).frame(maxWidth:.infinity,alignment:.leading)
                if store.canResumeMeeting {
                    Button(action:store.resumeMeeting) {
                        Label(L10n.tr("继续会议"),systemImage:"play.fill")
                    }.buttonStyle(MeetingSecondaryButtonStyle())
                        .help(L10n.tr("继续录制本场会议"))
                        .accessibilityIdentifier("record.resumeMeeting")
                }
                Menu {
                    Button { paste = true } label: { Label(L10n.tr("添加会议文字"),systemImage:"text.badge.plus") }.disabled(m.deletedAt != nil)
                    Button(action:store.export) { Label(L10n.tr("导出会议"),systemImage:"square.and.arrow.up") }
                    if m.deletedAt == nil && !m.recordingPaths.isEmpty {
                        Button { compressionTarget = m.id } label: {
                            Label(L10n.tr("压缩录音…"),systemImage:"arrow.down.right.and.arrow.up.left")
                        }.disabled(!store.canCompactRecordings(in:m))
                    }
                    Divider()
                    if m.deletedAt == nil {
                        Button(role:.destructive) { store.trash(m.id) } label: {
                            Label(L10n.tr("删除会议"),systemImage:"trash")
                        }.disabled(!store.canMoveMeetingToTrash(m.id))
                    } else {
                        Button { store.restore(m.id) } label: { Label(L10n.tr("恢复会议"),systemImage:"arrow.uturn.backward") }
                            .disabled(!store.canManageLibrary)
                    }
                } label: { Image(systemName:"ellipsis").frame(width:23,height:27) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityIdentifier("meeting.actions").accessibilityLabel(L10n.tr("会议操作")).help(L10n.tr("会议操作"))
                    .confirmationDialog(L10n.tr("压缩这场会议的录音？"),isPresented:Binding(
                        get:{ compressionTarget != nil },set:{ if !$0 { compressionTarget = nil } }
                    ),titleVisibility:.visible,presenting:compressionTarget) { meetingID in
                        Button(L10n.tr("压缩录音"),role:.destructive) {
                            Task {
                                guard let result = await store.compactRecordings(in:meetingID) else { return }
                                let space = ByteCountFormatter.string(fromByteCount:result.saved,countStyle:.file)
                                if result.failed > 0 {
                                    store.notice = String(format:L10n.tr("已节省 %@，有 %ld 段未处理。请检查录音文件和磁盘空间后重试。"),space,result.failed)
                                } else if result.saved > 0 {
                                    store.notice = String(format:L10n.tr("录音压缩完成，已节省 %@。"),space)
                                } else {
                                    store.notice = L10n.tr("未节省空间。已压缩或尚未写完的录音会跳过。")
                                }
                            }
                        }
                        Button(L10n.tr("取消"),role:.cancel) {}
                    } message: { _ in
                        Text(L10n.tr("将在本机用 16 位压缩音频替换本场旧录音。原采样率和声道将保留，旧录音的更高位深无法恢复。"))
                    }
            }
            HStack(spacing:7) {
                Text(m.date,format:.dateTime.year().month().day())
                if m.duration > 0 && !store.recording {
                    Text("·").accessibilityHidden(true)
                    Text(clock(m.duration)).monospacedDigit()
                }
                if !store.meetingSpeakers.isEmpty {
                    Text("·").accessibilityHidden(true)
                    Button { voices = true } label: {
                        HStack(spacing:4) { Image(systemName:"person.2"); Text(L10n.tr("\(store.meetingSpeakers.count) 位说话人")); Image(systemName:"chevron.down").font(.system(size:8)) }
                    }.buttonStyle(.plain).help(L10n.tr("查看与管理本场说话人")).accessibilityIdentifier("meeting.speakers")
                }
                if m.deletedAt != nil { MeetingBadge(title:"最近删除",symbol:"trash",tint:MeetingStyle.warning) }
                if store.compactingMeetingID == m.id {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在压缩录音…"))
                }
                Spacer()
                MeetingDocumentsControl(meeting:m)
            }.font(.system(size:11,weight:.medium)).foregroundStyle(MeetingStyle.detail)
        }.padding(.horizontal,MeetingStyle.gutter).padding(.top,54).padding(.bottom,6)
    }

    @ViewBuilder private func title(_ meeting:Meeting) -> some View {
        let preview = localizedLibraryTitle(meeting.sidebarTitle)
        Group {
            if editingTitle {
                TextField(L10n.tr("会议主题"),text:Binding(get:{ titleDraft ?? "" },set:{ value in
                    titleDraft = value; store.update { $0.title = value.isEmpty ? "未命名会议" : value }
                }),prompt:Text(verbatim:preview).foregroundColor(MeetingStyle.ink))
                    .textFieldStyle(.plain).focused($titleFocused).onAppear { titleFocused = true }
                    .onChange(of:titleFocused) { _,focused in if !focused { editingTitle = false; titleDraft = nil } }
                    .onSubmit { editingTitle = false }.onExitCommand { editingTitle = false }
            } else {
                Button {
                    let name = meeting.title.trimmingCharacters(in:.whitespacesAndNewlines)
                    titleDraft = ["","未命名会议","新会议"].contains(name) ? "" : meeting.title
                    editingTitle = true
                } label: { Text(verbatim:preview).lineLimit(1).truncationMode(.tail) }
                    .buttonStyle(.plain).disabled(meeting.deletedAt != nil).help(L10n.tr("重命名"))
                    .accessibilityLabel(L10n.tr("会议主题")+" · "+preview)
            }
        }.font(.system(size:24,weight:.semibold)).foregroundStyle(MeetingStyle.ink)
    }
    private func followButton(_ m:Meeting) -> some View {
        Button {
            if heldLines == nil { holdPosition(in:m) } else { heldLines = nil }
        } label: {
            Label(L10n.tr(heldLines == nil ? "跟随中" : "跟随已暂停"),systemImage:heldLines == nil ? "arrow.down.to.line" : "pause.fill")
                .font(MeetingStyle.metadata)
        }.buttonStyle(.plain).foregroundStyle(MeetingStyle.detail).help(L10n.tr("选词纠错时会暂停跟随"))
    }

    func transcript(_ m: Meeting) -> some View {
        let items = m.transcriptItems(m.transcriptParagraphs)
        let pending = heldLines.map { seen in items.lazy.filter { !seen.contains($0.id) }.count } ?? 0
        return VStack(alignment:.leading,spacing:0) {
            ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment:.leading,spacing:0) {
                    if items.isEmpty {
                        Group {
                            if m.deletedAt != nil {
                                MeetingEmptyState(symbol:"waveform",title:"本场暂无实录",detail:"恢复这场会议后可以继续录音。")
                            } else if store.canResumeMeeting {
                                MeetingEmptyState(symbol:"waveform",title:"本场暂无实录",detail:"从右上角继续录音，新发言会保存在本场会议里。")
                            } else {
                                MeetingEmptyState(symbol:"waveform",title:"等待第一句发言",
                                                  detail:store.recording ? "完整发言会自动进入实录。" : "点击开始录音，首次使用需允许麦克风和语音识别。")
                            }
                        }.padding(.vertical,32)
                    }
                    ForEach(items) { item in
                        switch item {
                        case .review(let passage):
                            OverlapTranscriptView(meeting:m,passages:[passage]) { holdPosition(in:m) }
                                .environmentObject(store)
                        case .separated(let row):
                            SeparatedTranscriptRow(meeting:m,row:row,onInteraction:{ holdPosition(in:m) })
                                .environmentObject(store).id(row.id)
                        case .speech(let piece):
                        let line = piece.source
                        HStack(alignment:.top,spacing:11) {
                            timestamp(for:line,time:piece.time,meeting:m)
                            MeetingAvatar(name:piece.speaker,identity:piece.speakerIDs.first ?? piece.speaker)
                            VStack(alignment:.leading,spacing:4) {
                                HStack(spacing:5) {
                                    let identities = piece.speakerIDs.filter { $0 != "unknown" }
                                    if identities.isEmpty {
                                        SpeakerDropdown(speaker:VoiceProfile(id:"manual:"+line.id.uuidString,name:piece.speaker,seconds:0)) { holdPosition(in:m) }
                                    } else {
                                        ForEach(identities,id:\.self) { id in
                                            SpeakerDropdown(speaker:VoiceProfile(id:id,name:piece.speakerNames[id] ?? m.voiceNames?[id] ?? piece.speaker,seconds:0), time:line.words?.first?.start ?? line.time) { holdPosition(in:m) }
                                        }
                                    }
                                    Spacer()
                                    Button { holdPosition(in:m); editing = line } label: { Image(systemName:"pencil").frame(width:22,height:22) }
                                        .buttonStyle(.plain).foregroundStyle(MeetingStyle.detail).help(L10n.tr("纠正文字或标记说话人"))
                                        .accessibilityLabel(L10n.tr("纠正文字或标记说话人")).disabled(m.deletedAt != nil)
                                }
                                if piece.hasUnconfirmedSpeech {
                                    Text(L10n.tr("部分发言身份待确认")).font(.caption2).foregroundStyle(.secondary)
                                }
                                SelectableTranscript(text:piece.text,editable:line.live != true && m.deletedAt == nil,onInteraction: { holdPosition(in:m) }) { selection,replacement,remember in
                                    let origin = piece.sourceRange?.location ?? 0
                                    try store.correctWord(lineID:line.id,expected:line.text,range:NSRange(location:origin+selection.location,length:selection.length),replacement:replacement,remember:remember)
                                }
                                if piece.overlap { Label(L10n.tr("多人重叠发言 · 转写可能不完整"),systemImage:"waveform.path.badge.plus").font(.caption2).foregroundStyle(MeetingStyle.warning) }
                                if line.original != nil { Label(L10n.tr("已人工修订"),systemImage:"checkmark.circle").font(.caption2).foregroundStyle(.secondary) }
                            }
                        }.padding(.vertical,13).frame(maxWidth:.infinity,alignment:.leading)
                            .background(jump?.lineID == line.id ? MeetingStyle.selected.opacity(0.55) : Color.clear,
                                        in:RoundedRectangle(cornerRadius:8))
                            .id(piece.id).contextMenu {
                            Button(L10n.tr("修改文字与说话人")) { holdPosition(in:m); editing = line }.disabled(line.live == true || m.deletedAt != nil)
                            Button(L10n.tr("标记两人同时发言")) { holdPosition(in:m); overlapLine = line }
                                .disabled(m.deletedAt != nil || m.overlapBounds(for:line) == nil)
                            Button(L10n.tr("删除这段发言"),role:.destructive) { store.deleteLine(line.id) }.disabled(line.live == true || m.deletedAt != nil)
                        }
                        }
                    }
                    Color.clear.frame(height:1).id("transcript-bottom")
                }.padding(.horizontal,MeetingStyle.gutter).padding(.vertical,3)
            }
            .onScrollPhaseChange { _,phase in userScrolling = phase == .interacting || phase == .decelerating }
            .onScrollGeometryChange(for:CGFloat.self,of:{ $0.contentOffset.y }) { old,new in
                if userScrolling && new < old - 0.25 { holdPosition(in:m) }
            }
            .onChange(of:jump,initial:true) { _,target in
                guard let target else { return }
                Task { @MainActor in
                    await Task.yield()
                    guard jump == target else { return }
                    let original = target.lineID.uuidString
                    let destination = items.contains(where:{ $0.id == original }) ? original : items.first(where:{
                        if case .separated(let row) = $0 { return row.replacedLine?.id == target.lineID || (row.track.verified == true && row.citationID == target.lineID) }
                        return false
                    })?.id ?? original
                    if reduceMotion { scroll.scrollTo(destination,anchor:.center) }
                    else { withAnimation(.easeOut(duration:0.2)) { scroll.scrollTo(destination,anchor:.center) } }
                }
            }
            .onChange(of:items.last?.id) { _,_ in if heldLines == nil { scroll.scrollTo("transcript-bottom",anchor:.bottom) } }
            .onChange(of:heldLines == nil) { _,following in
                if following { scroll.scrollTo("transcript-bottom",anchor:.bottom) }
            }
            .overlay(alignment:.bottom) {
                if pending > 0 {
                    Button { heldLines = nil } label: {
                        Label(String(format:L10n.tr("%d 条新发言"),pending),systemImage:"arrow.down")
                            .font(.system(size:12,weight:.medium)).foregroundStyle(accent).padding(.horizontal,12).frame(minHeight:28)
                            .background(MeetingStyle.selected,in:Capsule()).overlay(Capsule().strokeBorder(MeetingStyle.border))
                    }.buttonStyle(.plain).help(L10n.tr("回到最新")).padding(.bottom,7)
                }
            }
            }
            if !store.correctionStatus.isEmpty { Label(store.correctionStatus,systemImage:"checkmark.circle.fill").font(.caption2).foregroundStyle(accent).padding(.horizontal,22).padding(.vertical,8) }
            if !m.recordingPaths.isEmpty { Button { NSWorkspace.shared.activateFileViewerSelecting(m.recordingPaths.map { URL(fileURLWithPath:$0) }) } label: { Label(L10n.tr("查看原始录音"),systemImage:"waveform.path") }.buttonStyle(.plain).font(.caption).foregroundStyle(.secondary).padding(.horizontal,20).padding(.bottom,12) }
        }
    }
    @ViewBuilder private func timestamp(for line: Line,time:Double,meeting:Meeting) -> some View {
        let playable = !meeting.recordingPaths.isEmpty && !store.recording && !store.starting && !store.ending
        Group {
            if playable {
                let playing = store.playingLine == line.id
                Button { store.playLine(line,from:time) } label: {
                    HStack(spacing:3) { Image(systemName:playing ? "stop.fill" : "play.fill").font(.system(size:8)); Text(clock(time)) }
                }.buttonStyle(.plain).accessibilityLabel(L10n.tr(playing ? "停止回听" : "回听这段发言") + " " + clock(time))
                    .help(L10n.tr(playing ? "停止回听" : "回听这段发言"))
            } else { Text(clock(time)) }
        }.font(.system(size:11,weight:.medium)).monospacedDigit().foregroundStyle(playable ? accent : MeetingStyle.detail)
            .frame(minWidth:48,alignment:.leading).frame(height:27)
    }

}

struct LineEditor: View {
    @Environment(\.dismiss) var dismiss
    @ViewState<Line> var line: Line
    var save: (String,String) -> Void
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            Text(L10n.tr("纠正这段发言")).font(.title2.bold())
            VStack(alignment:.leading,spacing:6) {
                Text(L10n.tr("说话人")).font(MeetingStyle.metadata).foregroundStyle(MeetingStyle.detail)
                TextField(L10n.tr("说话人姓名"),text:$line.speaker).textFieldStyle(.roundedBorder)
            }
            VStack(alignment:.leading,spacing:6) {
                Text(L10n.tr("发言内容")).font(MeetingStyle.metadata).foregroundStyle(MeetingStyle.detail)
                TextEditor(text:$line.text).font(.system(size:14)).scrollContentBackground(.hidden)
                    .padding(7).frame(height:160).background(MeetingStyle.surface,in:RoundedRectangle(cornerRadius:7))
                    .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(MeetingStyle.border)).accessibilityLabel(L10n.tr("发言内容"))
            }
            Text(L10n.tr("原始识别内容会保留，后续纪要使用修订版本。仅修改本段说话人。")).font(.caption).foregroundStyle(.secondary)
            HStack { Button(L10n.tr("取消")) { dismiss() }; Spacer(); Button(L10n.tr("保存修订")) { save(line.text,line.speaker); dismiss() }.buttonStyle(MeetingPrimaryButtonStyle()).disabled(line.text.isEmpty || line.speaker.isEmpty) }
        }.padding(24).frame(width:550).background(MeetingStyle.surface).tint(MeetingStyle.accent)
    }
}
