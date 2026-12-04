import SwiftUI
import Combine

struct PeopleLibrary: View {
    @EnvironmentObject private var store: MeetingStore
    let close: () -> Void
    @ViewState private var people: [LibraryPerson] = []
    @ViewState private var homonyms: [String:[String]] = [:]
    @ViewState private var index: [UUID:Meeting] = [:]
    @ViewState private var updates: AnyCancellable?
    @ViewState private var search = ""
    @ViewState private var favoritesOnly = false
    @ViewState private var selected: String?
    @ViewState private var edit: Edit?
    @ViewState private var draft = ""
    @ViewState private var target = ""
    @ViewState private var failure = ""
    @FocusState private var searchFocused: Bool
    @FocusState private var nameFocused: Bool
    private enum Edit { case add, rename, merge }

    var body: some View {
        VStack(spacing:0) {
            if edit == .add {
                editor(title:"新增参会人",back:{ edit = nil }) {
                    nameField()
                    Text(L10n.tr("先保存姓名，开会时可以关联声音。")).font(.caption).foregroundStyle(MeetingStyle.detail)
                    confirm("添加") { selected = try store.addLibraryPerson(draft); favoritesOnly = false; search = "" }
                }
            } else if let person = people.first(where:{ $0.id == selected }) {
                if edit == .rename {
                    editor(title:"修改姓名",back:{ edit = nil }) {
                        nameField()
                        Text(String(format:L10n.tr("将更新此人在 %d 场会议中的姓名。"),person.meetingIDs.count))
                            .font(.caption).foregroundStyle(MeetingStyle.detail)
                        confirm("确认改名") { try store.renameLibraryPerson(person.id,to:draft) }
                    }
                } else if edit == .merge {
                    let others = people.filter { $0.canManage && $0.id != person.id }
                    editor(title:"合并参会人",back:{ edit = nil }) {
                        Text(verbatim:displayName(person)).font(.system(size:15,weight:.semibold))
                        Picker(L10n.tr("合并至"),selection:$target) {
                            Text(L10n.tr("选择保留的参会人")).tag("")
                            ForEach(others,id:\.id) { candidate in
                                Text(verbatim:displayName(candidate)+" · "+meetingHint(candidate,in:index)).tag(candidate.id)
                            }
                        }
                        if let retained = others.first(where:{ $0.id == target }) {
                            Text(String(format:L10n.tr("确认是同一人后，将「%@」并入「%@」。涉及 %d 场会议。"),
                                        displayName(person),displayName(retained),Set(person.meetingIDs + retained.meetingIDs).count))
                                .font(.system(size:12)).foregroundStyle(MeetingStyle.detail).fixedSize(horizontal:false,vertical:true)
                        }
                        confirm("确认合并",valid:!target.isEmpty) {
                            try store.mergeLibraryPerson(person.id,into:target); selected = target
                        }
                    }
                } else { detail(person,people:people,meetings:index) }
            } else {
                directory(people,meetings:index)
            }
        }.frame(width:366,height:488).background(MeetingStyle.surface)
            .onChange(of:selected) { _,_ in failure = "" }
            .onAppear {
                refresh()
                updates = Publishers.Merge4(store.$meetings.dropFirst().map { _ in () },store.$voiceProfiles.dropFirst().map { _ in () },
                                            store.$rememberedPeople.dropFirst().map { _ in () },store.$peopleDirectory.dropFirst().map { _ in () })
                    .throttle(for:.milliseconds(200),scheduler:RunLoop.main,latest:true)
                    .receive(on:RunLoop.main).sink { refresh() }
            }.onDisappear { updates = nil }
    }

    private func refresh() {
        let roster = store.libraryPeople
        people = roster
        homonyms = Dictionary(grouping:roster,by:\.name).filter { $0.value.count > 1 }.mapValues { $0.map(\.id) }
        index = Dictionary(store.meetings.lazy.filter { $0.deletedAt == nil }.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
    }

    @ViewBuilder private func directory(_ people:[LibraryPerson],meetings:[UUID:Meeting]) -> some View {
        let query = search.trimmingCharacters(in:.whitespacesAndNewlines)
        let filtered = people.filter { (!favoritesOnly || $0.favorite) && (query.isEmpty || $0.name.localizedStandardContains(query)) }
        HStack {
            Text(L10n.tr("常用参会人")).font(MeetingStyle.panelTitle).accessibilityAddTraits(.isHeader)
            Spacer()
            Button { draft = ""; failure = ""; edit = .add } label: {
                Label(L10n.tr("新增"),systemImage:"person.badge.plus").font(.system(size:12,weight:.medium))
                    .padding(.horizontal,8).frame(height:28)
            }.buttonStyle(MeetingQuietButtonStyle()).disabled(!store.canManageLibrary).accessibilityIdentifier("people.add")
        }.padding(.horizontal,16).padding(.top,13)
        LibrarySearch(prompt:"搜索姓名或称呼",text:$search,focus:$searchFocused)
            .padding(.horizontal,16).padding(.vertical,9)
        HStack(spacing:4) {
            ForEach([false,true],id:\.self) { favorite in
                Button { favoritesOnly = favorite } label: {
                    Text(L10n.tr(favorite ? "已收藏" : "全部")).font(MeetingStyle.metadata)
                        .padding(.horizontal,9).frame(height:26)
                }.buttonStyle(MeetingQuietButtonStyle(selected:favoritesOnly == favorite))
                    .accessibilityAddTraits(favoritesOnly == favorite ? [.isSelected] : [])
            }
            Spacer()
        }.padding(.horizontal,14).padding(.bottom,5)
        Divider().padding(.horizontal,16)
        ScrollView {
            LazyVStack(alignment:.leading,spacing:2) {
                if filtered.isEmpty {
                    Text(L10n.tr(query.isEmpty && people.isEmpty ? "标记会议中的姓名后，可在这里找到参会人。" : "没有匹配的参会人"))
                        .font(.system(size:12)).foregroundStyle(MeetingStyle.detail).padding(12)
                }
                ForEach(filtered,id:\.id) { person in
                    Button { selected = person.id } label: {
                        HStack(spacing:10) {
                            MeetingAvatar(name:person.name,identity:person.id,size:31)
                            VStack(alignment:.leading,spacing:3) {
                                Text(verbatim:displayName(person)).font(.system(size:13,weight:.semibold)).lineLimit(2)
                                Text(meetingHint(person,in:meetings)).font(.system(size:11)).foregroundStyle(MeetingStyle.detail).lineLimit(1)
                            }
                            Spacer()
                            if person.favorite { Image(systemName:"star.fill").foregroundStyle(MeetingStyle.accent).font(.system(size:10)).accessibilityLabel(L10n.tr("已收藏")) }
                            Image(systemName:"chevron.right").font(.system(size:10)).foregroundStyle(MeetingStyle.detail)
                        }.padding(.horizontal,9).padding(.vertical,5).frame(minHeight:46)
                    }.buttonStyle(MeetingQuietButtonStyle()).accessibilityIdentifier("people.row."+person.id)
                }
            }.padding(.horizontal,8).padding(.vertical,6)
        }
    }

    @ViewBuilder private func detail(_ person:LibraryPerson,people:[LibraryPerson],meetings:[UUID:Meeting]) -> some View {
        top(title:"常用参会人",back:{ selected = nil; edit = nil })
        HStack(spacing:10) {
            MeetingAvatar(name:person.name,identity:person.id,size:38)
            VStack(alignment:.leading,spacing:4) {
                Text(verbatim:displayName(person)).font(.system(size:16,weight:.semibold)).lineLimit(2).accessibilityAddTraits(.isHeader)
                Text(person.canManage ? String(format:L10n.tr("%d 场会议"),person.meetingIDs.count) : L10n.tr("历史文字标记"))
                    .font(MeetingStyle.metadata).foregroundStyle(MeetingStyle.detail)
            }
            Spacer()
            if person.canManage {
                Button {
                    do { try store.setLibraryFavorite(person.id,!person.favorite); failure = "" }
                    catch { failure = error.localizedDescription }
                } label: { Image(systemName:person.favorite ? "star.fill" : "star").frame(width:30,height:30) }
                    .buttonStyle(MeetingQuietButtonStyle(selected:person.favorite)).accessibilityIdentifier("people.favorite")
                    .accessibilityLabel(L10n.tr(person.favorite ? "取消收藏" : "收藏")).help(L10n.tr(person.favorite ? "取消收藏" : "收藏"))
                    .disabled(!store.canManageLibrary)
            }
        }.padding(.horizontal,16).padding(.top,15)
        if person.canManage {
            HStack(spacing:5) {
                Button { draft = person.name; failure = ""; edit = .rename } label: {
                    Label(L10n.tr("修改姓名"),systemImage:"pencil").padding(.horizontal,8).frame(height:28)
                }.buttonStyle(MeetingQuietButtonStyle()).accessibilityIdentifier("people.rename")
                Button { target = ""; failure = ""; edit = .merge } label: {
                    Label(L10n.tr("合并参会人"),systemImage:"arrow.triangle.merge").padding(.horizontal,8).frame(height:28)
                }.buttonStyle(MeetingQuietButtonStyle()).accessibilityIdentifier("people.merge").disabled(!people.contains(where:{ $0.id != person.id && $0.canManage }))
                Spacer()
            }.font(.system(size:12)).padding(.horizontal,11).padding(.top,4).disabled(!store.canManageLibrary)
        } else {
            Text(L10n.tr("在相关会议中标记姓名，即可关联到常用参会人。"))
                .font(.system(size:12)).foregroundStyle(MeetingStyle.detail).frame(maxWidth:.infinity,alignment:.leading)
                .padding(.horizontal,16).padding(.top,10)
        }
        feedback()
        VStack(alignment:.leading,spacing:7) {
            Text(L10n.tr("相关会议")).font(MeetingStyle.metadata).foregroundStyle(MeetingStyle.detail)
            Divider()
        }.padding(.horizontal,16).padding(.top,15)
        ScrollView {
            LazyVStack(alignment:.leading,spacing:2) {
                if person.meetingIDs.isEmpty {
                    Text(L10n.tr("尚无关联会议")).font(.system(size:12)).foregroundStyle(MeetingStyle.detail).padding(10)
                }
                ForEach(person.meetingIDs,id:\.self) { id in
                    if let m = meetings[id] {
                        Button {
                            if store.showingTrash { store.showTrash(false) }
                            store.select(id); close()
                        } label: {
                            HStack(spacing:9) {
                                Image(systemName:"text.bubble").foregroundStyle(MeetingStyle.detail)
                                VStack(alignment:.leading,spacing:4) {
                                    Text(m.title).font(.system(size:13,weight:.medium)).lineLimit(2)
                                    Text(m.date,format:.dateTime.year().month().day()).font(MeetingStyle.metadata).foregroundStyle(MeetingStyle.detail)
                                }
                                Spacer()
                                Image(systemName:"arrow.up.right").font(.system(size:10)).foregroundStyle(MeetingStyle.detail)
                            }.frame(minHeight:43).padding(.horizontal,8)
                        }.buttonStyle(MeetingQuietButtonStyle()).accessibilityIdentifier("people.meeting."+id.uuidString).disabled(store.recording || store.ending || store.starting || store.replayingVoices || store.identityBusy)
                    }
                }
            }.padding(.horizontal,8).padding(.vertical,6)
        }
    }

    private func displayName(_ person:LibraryPerson) -> String {
        guard let ids = homonyms[person.name] else { return person.name }
        let others = ids.filter { $0 != person.id }
        guard person.canManage else { return person.name+" · "+L10n.tr("历史文字标记") }
        var length = min(6,person.id.count)
        while length < person.id.count && others.contains(where:{ $0.suffix(length) == person.id.suffix(length) }) { length += 1 }
        return person.name+" · "+person.id.suffix(length)
    }
    private func meetingHint(_ person:LibraryPerson,in lookup:[UUID:Meeting]) -> String {
        let count = String(format:L10n.tr("%d 场会议"),person.meetingIDs.count)
        return person.meetingIDs.first.flatMap { lookup[$0]?.title }.map { count+" · "+$0 } ?? count
    }
    private func top(title:String,back:@escaping ()->Void) -> some View {
        HStack(spacing:6) {
            Button { failure = ""; back() } label: { Image(systemName:"chevron.left").font(.system(size:12,weight:.semibold)).frame(width:29,height:30) }
                .buttonStyle(MeetingQuietButtonStyle()).accessibilityIdentifier("people.back").help(L10n.tr("返回")).accessibilityLabel(L10n.tr("返回"))
            Text(L10n.tr(title)).font(.system(size:14,weight:.semibold))
            Spacer()
        }.padding(.horizontal,10).padding(.vertical,9).background(MeetingStyle.chrome)
    }
    private func editor<Content:View>(title:String,back:@escaping ()->Void,@ViewBuilder fields:()->Content) -> some View {
        VStack(alignment:.leading,spacing:0) {
            top(title:title,back:back)
            VStack(alignment:.leading,spacing:13) { fields(); feedback() }.padding(16)
            Spacer()
        }
    }
    private func nameField() -> some View {
        TextField(L10n.tr("姓名或称呼"),text:$draft).textFieldStyle(.roundedBorder).focused($nameFocused)
            .onAppear { nameFocused = true }
    }
    private func confirm(_ label:String,valid:Bool? = nil,action:@escaping () throws ->Void) -> some View {
        Button(L10n.tr(label)) {
            do { try action(); refresh(); edit = nil; failure = "" }
            catch { failure = error.localizedDescription }
        }.buttonStyle(MeetingPrimaryButtonStyle()).accessibilityIdentifier("people.confirm").keyboardShortcut(.defaultAction)
            .disabled(!store.canManageLibrary || !(valid ?? !draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty))
    }
    @ViewBuilder private func feedback() -> some View {
        if !failure.isEmpty { Text(L10n.tr(failure)).font(.caption).foregroundStyle(MeetingStyle.warning).fixedSize(horizontal:false,vertical:true) }
    }
}
