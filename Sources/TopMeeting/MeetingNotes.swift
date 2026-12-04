import SwiftUI

enum AgentNotesStatus: Equatable {
    case unconfigured, unverified, connecting, writing, offline, failed, ready

    init(configured:Bool,checking:Bool,checked:Bool,connectionFailed:Bool,busy:Bool,streaming:Bool,summaryState:String?) {
        if busy { self = streaming ? .writing : .connecting }
        else if checking { self = .connecting }
        else if !configured { self = .unconfigured }
        else if connectionFailed { self = .offline }
        else if summaryState == "retry" { self = .failed }
        else if !checked { self = .unverified }
        else { self = .ready }
    }
    var label: String {
        switch self {
        case .unconfigured: "未连接模型"
        case .unverified: "连接未验证"
        case .connecting: "连接中"
        case .writing: "生成中"
        case .offline: "连接失败"
        case .failed: "生成失败"
        case .ready: "已就绪"
        }
    }
    var symbol: String {
        switch self {
        case .unconfigured, .unverified: "sparkle.magnifyingglass"
        case .connecting: "antenna.radiowaves.left.and.right"
        case .writing: "text.cursor"
        case .offline: "wifi.exclamationmark"
        case .failed: "exclamationmark.circle"
        case .ready: "sparkles"
        }
    }
    var working: Bool { self == .connecting || self == .writing }
    var tint: Color {
        switch self {
        case .failed,.offline: MeetingStyle.warning
        case .unconfigured,.unverified: MeetingStyle.detail
        default: MeetingStyle.accent
        }
    }
}

private extension MeetingStore {
    var notesStatus: AgentNotesStatus {
        AgentNotesStatus(configured:!base.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && !token.isEmpty,
                         checking:checking,checked:connectionChecked,connectionFailed:connectionFailed,
                         busy:busy,streaming:!streaming.isEmpty,summaryState:current?.summaryState)
    }
}

struct MeetingNotesTools: View {
    @EnvironmentObject private var store: MeetingStore
    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let m: Meeting
    var body: some View {
        let status = store.notesStatus
        HStack(spacing:5) {
            if status != .ready {
                HStack(spacing:5) {
                    Image(systemName:status.symbol).font(.system(size:11,weight:.medium))
                        .symbolEffect(.pulse,options:.repeating,isActive:status.working && !reduceMotion)
                    Text(L10n.tr(status.label)).font(MeetingStyle.metadata).lineLimit(1)
                }.padding(.horizontal,7).frame(minHeight:23)
                    .background(status.tint.opacity(0.07),in:Capsule()).accessibilityElement(children:.combine)
            }
            if m.deletedAt == nil && !status.working {
                Button { performAction(for:status) } label: {
                    Image(systemName:buttonSymbol(status)).font(.system(size:12,weight:.medium)).frame(width:27,height:28)
                }.buttonStyle(MeetingQuietButtonStyle()).accessibilityLabel(L10n.tr(actionLabel(status)))
                    .help(L10n.tr(actionLabel(status))).disabled(!canAct(for:status))
                    .accessibilityIdentifier("notes.action")
            }
        }.foregroundStyle(status.tint)
    }
    private func actionLabel(_ status:AgentNotesStatus) -> String {
        switch status {
        case .unconfigured: "设置模型"
        case .unverified,.offline: shouldGenerateFirstNotes(status) ? "生成纪要" : "测试连接"
        case .failed: "重试"
        default: store.recording ? "更新纪要" : "生成完整总结"
        }
    }
    private func buttonSymbol(_ status:AgentNotesStatus) -> String {
        switch status {
        case .unconfigured: "slider.horizontal.3"
        case .unverified,.offline: "bolt.horizontal"
        default: "arrow.clockwise"
        }
    }
    private func canAct(for status:AgentNotesStatus) -> Bool {
        status == .unconfigured || status == .unverified || status == .offline || m.hasShareableTranscript
    }
    private func shouldGenerateFirstNotes(_ status:AgentNotesStatus) -> Bool {
        status == .unverified && m.notes.isEmpty && m.hasShareableTranscript
    }
    private func performAction(for status:AgentNotesStatus) {
        switch status {
        case .unconfigured: store.settingsTab = "extensions"; openSettings()
        case .unverified,.offline:
            if shouldGenerateFirstNotes(status) { store.analyze() } else { store.probe() }
        default: store.analyze()
        }
    }
}

struct MeetingNotes: View {
    @EnvironmentObject private var store: MeetingStore
    let m: Meeting
    let reveal: (UUID) -> Void

    var body: some View {
        let status = store.notesStatus
        let content = Self.visibleNotes(saved:m.notes,streaming:store.streaming,busy:store.busy)
        let failure = status == .offline ? "检查模型连接后重试。" : status == .failed ? (m.summaryError ?? "本次生成未完成，可以重试。") : nil
        ScrollView {
            VStack(alignment:.leading,spacing:12) {
                if let failure {
                    Text(L10n.tr(failure)).font(.system(size:12)).foregroundStyle(MeetingStyle.warning)
                        .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                        .padding(.leading,10).overlay(alignment:.leading) { Capsule().fill(MeetingStyle.warning.opacity(0.65)).frame(width:2) }
                }
                if content.isEmpty {
                    Text(L10n.tr(emptyExplanation(status))).font(.system(size:13)).foregroundStyle(MeetingStyle.detail)
                } else {
                    AgentNotesPage(raw:content,meeting:m,reveal:reveal).equatable()

                }
            }.frame(maxWidth:.infinity,alignment:.leading).padding(.vertical,21).padding(.horizontal,MeetingStyle.gutter)
        }.id(m.id)
    }
    // Keep the completed response visible until the next one is ready.
    static func visibleNotes(saved:String,streaming:String,busy:Bool) -> String {
        saved.isEmpty && busy ? streaming : saved
    }
    private func emptyExplanation(_ status:AgentNotesStatus) -> String {
        switch status {
        case .unconfigured: "在扩展中连接模型，即可生成纪要。"
        case .connecting: "正在等待模型响应。"
        case .writing: "正在整理本场发言。"
        case .failed,.offline: m.hasShareableTranscript ? "会议实录已保留。" : "会议有了实录，就可以生成纪要。"
        default: m.hasShareableTranscript ? "已有实录，点击右上角生成纪要。" : "会议有了实录，就可以生成纪要。"
        }
    }
}

/// Note generators attach references as [mm:ss] or [start–end]. Only link
/// references that are backed by a finalized passage on this meeting's clock.
struct NoteSource {
    let text: String
    let label: String
    let time: Double

    init?(text: String) {
        let line = text.trimmingCharacters(in:.whitespaces)
        guard line.last == "]", let open = line.lastIndex(of:"[") else { return nil }
        let label = String(line[line.index(after:open)..<line.index(before:line.endIndex)])
        let parts = label.components(separatedBy:CharacterSet(charactersIn:"-–—")).map { $0.trimmingCharacters(in:.whitespaces) }
        guard (1...2).contains(parts.count), let start = Self.seconds(parts[0]) else { return nil }
        if parts.count == 2 { guard let end = Self.seconds(parts[1]), end >= start else { return nil } }
        self.text = String(line[..<open]).trimmingCharacters(in:.whitespaces)
        self.label = label
        self.time = start
    }

    private static func seconds(_ label:String) -> Double? {
        let parts = label.components(separatedBy:":")
        guard (2...3).contains(parts.count), let first = parts.first, (1...3).contains(first.count),
              parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              parts.dropFirst().allSatisfy({ $0.count == 2 && (Int($0) ?? 60) < 60 }) else { return nil }
        return parts.reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
    }

}
