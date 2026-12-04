import SwiftUI

/// The same field searches saved identities and names an anonymous voice.
struct SpeakerPickerMenu: View {
    @Binding var query: String
    let people: [VoiceProfile]
    let currentID: String
    var meetingNames: Set<String> = []
    var busy = false
    var enabled = true
    var footer = "应用到同一声纹的发言"
    var canUndo = false
    var allowsAdd = true
    var splitOnAdd = false
    let select: (VoiceProfile) -> Void
    let add: (String) -> Void
    var undo: () -> Void = {}
    @InlineFocus<Bool> private var focused
    private var clean: String { query.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var matches: [VoiceProfile] {
        let filtered = people.filter { clean.isEmpty || $0.name.localizedCaseInsensitiveContains(clean) }
        return filtered.filter { meetingNames.contains($0.name) } + filtered.filter { !meetingNames.contains($0.name) }
    }
    private var exact: [VoiceProfile] { people.filter { $0.name == clean } }
    private var canAdd: Bool { allowsAdd && !clean.isEmpty && clean.count <= 60 && exact.isEmpty }

    var body: some View {
        VStack(spacing:4) {
            HStack(spacing:7) {
                Image(systemName:"magnifyingglass").foregroundStyle(MeetingStyle.detail).accessibilityHidden(true)
                TextField(L10n.tr("输入人名"),text:$query).textFieldStyle(.plain).font(.system(size:13))
                    .focused($focused).onSubmit(submit).disabled(busy)
                if busy { ProgressView().controlSize(.small) }
                else if !query.isEmpty {
                    Button { query = ""; focused = true } label: { Image(systemName:"xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(MeetingStyle.detail).accessibilityLabel(L10n.tr("清空姓名"))
                }
            }.padding(.horizontal,9).frame(height:31)
                .background(MeetingStyle.surface,in:RoundedRectangle(cornerRadius:6))
                .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(focused ? MeetingStyle.accent : MeetingStyle.border))
            if !matches.isEmpty {
                ScrollView {
                    LazyVStack(spacing:0) {
                        ForEach(matches) { person in
                            Button { select(person) } label: {
                                HStack(spacing:8) {
                                    MeetingAvatar(name:person.name,identity:person.id,size:23)
                                    Text(person.name).font(.system(size:13,weight:.medium)).lineLimit(2).help(person.name)
                                    Spacer()
                                    if meetingNames.contains(person.name) { Text(L10n.tr("本场")).font(.caption).foregroundStyle(MeetingStyle.detail) }
                                    if person.id == currentID { Image(systemName:"checkmark").foregroundStyle(MeetingStyle.accent) }
                                }
                            }.buttonStyle(SpeakerMenuRow()).accessibilityIdentifier("speaker.choice."+person.id).disabled(!enabled || busy)
                        }
                    }
                }.frame(height:min(190,matches.reduce(CGFloat.zero) { $0 + ($1.name.count > 12 ? 46 : 34) }))
            }
            if canAdd {
                Button { add(clean) } label: {
                    HStack(spacing:8) {
                        Image(systemName:"person.badge.plus").frame(width:23).foregroundStyle(MeetingStyle.detail)
                        Text(splitOnAdd ? String(format:L10n.tr("拆出说话人 %@"), clean) : L10n.tr("添加 \(clean) 为说话人")).font(.system(size:13)).lineLimit(2)
                        Spacer()
                    }
                }.buttonStyle(SpeakerMenuRow()).disabled(!enabled || busy)
            } else if matches.isEmpty {
                Text(L10n.tr(!allowsAdd ? "录音结束后可拆分另一位说话人" : (clean.count > 60 ? "姓名最多 60 个字" : "搜索或添加新的说话人")))
                    .font(.system(size:12)).foregroundStyle(MeetingStyle.detail).frame(maxWidth:.infinity,minHeight:42)
            }
            Divider()
            VStack(alignment:.leading,spacing:5) {
                Text(L10n.tr(busy ? "正在应用姓名…" : footer)).font(.system(size:11)).foregroundStyle(MeetingStyle.detail)
                    .fixedSize(horizontal:false,vertical:true)
                if canUndo { Button(L10n.tr("撤销上次修改"),action:undo).font(.caption).buttonStyle(.borderless).disabled(busy || !enabled) }
            }.padding(.top,3).frame(maxWidth:.infinity,alignment:.leading)
        }.padding(11).frame(width:252).background(MeetingStyle.chrome).tint(MeetingStyle.accent)
            .onAppear { focused = true }
    }

    private func submit() {
        guard enabled, !busy else { return }
        if exact.count == 1, let person = exact.first { select(person) }
        else if canAdd { add(clean) }
    }
}

private struct SpeakerMenuRow: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Row(label:configuration.label,pressed:configuration.isPressed)
    }
    private struct Row: View {
        let label: ButtonStyleConfiguration.Label
        let pressed: Bool
        @InlineState private var hover = false
        var body: some View {
            label.padding(.horizontal,5).frame(minHeight:34)
                .foregroundStyle(MeetingStyle.ink)
                .background(hover || pressed ? MeetingStyle.selected : Color.clear,in:RoundedRectangle(cornerRadius:5))
                .contentShape(Rectangle()).onHover { hover = $0 }
        }
    }
}
