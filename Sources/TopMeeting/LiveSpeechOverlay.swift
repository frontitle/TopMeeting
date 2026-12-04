import SwiftUI
import AppKit
import Combine
import CoreText

/// Keep completed words anchored until the next line is needed. Line breaks are
/// measured with the same system font as the visible caption, including CJK.
enum ListeningCaption {
    static let font = NSFont.systemFont(ofSize:13,weight:.regular)
    static func line(_ text: String, width: CGFloat, font: NSFont = ListeningCaption.font) -> String {
        guard width > 4, !text.isEmpty else { return "" }
        let lastLine = text.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        let source = lastLine as NSString
        let typesetter = CTTypesetterCreateWithAttributedString(NSAttributedString(string:lastLine,attributes:[.font:font]))
        var start = 0
        while start < source.length {
            let fit = CTTypesetterSuggestLineBreak(typesetter,start,width)
            if fit == 0 || start + fit >= source.length { break }
            // Retain a few preceding words when the next page appears.
            let step = CTTypesetterSuggestLineBreak(typesetter,start,width * 0.76)
            start += step > 0 ? step : fit
        }
        return source.substring(from:start).trimmingCharacters(in:.whitespaces)
    }
}

private struct ListeningWave: View {
    let levels: [Double]
    let resting: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Canvas { context, size in
            let count = max(1,levels.count)
            let step = size.width / CGFloat(count)
            var bars = Path()
            for (i,level) in levels.enumerated() {
                let energy = level.isFinite ? max(0,min(1,(level+65)/48)) : 0
                let height = resting || reduceMotion ? 1 : max(1,pow(energy,1.25)*size.height)
                let x = (CGFloat(i)+0.5)*step
                bars.move(to:CGPoint(x:x,y:(size.height-height)/2))
                bars.addLine(to:CGPoint(x:x,y:(size.height+height)/2))
            }
            context.stroke(bars,with:.color(resting ? .secondary.opacity(0.52) : .blue),style:StrokeStyle(lineWidth:1.6,lineCap:.round))
        }
        .accessibilityHidden(true)
    }
}

struct WorkspaceListeningStrip: View {
    @ObservedObject var store: MeetingStore
    private var state: String { L10n.tr(store.ending ? "正在收尾" : store.recordingPaused ? "已暂停" : "正在聆听") }
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            GeometryReader { size in
                let caption = ListeningCaption.line(store.liveCaption,width:size.size.width-3)
                Text(verbatim:caption.isEmpty ? L10n.tr(store.recordingPaused ? "已暂停" : "等待声音…") : caption)
                    .font(.system(size:13)).lineLimit(1).foregroundStyle(caption.isEmpty ? .secondary : .primary)
            }.frame(height:19)
            HStack(spacing:7) {
                ListeningWave(levels:Array(store.inputLevels.suffix(8)),resting:store.recordingPaused || store.ending).frame(width:24,height:14)
                Text(state).font(.system(size:11,weight:.medium))
                Text(clock(store.elapsed)).font(.system(size:11,weight:.medium)).monospacedDigit()
                if !store.recordingPaused { Text(L10n.tr(store.listeningSpeaker)).font(.system(size:11)).lineLimit(1) }
                Spacer()
                Button(action:store.toggleRecordingPause) {
                    Image(systemName:store.recordingPaused ? "play.fill" : "pause.fill").frame(width:28,height:28)
                }.accessibilityLabel(L10n.tr(store.recordingPaused ? "继续录音" : "暂停录音"))
                    .help(L10n.tr(store.recordingPaused ? "继续录音" : "暂停录音")).accessibilityIdentifier("record.pause")
                Button(action:store.toggleRecording) {
                    Image(systemName:"stop.fill").foregroundStyle(.red).frame(width:28,height:28)
                }.accessibilityLabel(L10n.tr("结束录音")).help(L10n.tr("结束录音")).accessibilityIdentifier("record.end")
            }.buttonStyle(.plain).foregroundStyle(.secondary)
                .disabled(store.ending)
        }.padding(.horizontal,14).padding(.vertical,8)
            .background(Color.white,in:RoundedRectangle(cornerRadius:13))
            .overlay(RoundedRectangle(cornerRadius:13).strokeBorder(Color.primary.opacity(0.12)))
            .accessibilityElement(children:.contain)
    }
}

/// SwiftUI can reuse a Window scene after close or create a new NSWindow. Track
/// the workspace itself, so settings, popovers and save panels never become it.
struct ListeningWindowReader: NSViewRepresentable {
    var observe: (NSWindow) -> Void
    final class Probe: NSView {
        var observe: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { observe?(window) }
        }
    }
    func makeNSView(context:Context) -> Probe { let view = Probe(); view.observe = observe; return view }
    func updateNSView(_ view:Probe,context:Context) { view.observe = observe }
}

private final class CaptionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func sendEvent(_ event:NSEvent) {
        if event.type == .leftMouseDown, event.clickCount >= 2, let host = contentView as? ListeningControlsView,
           let parent = host.superview, parent.hitTest(parent.convert(event.locationInWindow,from:nil)) === host {
            host.showMain(); return
        }
        super.sendEvent(event)
    }
}

@MainActor final class ListeningPanelController: NSObject, ObservableObject {
    private(set) var compact = false
    private var capturing = false
    private var showingFinal = false
    private var showWorkspace: (() -> Void)?
    private weak var workspace: NSWindow?
    private var automaticallyHidden: NSWindow?
    private var workspaceClosing = false
    private var panel: NSPanel?
    private var subscriptions: Set<AnyCancellable> = []
    private weak var store: MeetingStore?
    private var pauseButton: NSButton?
    private var endButton: NSButton?
    private var captionBeforeDraining: String?
    private var hideAfterFinalCaption: Task<Void,Never>?
    func connect(_ store: MeetingStore,showMain: @escaping () -> Void = {}) {
        guard panel == nil else { return }
        self.store = store
        let panel = CaptionPanel(contentRect:NSRect(origin:.zero,size:ListeningHUDLayout.size),styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        panel.hidesOnDeactivate = false; panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.backgroundColor = .clear; panel.isOpaque = false; panel.hasShadow = true
        panel.title = "TopMeeting 实时聆听"
        let host = ListeningControlsView()
        self.showWorkspace = showMain
        host.showMain = showMain
        let content = NSHostingView(rootView:ListeningPanelContent(store:store,showMain:showMain))
        content.frame = host.bounds
        content.autoresizingMask = [.width,.height]
        host.addSubview(content)
        let button = ListeningButton(symbol:"pause.fill",identifier:"meeting.pause",label:L10n.tr("暂停录音"),target:self,action:#selector(togglePause))
        let finish = ListeningButton(symbol:"stop.fill",identifier:"meeting.end",label:L10n.tr("结束并总结"),target:self,action:#selector(endMeeting))
        let restore = ListeningButton(symbol:"arrow.up.left.and.arrow.down.right",identifier:"meeting.restore",label:L10n.tr("打开主界面"),target:self,action:#selector(openWorkspace))
        host.addSubview(restore); host.restore = restore
        host.addSubview(button)
        host.addSubview(finish)
        host.pause = button
        host.end = finish
        endButton = finish
        panel.contentView = host
        if let area = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x:area.maxX-panel.frame.width-18,y:area.minY+18))
        }
        self.panel = panel; pauseButton = button
        let center = NotificationCenter.default
        center.publisher(for:NSApplication.didResignActiveNotification,object:NSApp).sink { [weak self] _ in
            guard let self else { return }
            if store.recording && !store.ending { tuckWorkspace() }
            updatePresentation()
        }.store(in:&subscriptions)
        center.publisher(for:NSApplication.didBecomeActiveNotification,object:NSApp).sink { [weak self] _ in
            guard let self else { return }
            if let window = automaticallyHidden {
                automaticallyHidden = nil
                if !window.isMiniaturized && !workspaceClosing {
                    if let key = NSApp.keyWindow, key !== window { window.order(.below,relativeTo:key.windowNumber) }
                    else { window.makeKeyAndOrderFront(nil) }
                }
            }
            updatePresentation()
        }.store(in:&subscriptions)
        for event in [NSWindow.didBecomeMainNotification,NSWindow.didDeminiaturizeNotification,NSWindow.didMiniaturizeNotification,
                      NSWindow.didChangeOcclusionStateNotification,NSWindow.willCloseNotification] {
            center.publisher(for:event).sink { [weak self] notice in
                guard let self, let window = notice.object as? NSWindow, window === workspace else { return }
                if event == NSWindow.willCloseNotification {
                    workspaceClosing = true; automaticallyHidden = nil
                } else if event == NSWindow.didBecomeMainNotification || event == NSWindow.didDeminiaturizeNotification {
                    workspaceClosing = false
                }
                updatePresentation()
            }.store(in:&subscriptions)
        }
        center.publisher(for:NSApplication.didChangeScreenParametersNotification).sink { [weak self] _ in
            self?.updatePresentation(reposition:true)
        }.store(in:&subscriptions)
        store.$ending.removeDuplicates().filter { $0 }.sink { [weak self] _ in
            self?.captionBeforeDraining = self?.store?.liveCaption
        }.store(in:&subscriptions)
        store.$recording.removeDuplicates().sink { [weak self] active in
            guard let self else { return }
            capturing = active; showingFinal = false
            hideAfterFinalCaption?.cancel()
            pauseButton?.isHidden = !active
            endButton?.isHidden = !active
            defer { captionBeforeDraining = nil }
            if active {
                if !NSApp.isActive { tuckWorkspace() }
                updatePresentation()
            } else if let previous = captionBeforeDraining, let final = self.store?.liveCaption, !final.isEmpty, final != previous {
                // The recognizer can revise a word as it drains, one frame before capture stops.
                showingFinal = true; updatePresentation()
                hideAfterFinalCaption = Task { @MainActor [weak self] in
                    try? await Task.sleep(for:.milliseconds(1600))
                    guard !Task.isCancelled, let self else { return }
                    showingFinal = false; updatePresentation()
                }
            } else { updatePresentation() }
        }.store(in:&subscriptions)
        store.$recordingPaused.combineLatest(store.$ending).sink { [weak self] paused,ending in
            let name = L10n.tr(paused ? "继续录音" : "暂停录音")
            self?.pauseButton?.image = NSImage(systemSymbolName:paused ? "play.fill" : "pause.fill",accessibilityDescription:name)
            self?.pauseButton?.toolTip = name; self?.pauseButton?.setAccessibilityLabel(name)
            self?.pauseButton?.isEnabled = !ending
            self?.endButton?.isEnabled = !ending
        }.store(in:&subscriptions)
    }
    func observeWorkspace(_ window:NSWindow) {
        guard workspace !== window else { return }
        workspace = window; workspaceClosing = false; automaticallyHidden = nil
        updatePresentation()
    }
    private func tuckWorkspace() {
        guard let window = workspace, window.isVisible, !window.isMiniaturized, !workspaceClosing,
              window.attachedSheet == nil, NSApp.modalWindow == nil else { return }
        automaticallyHidden = window
        window.orderOut(nil)
    }
    private func updatePresentation(reposition:Bool = false) {
        guard let panel else { return }
        compact = !NSApp.isActive || workspaceClosing || workspace?.isVisible != true || workspace?.isMiniaturized == true
        if reposition, let area = (panel.screen ?? NSScreen.main)?.visibleFrame {
            let frame = panel.frame
            panel.setFrameOrigin(.init(x:max(area.minX,min(frame.minX,area.maxX-frame.width)),
                                       y:max(area.minY,min(frame.minY,area.maxY-frame.height))))
        }
        if compact && (capturing || showingFinal) {
            if !panel.isVisible { panel.orderFrontRegardless() }
        } else if panel.isVisible { panel.orderOut(nil) }
    }
    @objc private func openWorkspace() { showWorkspace?() }
    @objc private func endMeeting() {
        guard let store, store.recording, !store.ending else { return }
        store.toggleRecording()
    }
    @objc private func togglePause() { store?.toggleRecordingPause() }
}
enum ListeningHUDLayout {
    static let size = NSSize(width:352,height:80)
    static let top: CGFloat = 9
    static let trailing: CGFloat = 12
    static let control: CGFloat = 28
    static let gap: CGFloat = 3
    static let separatorSpace: CGFloat = 11
    static let controlsWidth = 3 * control + gap + separatorSpace
}

enum ListeningActivity {
    // Levels are sampled every 200 ms. A recent peak keeps syllables joined,
    // while estimating the room floor suppresses steady fans and mic noise.
    static func strength(_ levels: [Double]) -> Double {
        let sorted = levels.filter(\.isFinite).sorted()
        guard !sorted.isEmpty, let peak = levels.suffix(2).filter(\.isFinite).max() else { return 0 }
        let floor = sorted[(sorted.count - 1) / 5]
        let excess = peak - max(-68, floor + 4)
        return excess > 0 ? min(1,0.24 + excess / 27) : 0
    }
}

private struct ListeningEdge: View, Animatable {
    var strength: Double
    var angle: Double
    var animatableData: AnimatablePair<Double, Double> {
        get { AnimatablePair(strength, angle) }
        set { strength = newValue.first; angle = newValue.second }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius:17,style:.continuous)
        let silver = Color(red:0.81,green:0.83,blue:0.86)
        let aqua = silver.mix(with:Color(red:0.40,green:0.73,blue:0.76),by:strength)
        let periwinkle = silver.mix(with:Color(red:0.62,green:0.64,blue:0.85),by:strength)
        let rim = AngularGradient(stops:[
            .init(color:silver,location:0), .init(color:silver,location:0.54),
            .init(color:aqua,location:0.65), .init(color:periwinkle,location:0.76),
            .init(color:silver,location:0.89), .init(color:silver,location:1)
        ],center:.center,angle:.degrees(angle))
        // Keep the contour in the same pixels as the audio level changes.
        shape.fill(.white)
            .overlay { shape.strokeBorder(rim,lineWidth:1) }
            .padding(3)
            .accessibilityHidden(true)
    }
}

private struct ListeningPanelContent: View {
    @ObservedObject var store: MeetingStore
    var showMain: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let resting = !store.recording || store.recordingPaused || store.ending
        let strength = resting ? 0 : ListeningActivity.strength(store.inputLevels)
        // The capture meter already publishes five times a second. Moving the
        // highlight with these samples avoids scheduling a separate animation clock.
        let angle = strength > 0 && !reduceMotion ? 32 * sin(Date().timeIntervalSinceReferenceDate * 1.35) : 0
        let speaker = L10n.tr(store.ending ? "正在收尾" : store.recordingPaused ? "已暂停" : store.listeningSpeaker)
        VStack(alignment:.leading,spacing:4) {
            HStack(spacing:7) {
                ListeningWave(levels:Array(store.inputLevels.suffix(6)),resting:resting || strength == 0)
                    .frame(width:17,height:13)
                Text(verbatim:speaker).font(.system(size:12,weight:.semibold))
                    .lineLimit(1).truncationMode(.tail)
                Circle().fill(.tertiary).frame(width:2.5,height:2.5).accessibilityHidden(true)
                Text(verbatim:clock(store.elapsed)).font(.system(size:11,weight:.medium))
                    .monospacedDigit().foregroundStyle(.secondary).fixedSize()
                Spacer(minLength:0)
            }
            .frame(height:ListeningHUDLayout.control)
            .padding(.trailing,ListeningHUDLayout.controlsWidth + 4)
            GeometryReader { geometry in
                let caption = ListeningCaption.line(store.liveCaption,width:geometry.size.width-2,
                                                     font:.systemFont(ofSize:14.5))
                Text(verbatim:caption.isEmpty ? L10n.tr(store.recordingPaused ? "已暂停" : "等待声音…") : caption)
                    .font(.system(size:14.5)).lineLimit(1)
                    .foregroundStyle(caption.isEmpty ? .secondary : .primary)
                    .frame(maxHeight:.infinity,alignment:.leading)
            }
            .frame(height:23)
        }
        .padding(.horizontal,17).padding(.top,ListeningHUDLayout.top)
        .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        .overlay(alignment:.topTrailing) {
            if store.recording {
                Rectangle().fill(Color(white:0.87)).frame(width:1,height:12)
                    .padding(.top,ListeningHUDLayout.top + (ListeningHUDLayout.control - 12)/2)
                    .padding(.trailing,ListeningHUDLayout.trailing + ListeningHUDLayout.control + ListeningHUDLayout.separatorSpace/2)
                    .accessibilityHidden(true)
            }
        }
        .background {
            ListeningEdge(strength:reduceMotion && strength > 0 ? 0.7 : strength,angle:angle)
                .animation(reduceMotion || resting ? nil : .easeOut(duration:0.18),
                           value:AnimatablePair(strength,angle))
        }
        .accessibilityElement(children:.combine)
        .help(L10n.tr("双击打开会议；拖动调整位置"))
        .accessibilityAction(named:Text(L10n.tr("打开主界面")),showMain)
    }
}
private final class ListeningButton: NSButton {
    private var tracking: NSTrackingArea?
    private var hovering = false
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect:.zero,options:[.activeAlways,.mouseEnteredAndExited,.inVisibleRect],owner:self,userInfo:nil)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event:NSEvent) { hovering = true; needsDisplay = true }
    override func mouseExited(with event:NSEvent) { hovering = false; needsDisplay = true }

    init(symbol: String,identifier: String,label: String,target: AnyObject,action: Selector) {
        super.init(frame:.zero)
        self.target = target; self.action = action
        title = ""; isBordered = false; imagePosition = .imageOnly
        image = NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize:11,weight:.semibold)
        toolTip = label
        setAccessibilityLabel(label)
        setAccessibilityIdentifier(identifier)
    }
    required init?(coder: NSCoder) { fatalError("Listening buttons are created in code") }
    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn:bounds.insetBy(dx:1.5,dy:1.5))
        NSColor.labelColor.withAlphaComponent(isHighlighted ? 0.15 : hovering ? 0.10 : 0.044).setFill()
        circle.fill()
        if accessibilityIdentifier() == "meeting.end" {
            NSColor.systemRed.withAlphaComponent(isEnabled ? 1 : 0.42).setFill()
            NSBezierPath(roundedRect:.init(x:bounds.midX-4,y:bounds.midY-4,width:8,height:8),xRadius:2,yRadius:2).fill()
        } else { super.draw(dirtyRect) }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    override func mouseDown(with event: NSEvent) {
        highlight(isEnabled)
    }
    override func mouseDragged(with event: NSEvent) {
        highlight(isEnabled && bounds.contains(convert(event.locationInWindow,from:nil)))
    }
    override func mouseUp(with event: NSEvent) {
        highlight(false)
        if isEnabled && bounds.contains(convert(event.locationInWindow,from:nil)) {
            sendAction(action,to:target)
        }
    }
}
private final class ListeningControlsView: NSView {
    weak var restore: ListeningButton?
    weak var pause: NSButton?
    weak var end: NSButton?
    var showMain: () -> Void = {}
    override func hitTest(_ point: NSPoint) -> NSView? {
        // AppKit supplies this point in the superview's coordinate system.
        let local = convert(point,from:superview)
        guard bounds.contains(local) else { return nil }
        for button in [restore,pause,end].compactMap({ $0 }) where !button.isHidden && button.frame.contains(local) { return button }
        return self
    }
    override func layout() {
        super.layout()
        let side = ListeningHUDLayout.control
        let y = bounds.height - ListeningHUDLayout.top - side
        let x = bounds.width - ListeningHUDLayout.trailing - side
        restore?.frame = NSRect(x:x,y:y,width:side,height:side)
        let endX = x - ListeningHUDLayout.separatorSpace - side
        end?.frame = NSRect(x:endX,y:y,width:side,height:side)
        pause?.frame = NSRect(x:endX - ListeningHUDLayout.gap - side,y:y,width:side,height:side)
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var dragOrigin: NSPoint?
    override func mouseDown(with event:NSEvent) {
        if event.clickCount >= 2 { dragOrigin = nil; showMain() }
        else { dragOrigin = event.locationInWindow }
    }
    override func mouseDragged(with event:NSEvent) {
        guard let origin = dragOrigin, hypot(event.locationInWindow.x-origin.x,event.locationInWindow.y-origin.y) >= 2 else { return }
        dragOrigin = nil; window?.performDrag(with:event)
    }
    override func mouseUp(with event:NSEvent) { dragOrigin = nil }
}
