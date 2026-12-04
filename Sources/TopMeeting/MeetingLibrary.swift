import SwiftUI
import Combine

enum AppArtwork {
    static let icon: NSImage = {
        if let url = Bundle.main.url(forResource:"TopMeeting", withExtension:"icns"), let image = NSImage(contentsOf:url) {
            return image
        }
        return NSApplication.shared.applicationIconImage ?? NSImage(systemSymbolName:"waveform", accessibilityDescription:nil)!
    }()

    @MainActor static func installDockIcon() {
        let tile = NSApp.dockTile
        guard tile.contentView == nil else { return }
        // Icon Services gives legacy ICNS files a system plate. Let the running
        // app's Dock tile draw the same transparent artwork used by the sidebar.
        let imageView = NSImageView(frame:NSRect(origin:.zero,size:tile.size))
        imageView.image = icon
        imageView.imageScaling = .scaleProportionallyUpOrDown
        tile.contentView = imageView
        tile.display()
    }
}

func localizedLibraryTitle(_ title:String) -> String {
    ["未命名会议","新会议"].contains(title) ? L10n.tr(title) : title
}

struct MeetingRail: View {
    enum Panel { case library, people }
    @EnvironmentObject private var store: MeetingStore
    @Binding var panel: Panel?
    @ViewState private var recents: [RecentMeeting] = []
    @ViewState private var hoveredMeeting: UUID?
    @ViewState private var updates: AnyCancellable?
    private struct RecentMeeting: Identifiable, Equatable {
        let id: UUID
        let title: String
        let date: Date
    }
    private var locked: Bool { store.recording || store.starting || store.ending || store.replayingVoices || store.identityBusy }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            recordingCard.padding(.horizontal,11).padding(.top,46)
            HStack(spacing:4) {
                Text(L10n.tr("最近会议")).font(MeetingStyle.metadata).foregroundStyle(MeetingStyle.detail).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { panel = .library } label: {
                    Image(systemName:"magnifyingglass").font(.system(size:13,weight:.medium)).frame(width:26,height:26)
                }.buttonStyle(MeetingQuietButtonStyle()).keyboardShortcut("f")
                    .accessibilityIdentifier("rail.history").accessibilityLabel(L10n.tr("历史会议")).help(L10n.tr("查看全部会议")+"  ⌘F")
                    .popover(isPresented:showing(.library),arrowEdge:.trailing) { MeetingLibrary(close:{panel = nil}) }
            }.padding(.leading,16).padding(.trailing,11).padding(.top,17).padding(.bottom,3)
            if recents.isEmpty {
                Text(L10n.tr("新录音会显示在这里。")).font(.system(size:12)).foregroundStyle(MeetingStyle.detail)
                    .padding(.horizontal,16).padding(.vertical,10)
            }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:3) {
                    ForEach(recents) { item in
                        let selected = store.selected == item.id
                        HStack(spacing:0) {
                        Button {
                            if store.showingTrash { store.showingTrash = false }
                            store.select(item.id)
                        } label: {
                            VStack(alignment:.leading,spacing:5) {
                                Text(verbatim:localizedLibraryTitle(item.title)).font(.system(size:13,weight:selected ? .semibold : .medium))
                                    .lineLimit(2).multilineTextAlignment(.leading)
                                HStack(spacing:4) {
                                    if selected && store.recording {
                                        Circle().fill(store.recordingPaused ? MeetingStyle.warning : MeetingStyle.accent).frame(width:5,height:5)
                                        Text(L10n.tr(store.recordingPaused ? "已暂停" : "录音中"))
                                        Text("·").accessibilityHidden(true)
                                    }
                                    Text(item.date,format:.dateTime.month().day().hour().minute())
                                }.font(.system(size:11)).foregroundStyle(MeetingStyle.detail)
                            }.padding(.horizontal,10).padding(.vertical,9).frame(maxWidth:.infinity,alignment:.leading)
                        }.buttonStyle(MeetingQuietButtonStyle(selected:selected)).disabled(locked && !selected)
                            .accessibilityAddTraits(selected ? [.isSelected] : [])
                            .accessibilityIdentifier("recent."+item.id.uuidString)
                        Menu {
                            Button(role:.destructive) { store.trash(item.id) } label: {
                                Label(L10n.tr("删除会议"),systemImage:"trash")
                            }.disabled(!store.canMoveMeetingToTrash(item.id))
                        } label: {
                            Image(systemName:"ellipsis").frame(width:23,height:30)
                        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                            .foregroundStyle(MeetingStyle.detail)
                            .opacity(selected || hoveredMeeting == item.id ? 1 : 0.55)
                            .accessibilityIdentifier("recent.menu."+item.id.uuidString)
                            .accessibilityLabel(L10n.tr("会议操作")+" · "+localizedLibraryTitle(item.title))
                            .help(L10n.tr("会议操作"))
                        }.onHover { inside in hoveredMeeting = inside ? item.id : (hoveredMeeting == item.id ? nil : hoveredMeeting) }
                    }
                }.padding(.horizontal,8)
            }
            Spacer(minLength:5)
            Divider().padding(.horizontal,12)
            HStack {
                Button { panel = .people } label: {
                    Label(L10n.tr("常用参会人"),systemImage:"person.2").font(.system(size:12,weight:.medium))
                        .padding(.horizontal,7).frame(height:32)
                }.buttonStyle(MeetingQuietButtonStyle(selected:panel == .people))
                    .accessibilityIdentifier("rail.people").help(L10n.tr("常用参会人"))
                    .popover(isPresented:showing(.people),arrowEdge:.trailing) { PeopleLibrary(close:{panel = nil}) }
                Spacer()
                SettingsLink { Image(systemName:"gearshape").font(.system(size:14)).frame(width:30,height:32) }
                    .buttonStyle(MeetingQuietButtonStyle()).help(L10n.tr("设置")).accessibilityLabel(L10n.tr("设置"))
            }.foregroundStyle(MeetingStyle.detail).padding(.horizontal,8).padding(.vertical,9)
        }
        .background(.white,in:RoundedRectangle(cornerRadius:16,style:.continuous))
        .overlay(RoundedRectangle(cornerRadius:16,style:.continuous).strokeBorder(MeetingStyle.border.opacity(0.6)).allowsHitTesting(false))
        .shadow(color:.black.opacity(0.035),radius:4,y:1)
            .onAppear {
                func recent(_ meetings:[Meeting]) -> [RecentMeeting] {
                    meetings.filter { $0.deletedAt == nil }.sorted { $0.date > $1.date }.prefix(30)
                        .map { RecentMeeting(id:$0.id,title:$0.sidebarTitle,date:$0.date) }
                }
                recents = recent(store.meetings)
                updates = store.$meetings.dropFirst().debounce(for:.milliseconds(100),scheduler:RunLoop.main)
                    .map(recent).removeDuplicates().sink { recents = $0 }
            }.onDisappear { updates = nil }
    }
    private func showing(_ target:Panel) -> Binding<Bool> {
        Binding(get:{ panel == target },set:{ if !$0 && panel == target { panel = nil } })
    }
    @ViewBuilder private var recordingCard: some View {
        if store.starting || store.recording || store.ending {
            let state = store.ending ? "正在收尾" : store.starting ? "准备录音…" : store.recordingPaused ? "已暂停" : "录音中"
            cardFace(label:state,symbol:store.recordingPaused ? "pause.fill" : "waveform",idle:false)
                .accessibilityElement(children:.ignore).accessibilityLabel("TopMeeting").accessibilityValue(L10n.tr(state))
                .accessibilityIdentifier("record.status")
        } else {
            Button(action:store.startNewRecording) {
                cardFace(label:"开始录音",symbol:"waveform",idle:true)
            }.buttonStyle(.plain).disabled(locked)
                .keyboardShortcut("n",modifiers:.command)
                .accessibilityLabel(L10n.tr("开始录音")).accessibilityIdentifier("record.new")
                .help(L10n.tr("开始录音")+"  ⌘N")
        }
    }

    private func cardFace(label:String,symbol:String,idle:Bool) -> some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:7) {
                Image(nsImage:AppArtwork.icon).resizable().interpolation(.high).frame(width:29,height:29).accessibilityHidden(true)
                Text("TopMeeting").font(.system(size:15,weight:.semibold)).foregroundStyle(Color(red:0.12,green:0.20,blue:0.34))
            }
            HStack(spacing:6) {
                Image(systemName:symbol).font(.system(size:13,weight:.medium))
                Text(L10n.tr(label)).font(.system(size:12,weight:.semibold))
            }.frame(maxWidth:.infinity,minHeight:30)
                .foregroundStyle(Color(red:0.15,green:0.28,blue:0.56))
                .background(.white.opacity(idle ? 0.92 : 0.52),in:RoundedRectangle(cornerRadius:8))
        }.padding(11).frame(maxWidth:.infinity,alignment:.leading)
            .background(LinearGradient(colors:[Color(red:0.90,green:0.94,blue:0.99),Color(red:0.71,green:0.80,blue:0.96)],
                                       startPoint:.topLeading,endPoint:.bottomTrailing),in:RoundedRectangle(cornerRadius:13))
            .overlay(RoundedRectangle(cornerRadius:13).strokeBorder(Color(red:0.54,green:0.65,blue:0.81).opacity(0.35),lineWidth:0.7))
            .contentShape(RoundedRectangle(cornerRadius:13))
    }

}

struct LibrarySearch: View {
    let prompt: String
    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var body: some View {
        HStack(spacing:7) {
            Image(systemName:"magnifyingglass").frame(width:15).accessibilityHidden(true)
            TextField(L10n.tr(prompt),text:$text).textFieldStyle(.plain).focused(focus)
            if !text.isEmpty {
                Button { text = ""; focus.wrappedValue = true } label: {
                    Image(systemName:"xmark.circle.fill").frame(width:23,height:24)
                }.buttonStyle(MeetingQuietButtonStyle()).accessibilityLabel(L10n.tr("清除搜索"))
            }
        }.font(.system(size:12)).foregroundStyle(MeetingStyle.detail)
            .padding(.leading,9).padding(.trailing,3).frame(height:32)
            .background(MeetingStyle.surface,in:RoundedRectangle(cornerRadius:8))
            .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(focus.wrappedValue ? MeetingStyle.accent.opacity(0.55) : MeetingStyle.border))
    }
}

struct MeetingLibrary: View {
    @EnvironmentObject private var store: MeetingStore
    let close: () -> Void
    @FocusState private var searchFocused: Bool
    @FocusState private var renameFocused: Bool
    @ViewState private var editing: UUID?
    @ViewState private var draft = ""
    @ViewState private var changingProject = false
    @ViewState private var project: String?
    @ViewState private var projects: [String] = []
    @ViewState private var groups: [MeetingGroup] = []
    @ViewState private var updates: AnyCancellable?
    @ViewState private var failure = ""
    private var locked: Bool { store.recording || store.starting || store.ending || store.replayingVoices || store.identityBusy }

    var body: some View {
        VStack(alignment:.leading,spacing:0) {
            HStack(spacing:8) {
                Text(L10n.tr(store.showingTrash ? "最近删除" : "历史会议")).font(MeetingStyle.panelTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                if !store.showingTrash {
                    Button { store.create(); close() } label: {
                        Label(L10n.tr("新建会议"),systemImage:"plus").font(.system(size:12,weight:.medium))
                            .padding(.horizontal,8).frame(height:28)
                    }.buttonStyle(MeetingQuietButtonStyle()).disabled(locked)
                }
            }.padding(.horizontal,16).padding(.top,13)
            LibrarySearch(prompt:"搜索会议、纪要或说话人",text:$store.search,focus:$searchFocused)
                .padding(.horizontal,16).padding(.vertical,9)
            HStack(spacing:5) {
                if !store.showingTrash {
                    Menu {
                        Picker(L10n.tr("会议状态"),selection:$store.meetingFilter) {
                            ForEach(MeetingFilter.allCases) { Text(L10n.tr($0.rawValue)).tag($0) }
                        }
                    } label: { Label(L10n.tr(store.meetingFilter.rawValue),systemImage:"line.3.horizontal.decrease") }
                        .menuStyle(.borderlessButton).fixedSize().help(L10n.tr("会议状态"))
                    if !projects.isEmpty {
                        Menu {
                            Button(L10n.tr("全部项目")) { project = nil }
                            ForEach(projects,id:\.self) { item in
                                Button { project = item } label: {
                                    if project == item { Label(item,systemImage:"checkmark") }
                                    else { Text(verbatim:item) }
                                }
                            }
                        } label: {
                            Label(project ?? L10n.tr("项目"),systemImage:"folder").lineLimit(1)
                        }.menuStyle(.borderlessButton).frame(maxWidth:110,alignment:.leading).help(L10n.tr("按项目筛选"))
                    }
                }
                Spacer()
                Button { editing = nil; store.showTrash(!store.showingTrash) } label: {
                    Label(L10n.tr(store.showingTrash ? "返回会议资料库" : "最近删除"),systemImage:store.showingTrash ? "arrow.uturn.backward" : "trash")
                        .padding(.horizontal,6).frame(height:26)
                }.buttonStyle(MeetingQuietButtonStyle()).disabled(locked)
            }.font(MeetingStyle.metadata).foregroundStyle(MeetingStyle.detail).padding(.horizontal,15).padding(.bottom,5)
            Divider().padding(.horizontal,16)
            if !failure.isEmpty { Text(L10n.tr(failure)).font(.caption).foregroundStyle(MeetingStyle.warning).padding(.horizontal,16).padding(.top,5) }
            ScrollView {
                LazyVStack(alignment:.leading,spacing:3) {
                    if groups.isEmpty { Text(L10n.tr("没有匹配的会议")).font(.caption).foregroundStyle(MeetingStyle.detail).padding(12) }
                    ForEach(groups) { group in
                        Text(L10n.tr(group.id)).font(MeetingStyle.metadata).foregroundStyle(MeetingStyle.detail)
                            .padding(.leading,9).padding(.top,12).padding(.bottom,3)
                        ForEach(group.meetings) { meeting in row(meeting) }
                    }
                }.padding(.horizontal,9).padding(.bottom,14)
            }
        }.frame(width:362,height:488).background(MeetingStyle.surface)
            .onAppear {
                searchFocused = true; refresh()
                updates = Publishers.Merge4(store.$meetings.dropFirst().map { _ in () },store.$search.dropFirst().map { _ in () },
                                            store.$meetingFilter.dropFirst().map { _ in () },store.$showingTrash.dropFirst().map { _ in () })
                    .debounce(for:.milliseconds(70),scheduler:RunLoop.main).sink { refresh() }
            }.onDisappear { updates = nil }.onChange(of:project) { _,_ in refresh() }
    }

    private func refresh() {
        projects = Array(Set(store.meetings.lazy.filter { $0.deletedAt == nil }.compactMap(\.project))).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if let project, !projects.contains(project) { self.project = nil }
        let all = store.meetingGroups
        if let project, !store.showingTrash {
            groups = all.compactMap { group in
                let matches = group.meetings.filter { $0.project == project }
                return matches.isEmpty ? nil : MeetingGroup(id:group.id,meetings:matches)
            }
        } else { groups = all }
    }

    @ViewBuilder private func row(_ m:Meeting) -> some View {
        let active = store.selected == m.id
        if editing == m.id {
            HStack(spacing:4) {
                TextField(L10n.tr(changingProject ? "项目名称（留空可清除）" : "会议主题"),text:$draft).textFieldStyle(.roundedBorder).focused($renameFocused)
                    .onSubmit { saveTitle(m.id) }.onExitCommand { editing = nil }
                if changingProject && !projects.isEmpty {
                    Menu { ForEach(projects,id:\.self) { item in Button(item) { draft = item } } } label: { Image(systemName:"folder").frame(width:20,height:23) }
                        .menuStyle(.borderlessButton).fixedSize().accessibilityLabel(L10n.tr("选择已有项目"))
                }
                Button { saveTitle(m.id) } label: { Image(systemName:"checkmark").frame(width:28,height:28) }
                    .buttonStyle(MeetingQuietButtonStyle()).disabled((!changingProject && draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty) || !store.canManageLibrary)
                    .accessibilityLabel(L10n.tr("保存")).help(L10n.tr("保存")+"  ↩")
                Button { editing = nil } label: { Image(systemName:"xmark").frame(width:25,height:28) }
                    .buttonStyle(MeetingQuietButtonStyle()).accessibilityLabel(L10n.tr("取消")).help(L10n.tr("取消")+"  Esc")
            }.padding(.horizontal,7).frame(minHeight:46).onAppear { renameFocused = true }
        } else {
            HStack(spacing:0) {
                Button { store.select(m.id); close() } label: {
                    HStack(spacing:9) {
                        Image(systemName:active ? "waveform.circle.fill" : "text.bubble").frame(width:20).font(.system(size:15))
                            .foregroundStyle(active ? MeetingStyle.accent : MeetingStyle.detail)
                        VStack(alignment:.leading,spacing:4) {
                            Text(verbatim:localizedLibraryTitle(m.sidebarTitle)).font(.system(size:13,weight:active ? .semibold : .medium)).lineLimit(2)
                            HStack(spacing:5) {
                                Text(m.date,format:.dateTime.month().day().hour().minute())
                                if m.duration > 0 { Text("·"); Text(clock(m.duration)).monospacedDigit() }
                                if let project = m.project, !project.isEmpty { Text("·"); Text(verbatim:project).lineLimit(1) }
                            }.font(.system(size:11)).foregroundStyle(MeetingStyle.detail)
                        }
                        Spacer(minLength:2)
                    }.padding(.horizontal,8).padding(.vertical,6).frame(minHeight:47).frame(maxWidth:.infinity,alignment:.leading)
                }.buttonStyle(MeetingQuietButtonStyle()).disabled(locked).accessibilityIdentifier("history.row."+m.id.uuidString).accessibilityAddTraits(active ? [.isSelected] : [])
                Menu {
                    if m.deletedAt == nil {
                        Button { draft = m.title; changingProject = false; failure = ""; editing = m.id } label: { Label(L10n.tr("重命名"),systemImage:"pencil") }
                        Button { draft = m.project ?? ""; changingProject = true; failure = ""; editing = m.id } label: { Label(L10n.tr("设置项目…"),systemImage:"folder") }
                        Button(role:.destructive) { store.trash(m.id) } label: { Label(L10n.tr("移入最近删除"),systemImage:"trash") }
                    } else { Button { store.restore(m.id) } label: { Label(L10n.tr("恢复会议"),systemImage:"arrow.uturn.backward") } }
                } label: { Image(systemName:"ellipsis").frame(width:27,height:31) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(!store.canManageLibrary)
                    .accessibilityIdentifier("history.menu."+m.id.uuidString).accessibilityLabel(L10n.tr("会议操作")+" · "+m.title).help(L10n.tr("会议操作"))
            }.padding(.trailing,4).background(active ? MeetingStyle.selected : Color.clear,in:RoundedRectangle(cornerRadius:7))
        }
    }
    private func saveTitle(_ id:UUID) {
        do {
            if changingProject { try store.setLibraryProject(id,to:draft) } else { try store.renameLibraryMeeting(id,to:draft) }
            editing = nil; failure = ""; refresh()
        }
        catch { failure = error.localizedDescription }
    }
}
