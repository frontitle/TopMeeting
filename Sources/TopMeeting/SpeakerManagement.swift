import SwiftUI

struct SpeakerPeopleView: View {
    @EnvironmentObject var store: MeetingStore
    @Environment(\.dismiss) private var dismiss
    @ViewState private var splitSpeaker: VoiceProfile?
    @ViewState<VoiceProfile?> private var selected: VoiceProfile? = nil
    var body: some View {
        VStack(alignment:.leading,spacing:20) {
            HStack {
                Text(L10n.tr("会议说话人")).font(.title2.weight(.semibold))
                Spacer()
                Button(L10n.tr("完成")) { dismiss() }.buttonStyle(MeetingSecondaryButtonStyle())
            }
            if !store.voiceStatus.isEmpty {
                Label(L10n.tr(store.voiceStatus),systemImage:"waveform").font(.caption).foregroundStyle(MeetingStyle.detail)
            }
            if store.canEditCurrentMeeting {
                Text(L10n.tr("点击姓名即可标记。如果同一个人被识别了两次，可以在这里合并。")).font(.system(size:13)).foregroundStyle(.secondary).lineSpacing(5)
            }
            HStack {
                if store.replayingVoices { ProgressView().controlSize(.small); Text(L10n.tr("正在回放分析已有录音…")).font(.caption) }
                else if store.canEditCurrentMeeting, store.current?.audioPath != nil { Button(L10n.tr("分析现有录音"),action:store.analyzeRecordedVoices).disabled(!store.voiceReady || store.recording || store.starting || store.identityBusy) }
                Spacer()
            }
            ScrollView {
                VStack(spacing:12) {
                    if store.meetingSpeakers.isEmpty { ContentUnavailableView(L10n.tr("等待会议中的声音"),systemImage:"person.wave.2",description:Text(L10n.tr("正常发言约几秒后，匿名说话人会自动出现在这里。"))) }
                    ForEach(store.meetingSpeakers) { speaker in
                        HStack(spacing:12) {
                            MeetingAvatar(name:speaker.name,identity:speaker.id,size:35)
                            VStack(alignment:.leading,spacing:4) {
                                if store.canEditCurrentMeeting, (speaker.id.hasPrefix("manual:") || speaker.id.hasPrefix("split:")) { SpeakerDropdown(speaker:speaker) }
                                else { Text(speaker.name).fontWeight(.semibold) }
                                Text(L10n.tr(speaker.id.hasPrefix("manual:") ? "文字标记 · 尚未关联声音" : String(format:"本场单人发言约 %.1f 秒",speaker.seconds)))
                                    .font(.caption).foregroundStyle(MeetingStyle.detail)
                            }
                            Spacer()
                            if !speaker.id.hasPrefix("manual:") {
                                Button(L10n.tr("试听")) { store.auditionSpeaker(speaker.id) }.disabled(store.recording)
                                if store.canEditCurrentMeeting {
                                    if store.canSplitSpeaker {
                                        Button(L10n.tr("拆分说话人")) { splitSpeaker = speaker }
                                    }
                                    if !speaker.id.hasPrefix("split:") {
                                    Button(L10n.tr("标记 / 合并")) { selected = speaker }.disabled(!store.voiceReady || store.identityBusy)
                                    }
                                }
                            }
                        }.padding(.vertical,10).overlay(alignment:.bottom) { Divider().padding(.leading,47) }
                    }
                }
            }
            if store.current?.lines.contains(where:{$0.words == nil}) == true {
                Text(L10n.tr("部分旧实录缺少词级时间戳：可分析录音、试听并标记人员，旧句子不会被强行归属。")).font(.caption).foregroundStyle(.secondary)
            }
            if let m = store.current, store.canSplitSpeaker, m.speakerSplits?.isEmpty == false {
                Button(L10n.tr("撤销上次拆分")) { store.undoLastSpeakerSplit(in:m.id) }
            }
            if store.canEditCurrentMeeting && store.current?.canUndoIdentity == true { Button(L10n.tr("撤销上次标记或合并"),action:store.undoSpeakerIdentity).disabled(store.identityBusy) }
            if !store.identityMessage.isEmpty { Text(store.identityMessage).font(.caption).foregroundStyle(.secondary) }
            Label(L10n.tr("仅在本机保存声纹与修订历史；低置信度保持匿名。"),systemImage:"lock.shield").font(.caption).foregroundStyle(.secondary)
        }.padding(24).frame(width:660,height:590).background(MeetingStyle.surface).tint(MeetingStyle.accent)
        .sheet(item:$splitSpeaker) { source in
            if let meeting = store.current {
                SpeakerSplitView(meeting:meeting,speaker:source,targets:store.splitDestinations).environmentObject(store)
            }
        }
        .sheet(item:$selected) { SpeakerIdentityEditor(speaker:$0).environmentObject(store) }
    }
}
struct SpeakerIdentityEditor: View {
    @EnvironmentObject var store: MeetingStore
    @Environment(\.dismiss) private var dismiss
    let speaker: VoiceProfile
    @ViewState<String> private var name = ""
    @ViewState<String> private var target = ""
    @ViewState<Bool> private var submitted = false
    private var targets: [VoiceProfile] {
        var values = store.discoveredSpeakers.filter { $0.id != speaker.id && !$0.id.hasPrefix("split:") }
        for profile in store.voiceProfiles where profile.id != speaker.id && !values.contains(where:{$0.id == profile.id}) { values.append(profile) }
        return values
    }
    var body: some View {
        VStack(alignment:.leading,spacing:18) {
            Text(L10n.tr("标记或合并说话人")).font(.title2.weight(.semibold))
            Text(L10n.tr("当前：\(speaker.name)")).foregroundStyle(.secondary)
            Picker(L10n.tr("身份操作"),selection:$target) {
                Text(L10n.tr("填写姓名，建立或更新声纹")).tag("")
                ForEach(targets) { person in Text(L10n.tr("与 \(person.name) 合并")).tag(person.id) }
            }.disabled(store.identityBusy)
            if target.isEmpty { TextField(L10n.tr("姓名或称呼"),text:$name).textFieldStyle(.roundedBorder).disabled(store.identityBusy) }
            Text(L10n.tr("使用会议中已经采集的可靠单人样本学习，不需要重新录音。手工合并会保留不同收音条件下的样本；明显异常的样本会隔离，不会污染已有声纹。")).font(.system(size:13)).foregroundStyle(.secondary).lineSpacing(5)
            if store.identityBusy { ProgressView().controlSize(.small) }
            if submitted { Text(store.identityMessage).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Button(L10n.tr("完成")) { dismiss() }.disabled(store.identityBusy)
                Spacer()
                Button(L10n.tr(target.isEmpty ? "保存姓名并学习" : "确认同一人并合并")) {
                    submitted = true; store.markSpeaker(source:speaker.id,name:name,target:target.isEmpty ? nil : target)
                }.buttonStyle(.borderedProminent).disabled(!store.canEditCurrentMeeting || store.identityBusy || (target.isEmpty && name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty))
            }
        }.padding(24).frame(width:580).background(MeetingStyle.surface).tint(MeetingStyle.accent)
        .onAppear { name = store.voiceProfiles.first(where:{$0.id == speaker.id})?.name ?? "" }
        .interactiveDismissDisabled(store.identityBusy)
    }
}
