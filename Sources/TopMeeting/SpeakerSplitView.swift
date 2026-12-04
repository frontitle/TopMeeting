import SwiftUI

struct SpeakerSplitView: View {
    @EnvironmentObject private var store: MeetingStore
    @Environment(\.dismiss) private var dismiss
    let meeting: Meeting
    let speaker: VoiceProfile
    let spans: [SpeakerSpan]
    let targets: [VoiceProfile]
    @ViewState private var target = ""
    @ViewState private var name = ""
    @ViewState private var first: SpeakerSpan?
    @ViewState private var second: SpeakerSpan?
    @ViewState private var previewSnapshot: Meeting?
    @ViewState private var rows: [SpeakerComparisonRow]?
    @ViewState private var chosen = Set<SpeakerSpan>()
    @ViewState private var error = ""
    @ViewState private var work: Task<Void,Never>?

    init(meeting: Meeting, speaker: VoiceProfile, targets: [VoiceProfile], near time: Double? = nil, newName: String = "") {
        _name = ViewState(initialValue:newName)
        self.meeting = meeting; self.speaker = speaker
        self.targets = targets.filter { $0.id != speaker.id && !$0.id.hasPrefix("manual:") }
        let spans = meeting.soloSpans(for:speaker.id)
        self.spans = spans
        if let time {
            let nearby = spans.filter { $0.end > time && $0.start <= time + 3 }
            _second = ViewState(initialValue:nearby.first(where:{ $0.end - $0.start >= 1.5 }) ?? nearby.first)
        }
    }
    private var destination: VoiceProfile? { targets.first { $0.id == target } }
    private var targetName: String {
        if let destination { return destination.name }
        let clean = name.trimmingCharacters(in:.whitespacesAndNewlines)
        if !clean.isEmpty { return clean }
        let base = L10n.tr("新说话人")
        let used = Set(targets.map(\.name) + [speaker.name])
        var candidate = base, index = 1
        while used.contains(candidate) { index += 1; candidate = base + " " + String(index) }
        return candidate
    }
    private var secondChoices: [SpeakerSpan] {
        let extra = destination.map { meeting.soloSpans(for:$0.id) } ?? []
        return (spans + extra).sorted { $0.start < $1.start }
    }
    private func sampleLabel(_ span: SpeakerSpan) -> String {
        let text = meeting.lines.lazy.compactMap { line -> String? in
            guard let words = line.words, let a = words.first, let b = words.last, a.start < span.end, b.end > span.start else { return nil }
            return words.filter { $0.start < span.end && $0.end > span.start }.map(\.text).joined()
        }.joined()
        func time(_ seconds: Double) -> String {
            let tenths = Int((seconds * 10).rounded())
            return String(format:"%02d:%02d.%d",tenths / 600,tenths / 10 % 60,tenths % 10)
        }
        return String(format:"%@–%@  %@", time(span.start), time(span.end), String(text.prefix(24)))
    }
    private func play(_ span: SpeakerSpan) {
        store.playRecording(meeting,from:span.start,until:span.end)
    }
    private func anchor(_ title: String, selection: Binding<SpeakerSpan?>, choices: [SpeakerSpan], allowsShort: Bool = false) -> some View {
        HStack {
            Picker(L10n.tr(title),selection:selection) {
                Text(L10n.tr("选择清晰的单人发言")).tag(Optional<SpeakerSpan>.none)
                ForEach(choices.filter { allowsShort || $0.end - $0.start >= 1.5 }) { span in
                    Text(verbatim:(allowsShort && destination != nil ? (spans.contains(span) ? speaker.name : targetName) + " · " : "") + sampleLabel(span)).tag(Optional(span))
                }
            }
            Button(L10n.tr("试听")) { if let span = selection.wrappedValue { play(span) } }
                .disabled(selection.wrappedValue == nil)
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Text(L10n.tr("拆分说话人")).font(.title2.bold())
            Text(L10n.tr("选中错标片段可单独改标。各选一段两人的清晰发言，可批量对比。")).foregroundStyle(.secondary)
            Group {
                Picker(L10n.tr("另一位说话人"),selection:$target) {
                    Text(L10n.tr("新建本场说话人")).tag("")
                    ForEach(targets) { person in Text(verbatim:person.name).tag(person.id) }
                }.onChange(of:target) { _,_ in second = nil }
                if destination == nil {
                    TextField(L10n.tr("新说话人的称呼（选填）"),text:$name).textFieldStyle(.roundedBorder)
                }
                anchor("原说话人参照",selection:$first,choices:spans)
                anchor("另一人参照",selection:$second,choices:secondChoices,allowsShort:true)
            }.disabled(work != nil || rows != nil)
            if spans.allSatisfy({ $0.end - $0.start < 1.5 }) {
                Text(L10n.tr("这个人名下还没有足够长的单人片段作参照。")).font(.caption).foregroundStyle(.secondary)
            }
            if let rows {
                Text(String(format:L10n.tr("建议拆出 %d 段 · 待听 %d 段 · 建议保留 %d 段"),
                            rows.filter { $0.decision == "second" }.count,rows.filter { $0.decision == "review" }.count,
                            rows.filter { $0.decision == "first" }.count)).font(.headline)
                Text(L10n.tr("勾选要改给另一人的片段。两列分数分别是与原说话人和另一人的相似度。")).font(.callout)
                ScrollView {
                    LazyVStack(alignment:.leading,spacing:8) {
                        ForEach(rows,id:\.span) { row in
                            HStack {
                                Toggle(isOn:Binding(get:{chosen.contains(row.span)},set:{ checked in
                                    if checked { chosen.insert(row.span) } else { chosen.remove(row.span) }
                                })) { Text(verbatim:sampleLabel(row.span)).lineLimit(1) }
                                .toggleStyle(.checkbox).disabled(row.span == first)
                                Spacer()
                                Text(verbatim:[row.first,row.second].map { $0.map { String(format:"%.2f",$0) } ?? "—" }.joined(separator:" / ")).monospacedDigit()
                                Text(L10n.tr(row.decision == "review" ? "待听" : (row.decision == "second" ? "建议拆出" : "建议保留"))).font(.caption)
                                Button { play(row.span) } label: { Image(systemName:"play.circle") }
                                    .accessibilityLabel(L10n.tr("试听"))
                            }
                        }
                    }
                }.frame(minHeight:150,maxHeight:285)
            }
            if !error.isEmpty { Text(L10n.tr(error)).font(.caption).foregroundStyle(.red) }
            HStack {
                Button(L10n.tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if work != nil { ProgressView().controlSize(.small); Text(L10n.tr("正在对比声纹…")) }
                else if rows != nil {
                    Button(L10n.tr("重新选参照")) { rows = nil; previewSnapshot = nil; chosen.removeAll(); error = "" }
                    Button(String(format:L10n.tr("改标 %d 段"),chosen.count)) { commit(chosen.sorted { $0.start < $1.start }) }
                        .buttonStyle(.borderedProminent).disabled(chosen.isEmpty)
                } else {
                    if let second, spans.contains(second) {
                        Button(L10n.tr("仅改这一段")) { commit([second]) }
                            .disabled(first == second || targetName.count > 60)
                    }
                    Button(L10n.tr("对比声纹"),action:compare).buttonStyle(.borderedProminent)
                        .disabled(first == nil || (second.map { $0.end - $0.start < 1.5 } ?? true) || first == second || targetName.count > 60)
                }
            }
        }.padding(22).frame(width:660).background(MeetingStyle.surface).tint(MeetingStyle.accent)
        .onDisappear { work?.cancel(); store.stopPlayback() }
    }
    private func compare() {
        guard let first, let second, let resources = store.reviewResources else { return }
        let snapshot = meeting, candidates = spans
        guard candidates.contains(first), secondChoices.contains(second) else { error = "发言归属已变更，请重新对比。"; return }
        error = ""
        work = Task { @MainActor in
            defer { work = nil }
            do {
                let result = try await SpeakerComparison.run(resources:resources,paths:snapshot.recordingPaths,anchors:[first,second],spans:candidates)
                try Task.checkCancellation()
                previewSnapshot = snapshot
                let priority = ["second":0,"review":1,"first":2]
                rows = result.sorted { left,right in
                    let a = priority[left.decision] ?? 1, b = priority[right.decision] ?? 1
                    return a == b ? left.span.start < right.span.start : a < b
                }
                chosen = Set(result.filter { $0.decision == "second" }.map(\.span))
            } catch is CancellationError { }
            catch { self.error = error.localizedDescription }
        }
    }
    private func commit(_ assignments: [SpeakerSpan]) {
        let edit = SpeakerSplitEdit(source:speaker.id,target:destination?.id ?? "split:"+UUID().uuidString,
                                    name:targetName,spans:assignments)
        do { try store.applySpeakerSplit(snapshot:previewSnapshot ?? meeting,edit:edit); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}
