import SwiftUI

struct DocumentAccountSettings: View {
    @EnvironmentObject var store: MeetingStore
    @InlineState private var values = [String:String]()
    @InlineState private var message = ""
    @InlineState private var waiting = false
    func fields(for service: ExternalDocumentService) -> [(String,String,Bool)] {
        switch service {
        case .feishu: return []
        case .google: return [("clientId","Google 桌面应用 Client ID",false),("secret","Client Secret",true)]
        case .notion: return [("token","Notion 内部集成 Token",true),("parent","已与集成共享的父页面 ID",false)]
        case .ding: return [("clientId","钉钉应用 AppKey",false),("secret","AppSecret",true),("space","知识库空间 ID",false),("operator","操作人 Union ID",false),("parent","父节点 ID（选填）",false)]
        case .tencent: return [("token","腾讯文档个人 MCP Token",true)]
        }
    }
    var body: some View {
        Section(L10n.tr("会议文档")) {
            Picker(L10n.tr("文档平台"),selection:$store.documentPlatform) {
                Text(L10n.tr("仅保存在本机")).tag(nil as ExternalDocumentService?)
                ForEach(ExternalDocumentService.allCases) { service in
                    Text(L10n.tr(service.name)).tag(Optional(service))
                }
            }.disabled(waiting || store.recording || store.ending || store.feishuChecking || !store.feishuBusy.isEmpty || !store.documentPending.isEmpty)
                .onChange(of:store.documentPlatform) { _,_ in values = [:]; message = "" }
            if store.documentPlatform == .feishu { FeishuSettings() }
            else if let service = store.documentPlatform { accountFields(service) }
        }
    }
    @ViewBuilder private func accountFields(_ service: ExternalDocumentService) -> some View {
        if let label = store.documentLabels[service.id] {
            Label(label,systemImage:"person.crop.circle.badge.checkmark")
            Toggle(L10n.tr("开始录音时创建会议文档"),isOn:Binding(get:{store.documentAutomatic[service.id] == true},set:{store.setDocumentAutomatic(service,$0)}))
            Button(L10n.tr("解除绑定")) {
                do { try store.disconnectDocumentAccount(service); message = "" } catch { message = error.localizedDescription }
            }.disabled(waiting || store.recording || !store.documentPending.isEmpty)
        } else {
            if service == .tencent { Link(L10n.tr("获取腾讯文档个人授权"),destination:URL(string:"https://docs.qq.com/open/auth/mcp.html")!) }
            ForEach(fields(for:service),id:\.0) { key,label,secure in
                let binding = Binding<String>(get:{values[key] ?? ""},set:{values[key] = $0})
                if secure { SecureField(L10n.tr(label),text:binding) } else { TextField(L10n.tr(label),text:binding) }
            }
            Button(L10n.tr("绑定账号")) {
                let chosen = service, settings = values
                waiting = true; message = L10n.tr("正在等待授权")
                Task { @MainActor in
                    defer { waiting = false }
                    do {
                        try await store.bindDocumentAccount(chosen,settings:settings)
                        store.setDocumentAutomatic(chosen,true); values = [:]; message = ""
                    } catch { message = error.localizedDescription }
                }
            }.disabled(waiting || store.recording || !store.documentPending.isEmpty)
        }
        if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
    }
}

struct MeetingDocumentLinks: View {
    @EnvironmentObject var store: MeetingStore
    let meeting: Meeting
    @InlineState private var recovery = [String:String]()
    var body: some View {
        ForEach(ExternalDocumentService.allCases) { service in
            if let link = meeting.documentLinks?[service.id] {
                if let text = link.url, let url = service.verifiedURL(text) {
                    Link(destination:url) { Label(L10n.tr(service.name),systemImage:"arrow.up.right.square").font(.system(size:12,weight:.semibold)) }.padding(.vertical,9)
                } else if store.documentPending.contains(meeting.id.uuidString + service.id) {
                    Label(service.name+" · "+L10n.tr("正在建档"),systemImage:"clock")
                } else {
                    VStack(alignment:.leading) {
                        Text(service.name+" · "+(link.detail ?? L10n.tr("请核对云端建档结果"))).font(.caption)
                        HStack {
                            TextField(L10n.tr("已创建文档的链接"),text:Binding(get:{recovery[service.id] ?? ""},set:{recovery[service.id] = $0}))
                            Button(L10n.tr("关联")) { store.reconcileDocument(service,id:meeting.id,url:recovery[service.id]) }
                                .disabled(service.verifiedURL(recovery[service.id] ?? "") == nil)
                        }
                        Button(L10n.tr("已核对未创建，重试")) { store.reconcileDocument(service,id:meeting.id,url:nil) }
                    }
                }
            }
        }
    }
}

/// Cloud documents belong to this meeting, independently of the notes provider.
struct MeetingDocumentsControl: View {
    @EnvironmentObject private var store: MeetingStore
    @Environment(\.openSettings) private var openSettings
    @AppStorage("documentGuideDismissed") private var guideDismissed = false
    @InlineState private var showing = false
    let meeting: Meeting

    var body: some View {
        let feishu = meeting.feishu != nil || (store.documentPlatform == .feishu && (store.feishuReady || store.feishuAutoSync))
        let links = meeting.documentLinks ?? [:]
        let guide = !feishu && links.isEmpty && !guideDismissed && !store.recording && !store.ending &&
            meeting.audioPath != nil && store.documentLabels.isEmpty && meeting.deletedAt == nil
        let direct: URL? = {
            if let text = meeting.feishu?.url,let url = FeishuCLI.safeDocumentURL(text) { return url }
            for service in ExternalDocumentService.allCases {
                if let text = links[service.id]?.url,let url = service.verifiedURL(text) { return url }
            }
            return nil
        }()
        if feishu || !links.isEmpty || guide {
            HStack(spacing:3) {
                if let direct {
                    Link(destination:direct) {
                        Image(systemName:"doc.text").frame(width:22,height:26)
                    }.accessibilityLabel(L10n.tr("打开会议文档")).help(L10n.tr("打开会议文档"))
                }
                if direct == nil || feishu || links.count > 1 {
                    Button { showing.toggle() } label: {
                        Image(systemName:direct != nil ? "chevron.down" : guide ? "doc.badge.plus" : "doc.text")
                            .font(.system(size:direct != nil ? 9 : 13,weight:.medium)).frame(width:direct != nil ? 15 : 24,height:26)
                    }.buttonStyle(.plain).accessibilityLabel(L10n.tr(guide ? "连接文档" : "会议文档"))
                        .help(L10n.tr(guide ? "连接账号，下次开会时自动建档。" : "会议文档"))
                        .popover(isPresented:$showing,arrowEdge:.bottom) {
                            VStack(alignment:.leading,spacing:8) {
                                Text(L10n.tr("会议文档")).font(.system(size:14,weight:.semibold)).accessibilityAddTraits(.isHeader)
                                MeetingDocumentLinks(meeting:meeting).disabled(meeting.deletedAt != nil)
                                if feishu { FeishuMeetingPanel(meeting:meeting).disabled(meeting.deletedAt != nil) }
                                if guide {
                                    Text(L10n.tr("连接账号，下次开会时自动建档。")).font(.system(size:12)).foregroundStyle(MeetingStyle.detail)
                                    HStack {
                                        Button(L10n.tr("连接文档")) { showing = false; store.settingsTab = "extensions"; openSettings() }
                                        Spacer()
                                        Button(L10n.tr("不再提示会议文档")) { showing = false; guideDismissed = true }
                                            .buttonStyle(.plain).font(.caption).foregroundStyle(MeetingStyle.detail)
                                    }
                                }
                            }.padding(15).frame(width:305,alignment:.leading)
                        }
                }
            }.font(.system(size:13,weight:.medium)).foregroundStyle(MeetingStyle.detail).fixedSize()
                .onChange(of:meeting.id) { _,_ in showing = false }
        }
    }
}
