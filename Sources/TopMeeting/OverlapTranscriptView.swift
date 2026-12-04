import SwiftUI

struct OverlapReviewControl: View {
    @EnvironmentObject private var store: MeetingStore
    let meeting: Meeting
    var body: some View {
        if #available(macOS 26, *), !meeting.recordingPaths.isEmpty,
           meeting.deletedAt == nil, !store.recording && !store.starting && !store.ending {
            if store.reviewingOverlaps.contains(meeting.id) {
                ProgressView().controlSize(.small).help(L10n.tr("正在本机分辨同时发言"))
            } else if meeting.recordingPaths.contains(where:{ !(meeting.reviewedRecordings ?? []).contains($0) }) {
                Button { store.reviewOverlap(in:meeting.id) } label: {
                    Label(L10n.tr("复核抢话"),systemImage:"waveform.badge.magnifyingglass")
                }.buttonStyle(.borderless).help(L10n.tr("在本机分离两路声音并转写"))
            } else if (meeting.overlapPassages ?? []).isEmpty {
                Image(systemName:"checkmark.circle").foregroundStyle(.tertiary)
                    .help(L10n.tr("未发现可分辨的同时发言")).accessibilityLabel(L10n.tr("未发现可分辨的同时发言"))
            }
        }
    }
}

private enum TrackField: Hashable, Identifiable {
    case name(Int), text(Int)
    var id: Self { self }
}

struct SeparatedTranscriptRow: View {
    @EnvironmentObject private var store: MeetingStore
    let meeting: Meeting
    let row: SeparatedSpeech
    let onInteraction: () -> Void
    @ViewState private var editing: TrackField?
    @ViewState private var marking = false

    var body: some View {
        let track = row.track
        let name = meeting.trackName(track) ?? L10n.tr(row.index == 0 ? "声音 A · 身份待确认" : "声音 B · 身份待确认")
        HStack(alignment:.top,spacing:11) {
            Group {
                if let clip = track.clip {
                    Button { store.playOverlapClip(clip) } label: {
                        HStack(spacing:3) {
                            Image(systemName:store.playingLine == clip ? "stop.fill" : "play.fill").font(.system(size:8))
                            Text(clock(row.time))
                        }
                    }.buttonStyle(.plain).foregroundStyle(MeetingStyle.accent)
                        .disabled(store.recording || store.starting || store.ending)
                        .accessibilityLabel(L10n.tr("回听这一路声音") + " " + clock(row.time))
                } else { Text(clock(row.time)) }
            }.font(.system(size:11,weight:.medium)).monospacedDigit().foregroundStyle(MeetingStyle.detail)
                .frame(minWidth:48,alignment:.leading).frame(height:27)
            MeetingAvatar(name:name,identity:track.speakerID ?? row.id)
            VStack(alignment:.leading,spacing:4) {
                HStack(spacing:6) {
                    Button { onInteraction(); editing = .name(row.index) } label: {
                        HStack(spacing:4) { Text(verbatim:name); Image(systemName:"chevron.down").font(.caption2) }
                    }.buttonStyle(.plain).font(MeetingStyle.metadata).disabled(meeting.deletedAt != nil)
                    Label(L10n.tr(track.verified == true ? "已校对" : "分轨草稿"),systemImage:"waveform")
                        .font(.caption2).foregroundStyle(MeetingStyle.detail)
                    Spacer()
                    Button { onInteraction(); editing = .text(row.index) } label: { Image(systemName:"pencil").frame(width:22,height:22) }
                        .buttonStyle(.plain).foregroundStyle(MeetingStyle.detail).disabled(meeting.deletedAt != nil)
                        .accessibilityLabel(L10n.tr("校对分轨实录"))
                }
                SelectableTranscript(text:track.text,editable:meeting.deletedAt == nil,onInteraction:onInteraction) { selection,replacement,remember in
                    try store.correctOverlapWord(row,in:meeting.id,expected:track.text,range:selection,replacement:replacement,remember:remember)
                }
            }
        }.padding(.vertical,13).frame(maxWidth:.infinity,alignment:.leading)
            .contextMenu {
                Button(L10n.tr("校对分轨实录")) { onInteraction(); editing = .text(row.index) }.disabled(meeting.deletedAt != nil)
                Button(L10n.tr("标记两人同时发言")) { onInteraction(); marking = true }.disabled(meeting.deletedAt != nil)
            }
            .sheet(item:$editing) { field in TrackCorrection(meeting:meeting,passage:row.passage,initialField:field).environmentObject(store) }
            .sheet(isPresented:$marking) {
                OverlapPairEditor(meeting:meeting,bounds:row.passage.start...row.passage.end,passage:row.passage).environmentObject(store)
            }
    }
}

struct OverlapTranscriptView: View {
    @EnvironmentObject private var store: MeetingStore
    let meeting: Meeting
    let passages: [OverlapPassage]
    var onInteraction: () -> Void = {}
    @ViewState private var editing: OverlapPassage?
    @ViewState private var marking: OverlapPassage?
    @ViewState private var opened = Set<UUID>()
    var body: some View {
        ForEach(passages) { passage in
            VStack(alignment:.leading,spacing:8) {
                HStack(spacing:10) {
                        Text(clock(passage.start)).font(MeetingStyle.metadata).monospacedDigit()
                            .frame(minWidth:48,alignment:.leading)
                        Image(systemName:"waveform").font(.system(size:12,weight:.medium)).foregroundStyle(MeetingStyle.detail)
                            .frame(width:28,height:28).background(MeetingStyle.chrome,in:Circle()).accessibilityHidden(true)
                    let names = meeting.overlapParticipantNames(passage)
                    if !names.isEmpty {
                        Text(verbatim:names.joined(separator:" + ") + " · " + L10n.tr("同时发言"))
                            .font(.system(size:12,weight:.semibold))
                    } else if passage.tracks.contains(where:{ !passage.includesInTranscript($0) }) {
                        Button {
                            onInteraction()
                            if opened.contains(passage.id) { opened.remove(passage.id) } else { opened.insert(passage.id) }
                        } label: {
                            HStack(spacing:6) {
                                Text(L10n.tr("疑似同时发言"))
                                Image(systemName:opened.contains(passage.id) ? "chevron.down" : "chevron.right").font(.caption2)
                            }
                        }.buttonStyle(.plain).font(.system(size:12,weight:.semibold)).foregroundStyle(MeetingStyle.ink)
                            .accessibilityValue(L10n.tr(opened.contains(passage.id) ? "已展开" : "已折叠"))
                    } else {
                        Label(L10n.tr(passage.tracks.allSatisfy { $0.verified == true } ? "已校对" : "分轨草稿"),systemImage:"waveform").font(.caption.weight(.semibold))
                    }
                    Text(passage.displayRange).font(.caption.monospacedDigit())
                    Spacer()
                    Button { onInteraction(); marking = passage } label: { Image(systemName:"person.2").frame(width:26,height:25) }
                        .buttonStyle(.plain).help(L10n.tr("标记两人同时发言")).accessibilityLabel(L10n.tr("标记两人同时发言"))
                        .disabled(meeting.deletedAt != nil)
                    if !passage.tracks.isEmpty {
                    Button { onInteraction(); editing = passage } label: { Image(systemName:"pencil").frame(width:26,height:25) }
                        .buttonStyle(.plain).help(L10n.tr("校对分轨实录")).accessibilityLabel(L10n.tr("校对分轨实录"))
                        .disabled(meeting.deletedAt != nil)
                    }
                }.foregroundStyle(.secondary)
                if opened.contains(passage.id) || passage.participants != nil {
                    ForEach(passage.tracks.indices.filter { !passage.includesInTranscript(passage.tracks[$0]) },id:\.self) { index in
                    let track = passage.tracks[index]
                    HStack(alignment:.firstTextBaseline,spacing:9) {
                        if let clip = track.clip {
                            Button { store.playOverlapClip(clip) } label: {
                                Image(systemName:store.playingLine == clip ? "stop.circle" : "play.circle")
                            }.buttonStyle(.borderless).accessibilityLabel(L10n.tr("回听这一路声音"))
                            .disabled(store.recording || store.starting || store.ending)
                        }
                        VStack(alignment:.leading,spacing:3) {
                            Text(verbatim:meeting.trackName(track) ?? L10n.tr(index == 0 ? "声音 A · 身份待确认" : "声音 B · 身份待确认"))
                                .font(.caption.weight(.semibold))
                            Text(verbatim:track.text.isEmpty ? L10n.tr("文字待听校") : track.text)
                                .textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)
                        }
                    }
                }
                }
            }.padding(.vertical,12)
        }.sheet(item:$editing) { passage in
            TrackCorrection(meeting:meeting,passage:passage).environmentObject(store)
        }.sheet(item:$marking) { passage in
            OverlapPairEditor(meeting:meeting,bounds:passage.start...passage.end,passage:passage).environmentObject(store)
        }
    }
}

private struct TrackCorrection: View {
    @EnvironmentObject private var store: MeetingStore
    @Environment(\.dismiss) private var dismiss
    let meeting: Meeting
    @ViewState var passage: OverlapPassage
    var initialField: TrackField?
    @FocusState private var focusedField: TrackField?
    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(L10n.tr("校对分轨实录")).font(.title2.bold())
            ForEach(passage.tracks.indices,id:\.self) { index in
                let track = passage.tracks[index]
                let name = L10n.tr(index == 0 ? "声音 A" : "声音 B")
                HStack {
                    Text(name).font(.headline)
                    if let clip = track.clip {
                        Button { store.playOverlapClip(clip) } label: { Image(systemName:"speaker.wave.2") }
                            .accessibilityLabel(L10n.tr("回听这一路声音"))
                    }
                    Spacer()
                    Menu(meeting.trackName(track) ?? L10n.tr("选择说话人")) {
                        Button(L10n.tr("身份待确认")) {
                            passage.tracks[index].context = nil; passage.tracks[index].speakerID = nil; passage.tracks[index].label = nil
                        }
                        ForEach(store.peopleForOverlap(in:meeting)) { person in
                            Button(person.name) {
                                passage.tracks[index].speakerID = person.id; passage.tracks[index].label = person.name
                            }
                        }
                    }.fixedSize().accessibilityLabel(name + " · " + L10n.tr("选择说话人"))
                }
                TextField(L10n.tr("输入人名"),text:Binding(get:{passage.tracks[index].label ?? ""},set:{
                    passage.tracks[index].context = nil; passage.tracks[index].speakerID = nil; passage.tracks[index].label = $0.isEmpty ? nil : $0
                })).focused($focusedField,equals:.name(index)).accessibilityLabel(name + " · " + L10n.tr("输入人名"))
                TextField(L10n.tr("文字待听校"),text:Binding(get:{passage.tracks[index].text},set:{
                    passage.tracks[index].text = $0
                    passage.tracks[index].verified = false
                }),axis:.vertical).lineLimit(2...6).focused($focusedField,equals:.text(index))
                    .accessibilityLabel(name + " · " + L10n.tr("发言内容"))
                Toggle(L10n.tr("已核对这一路文字"),isOn:Binding(get:{ passage.tracks[index].verified == true },set:{ passage.tracks[index].verified = $0 }))
                    .disabled(track.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                Divider()
            }
            HStack {
                Button(role:.destructive) {
                    store.discardOverlap(passage.id,in:meeting.id)
                    dismiss()
                } label: {
                    Label(L10n.tr("移除此分轨"),systemImage:"trash")
                        .font(.system(size:12,weight:.medium)).foregroundStyle(.red)
                        .padding(.horizontal,6).frame(minHeight:32).contentShape(Rectangle())
                }.buttonStyle(.plain).help(L10n.tr("保留原始实录与录音"))
                Spacer()
                Button(L10n.tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("保存")) { if store.correctOverlap(passage,in:meeting.id) { dismiss() } }.keyboardShortcut(.defaultAction)
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width:460)
            .task { if let initialField { await Task.yield(); focusedField = initialField } }
            .background(MeetingStyle.surface).tint(MeetingStyle.accent)
    }
}
