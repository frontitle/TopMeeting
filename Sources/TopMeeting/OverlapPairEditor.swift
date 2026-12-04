import SwiftUI

struct OverlapPairEditor: View {
    @EnvironmentObject private var store: MeetingStore
    @Environment(\.dismiss) private var dismiss
    let meeting: Meeting
    let bounds: ClosedRange<Double>
    var lineID: UUID?
    var passage: OverlapPassage?
    @ViewState private var names = ["",""]
    @ViewState private var chosenIDs: [String?] = [nil,nil]
    @ViewState private var from = ""
    @ViewState private var until = ""
    @ViewState private var error = ""
    @ViewState private var playbackID = UUID()

    private var interval: ClosedRange<Double>? {
        if passage != nil { return bounds }
        guard let a = Double(from.replacingOccurrences(of:",",with:".")),
              let b = Double(until.replacingOccurrences(of:",",with:".")),
              a.isFinite, b.isFinite, a >= 0, b > a, b <= bounds.upperBound-bounds.lowerBound else { return nil }
        return (bounds.lowerBound+a)...min(bounds.upperBound,bounds.lowerBound+b)
    }

    private var people: [VoiceProfile] { store.peopleForOverlap(in:meeting) }
    private var pair: [OverlapParticipant]? {
        var result: [OverlapParticipant] = []
        for index in names.indices {
            let name = names[index].trimmingCharacters(in:.whitespacesAndNewlines)
            guard !["","未标记","未知说话人"].contains(name), name.count <= 60 else { return nil }
            let matches = people.filter { $0.name == name }
            guard chosenIDs[index] != nil || matches.count <= 1 else { return nil }
            let id = chosenIDs[index] ?? matches.first?.id ?? "name:" + name
            result.append(OverlapParticipant(id:meeting.resolvedSpeaker(id),name:name))
        }
        return result[0].id != result[1].id ? result : nil
    }

    var body: some View {
        VStack(alignment:.leading,spacing:14) {
            Text(L10n.tr("标记两人同时发言")).font(.title2.bold())
            HStack {
                Text(OverlapPassage.timeLabel(bounds.lowerBound) + "–" + OverlapPassage.timeLabel(bounds.upperBound)).monospacedDigit()
                Spacer()
                if !meeting.recordingPaths.isEmpty {
                    Button {
                        store.playOverlapMix(in:meeting.id,range:interval ?? bounds,playbackID:playbackID)
                    } label: {
                        Label(L10n.tr("回听原始录音"),systemImage:store.playingLine == playbackID ? "stop.circle" : "play.circle")
                    }.disabled(store.recording || store.starting || store.ending)
                }
            }
            if passage == nil {
                Text(L10n.tr("填写抢话相对本段开头的起止秒数。")).font(.caption).foregroundStyle(.secondary)
                HStack {
                    TextField(L10n.tr("开始（秒）"),text:$from)
                    TextField(L10n.tr("结束（秒）"),text:$until)
                }
            }
            ForEach(0..<2,id:\.self) { index in
                HStack {
                    TextField(L10n.tr(index == 0 ? "第一位说话人" : "第二位说话人"),text:Binding(get:{ names[index] },set:{
                        names[index] = $0; chosenIDs[index] = nil
                    }))
                    Menu(L10n.tr("选择说话人")) {
                        ForEach(people) { person in
                            Button(person.name) { names[index] = person.name; chosenIDs[index] = person.id }
                        }
                    }.fixedSize().disabled(people.isEmpty)
                }
            }
            if !error.isEmpty { Text(L10n.tr(error)).font(.caption).foregroundStyle(.red) }
            HStack {
                if let passage, passage.participants != nil {
                    Button(L10n.tr("移除双人标记"),role:.destructive) {
                        do { try store.removeOverlapPair(passage.id,in:meeting.id); dismiss() }
                        catch { self.error = error.localizedDescription }
                    }
                }
                Spacer()
                Button(L10n.tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L10n.tr("确认同时发言")) {
                    guard let pair, let interval else { return }
                    do {
                        try store.confirmOverlapPair(pair,start:interval.lowerBound,end:interval.upperBound,in:meeting.id,
                                                     passageID:passage?.id,lineID:lineID)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction).disabled(pair == nil || interval == nil)
            }
        }.textFieldStyle(.roundedBorder).padding(22).frame(width:450)
            .onAppear {
                if let passage, let known = passage.participants, known.count == 2 {
                    names = meeting.overlapParticipantNames(passage)
                    chosenIDs = known.map(\.id)
                } else if let passage, passage.tracks.count == 2 {
                    for index in passage.tracks.indices {
                        let track = passage.tracks[index]
                        if let id = track.speakerID, id != "unknown", let name = meeting.trackName(track) {
                            names[index] = name
                            chosenIDs[index] = id
                        }
                    }
                }
            }
            .onDisappear { if store.playingLine == playbackID { store.stopPlayback() } }
    }
}
