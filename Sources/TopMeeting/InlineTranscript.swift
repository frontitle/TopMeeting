import SwiftUI
import AppKit

typealias InlineState<Value> = SwiftUI.State<Value>
typealias InlineFocus<Value: Hashable> = SwiftUI.FocusState<Value>

struct SelectableTranscript: NSViewRepresentable {
    var text: String
    var editable: Bool
    var onInteraction: () -> Void = {}
    var save: (NSRange,String,Bool) throws -> Void
    func makeNSView(context: Context) -> CorrectionTextView {
        let view = CorrectionTextView()
        view.delegate = view
        view.isEditable = false; view.isSelectable = true; view.drawsBackground = false
        view.isRichText = false; view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.isHorizontallyResizable = false; view.isVerticallyResizable = true
        view.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
        return view
    }
    func updateNSView(_ view: CorrectionTextView, context: Context) {
        view.canCorrect = editable; view.saveCorrection = save; view.onInteraction = onInteraction
        if view.string != text {
            view.correctionPopover?.close()
            let style = NSMutableParagraphStyle(); style.lineSpacing = 5
            view.textStorage?.setAttributedString(NSAttributedString(string:text,attributes:[.font:NSFont.systemFont(ofSize:MeetingStyle.bodyText),.foregroundColor:NSColor.labelColor,.paragraphStyle:style]))
            view.invalidateIntrinsicContentSize()
        }
    }
    static func dismantleNSView(_ view: CorrectionTextView, coordinator: ()) {
        view.cancelCorrection()
        view.delegate = nil
    }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: CorrectionTextView, context: Context) -> CGSize? {
        let width = max(1,proposal.width ?? 500)
        nsView.textContainer?.containerSize = CGSize(width:width,height:CGFloat.greatestFiniteMagnitude)
        if let container = nsView.textContainer { nsView.layoutManager?.ensureLayout(for:container) }
        let height = nsView.textContainer.flatMap { nsView.layoutManager?.usedRect(for:$0).height } ?? 24
        return CGSize(width:width,height:ceil(height)+2)
    }
}
final class CorrectionTextView: NSTextView, NSTextViewDelegate {
    var onInteraction: (() -> Void)?
    func cancelCorrection() {
        selectionWork?.cancel(); selectionWork = nil
        correctionPopover?.close(); correctionPopover = nil
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { cancelCorrection() }
        super.viewWillMove(toWindow:newWindow)
    }
    override func mouseDown(with event: NSEvent) {
        if canCorrect { onInteraction?() }
        super.mouseDown(with:event)
    }
    var canCorrect = false
    var saveCorrection: ((NSRange,String,Bool) throws -> Void)?
    var correctionPopover: NSPopover?
    private var selectionWork: DispatchWorkItem?
    private var lastPresented = NSRange(location:NSNotFound,length:0)
    func textViewDidChangeSelection(_ notification: Notification) {
        selectionWork?.cancel()
        let range = selectedRange()
        if range.length == 0 { lastPresented = NSRange(location:NSNotFound,length:0); return }
        guard canCorrect, window != nil, !NSEqualRanges(range,lastPresented) else { return }
        onInteraction?()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.canCorrect, NSEqualRanges(self.selectedRange(),range) else { return }
            if NSEvent.pressedMouseButtons != 0 { self.textViewDidChangeSelection(notification); return }
            self.showCorrection(nil)
        }
        selectionWork = work
        DispatchQueue.main.asyncAfter(deadline:.now()+0.18,execute:work)
    }
    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for:event) ?? NSMenu()
        let item = NSMenuItem(title:L10n.tr(canCorrect ? "纠正所选词语…" : "本句收句后可纠正"),action:#selector(showCorrection(_:)),keyEquivalent:"")
        item.target = self; item.isEnabled = canCorrect && selectedRange().length > 0
        menu.insertItem(NSMenuItem.separator(),at:0); menu.insertItem(item,at:0)
        return menu
    }
    @objc func showCorrection(_ sender: Any?) {
        let range = selectedRange()
        guard canCorrect, let hostWindow = window, hostWindow.isVisible, !isHiddenOrHasHiddenAncestor, range.length > 0, NSMaxRange(range) <= (string as NSString).length else { return }
        lastPresented = range
        let selected = (string as NSString).substring(with:range)
        guard selected.count <= 120 else { return }
        onInteraction?()
        let snapshot = string
        let popover = NSPopover(); popover.behavior = .semitransient
        popover.contentViewController = NSHostingController(rootView:WordCorrectionPopover(selected:selected) { [weak self,weak popover] replacement,remember in
            guard let self, self.string == snapshot else { throw Gateway.error("原文已更新，请重新选择。") }
            try self.saveCorrection?(range,replacement,remember)
            popover?.close()
        })
        correctionPopover?.close(); correctionPopover = popover
        let glyphs = layoutManager?.glyphRange(forCharacterRange:range,actualCharacterRange:nil) ?? NSRange(location:0,length:0)
        var rect = textContainer.flatMap { layoutManager?.boundingRect(forGlyphRange:glyphs,in:$0) } ?? bounds
        rect.origin.x += textContainerOrigin.x; rect.origin.y += textContainerOrigin.y
        guard window === hostWindow, hostWindow.isVisible, !visibleRect.isEmpty,
              rect.intersects(visibleRect), rect.width.isFinite, rect.height.isFinite else {
            correctionPopover = nil; return
        }
        popover.show(relativeTo:rect.intersection(visibleRect),of:self,preferredEdge:.maxY)
    }
}
struct WordCorrectionPopover: View {
    let selected: String
    let save: (String,Bool) throws -> Void
    @InlineState<String> private var replacement = ""
    @InlineState<Bool> private var remember = true
    @InlineState<String> private var error = ""
    @InlineFocus<Bool> private var focused: Bool
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:7) {
                Text(L10n.tr("改为")).font(.system(size:12)).foregroundStyle(MeetingStyle.detail)
                TextField(L10n.tr("正确写法"),text:$replacement).textFieldStyle(.roundedBorder)
                    .font(.system(size:13)).focused($focused).onSubmit(commit)
                Menu {
                    Toggle(L10n.tr("加入常用术语，用于后续会议"),isOn:$remember)
                } label: { Image(systemName:"ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel(L10n.tr("加入常用术语，用于后续会议"))
                Button(action:commit) { Image(systemName:"return").frame(width:24,height:24) }
                    .buttonStyle(.plain).foregroundStyle(MeetingStyle.accent).keyboardShortcut(.defaultAction)
                    .accessibilityLabel(L10n.tr(remember ? "纠正并记住" : "保存纠正"))
                    .help(L10n.tr(remember ? "纠正并记住" : "保存纠正")).disabled(!canSave)
            }
            if !error.isEmpty { Text(error).font(.caption).foregroundStyle(.red) }
        }.padding(9).frame(width:250).background(MeetingStyle.chrome)
            .onAppear { replacement = selected; focused = true }
    }
    private var canSave: Bool { !replacement.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty && replacement != selected }
    func commit() { guard canSave else { return }; do { try save(replacement,remember) } catch { self.error = error.localizedDescription } }
}

struct SpeakerDropdown: View {
    @EnvironmentObject var store: MeetingStore
    let speaker: VoiceProfile
    var time: Double? = nil
    var onOpen: () -> Void = {}
    @InlineState private var splitting = false
    @InlineState private var splitName = ""
    @InlineState private var pendingMerge: VoiceProfile?
    @InlineState<Bool> private var open = false
    @InlineState<String> private var query = ""
    @InlineState<String?> private var submittedName: String? = nil
    private var named: Bool { store.voiceProfiles.contains { $0.id == speaker.id } }
    private var canChange: Bool { store.current?.deletedAt == nil && !store.identityBusy && (store.voiceReady || speaker.id.hasPrefix("manual:")) }
    var body: some View {
        Button { query = ""; submittedName = nil; if !open { onOpen() }; open.toggle() } label: {
            HStack(spacing:5) {
                Text(L10n.tr(speaker.name)).font(.system(size:13,weight:.semibold)).lineLimit(1).help(speaker.name)
                Image(systemName:open ? "chevron.up" : "chevron.down").font(.system(size:9,weight:.semibold))
            }.foregroundStyle(MeetingStyle.ink).padding(.horizontal,4).frame(minHeight:24)
                .background(open ? MeetingStyle.selected : Color.clear,in:RoundedRectangle(cornerRadius:5)).contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(store.current?.deletedAt != nil)
        .accessibilityIdentifier("speaker."+speaker.id)
        .popover(isPresented:$open,arrowEdge:.bottom) {
            VStack(alignment:.leading,spacing:0) {
            if speaker.id.hasPrefix("split:") {
                TextField(L10n.tr("本场称呼"),text:$query).textFieldStyle(.roundedBorder)
                    .onSubmit { store.renameInlineSpeaker(speaker.id,name:query); open = false }.padding(9)
                Button(L10n.tr("保存称呼")) { store.renameInlineSpeaker(speaker.id,name:query); open = false }
                    .disabled(query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || query.count > 60).padding(.horizontal,9)
            } else {
            SpeakerPickerMenu(query:$query,people:store.allPeople.filter { !$0.id.hasPrefix("split:") },currentID:speaker.id,meetingNames:Set(store.meetingSpeakers.map(\.name)),
                              busy:store.identityBusy,enabled:canChange,
                              footer:submittedName != nil ? store.identityMessage : (canChange ? (speaker.id.hasPrefix("manual:") ? "只修改本段的说话人" : "应用到同一声纹的发言") : "等待说话人识别就绪…"),
                              canUndo:store.current?.canUndoIdentity == true, allowsAdd:!named || store.canSplitSpeaker, splitOnAdd:named,
                              select: { person in
                                  if person.id != speaker.id, store.voiceProfiles.contains(where:{ $0.id == speaker.id }),
                                     store.voiceProfiles.contains(where:{ $0.id == person.id }) {
                                      open = false; pendingMerge = person; return
                                  }
                                  submittedName = person.name
                                  store.chooseSpeaker(source:speaker.id,person:person)
                                  if !store.identityBusy { open = false }
                              },add: { name in
                                  if named {
                                      splitName = name; open = false; splitting = true; return
                                  }
                                  submittedName = name; store.renameInlineSpeaker(speaker.id,name:name)
                                  if !store.identityBusy { open = false }
                              },undo:store.undoSpeakerIdentity)
                .onChange(of:store.identityBusy) { wasBusy,isBusy in
                    // A successful identity update changes the displayed name/ID.
                    // Errors leave the menu open so the response remains visible.
                    guard wasBusy && !isBusy, let target = submittedName, let meeting = store.current else { return }
                    if speaker.name == target || meeting.voiceNames?[meeting.resolvedSpeaker(speaker.id)] == target { open = false }
                }
            }
            if store.canSplitSpeaker && !speaker.id.hasPrefix("manual:") {
                Divider()
                Button { splitName = ""; open = false; splitting = true } label: {
                    Label(L10n.tr("拆分说话人"),systemImage:"person.2")
                }.buttonStyle(.borderless).padding(10)
                if let meeting = store.current, meeting.speakerSplits?.isEmpty == false {
                    Button(L10n.tr("撤销上次拆分")) {
                        open = false; store.undoLastSpeakerSplit(in:meeting.id)
                    }.buttonStyle(.borderless).padding(.horizontal,10).padding(.bottom,8)
                }
            }
            }
        }
        .sheet(isPresented:$splitting) {
            if let meeting = store.current {
                SpeakerSplitView(meeting:meeting,speaker:speaker,targets:store.splitDestinations,near:time,newName:splitName)
                    .environmentObject(store)
            }
        }
        .confirmationDialog(L10n.tr("合并这两份已命名声纹？"),isPresented:Binding(get:{pendingMerge != nil},set:{if !$0 { pendingMerge = nil }}),presenting:pendingMerge) { target in
            Button(L10n.tr("确认同一人并合并")) { store.chooseSpeaker(source:speaker.id,person:target) }
            Button(L10n.tr("取消"),role:.cancel) {}
        } message: { _ in Text(L10n.tr("合并会影响使用这两份声纹的会议。若只有部分发言标错，请使用拆分说话人。")) }
    }
}
