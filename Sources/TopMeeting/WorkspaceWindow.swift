import SwiftUI

enum WorkspaceDestination: String, Codable {
    case meeting
}

/// Keep the native window controls and drag region over the workspace surfaces.
struct WorkspaceWindow<Content: View>: Scene {
    @ViewBuilder var content: () -> Content

    var body: some Scene {
        // A single Window scene can terminate the process when its last workspace
        // is ordered out. The recording and its floating panel outlive that window.
        WindowGroup("TopMeeting", id:"main", for:WorkspaceDestination.self) { _ in
            content().background(WorkspaceTitlebarActions()).ignoresSafeArea(.container,edges:.top)
        } defaultValue: { .meeting }
        .defaultLaunchBehavior(.presented)
        .commandsRemoved()
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width:1380,height:880)
    }
}


// A full-size SwiftUI content view retains native dragging, but does not always
// route a titlebar double click through AppKit's zoom/minimize action.
private struct WorkspaceTitlebarActions: NSViewRepresentable {
    final class Probe: NSView {
        var monitor: Any?
        var consumedDown = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard let window else { return }
            // AppKit positions and maintains all three controls, including in fullscreen.
            // The transparent unified toolbar puts them inside the sidebar's top inset.
            window.toolbarStyle = .unified
            window.titlebarSeparatorStyle = .none
            if window.toolbar == nil {
                window.toolbar = NSToolbar(identifier:"TopMeeting.workspace")
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.leftMouseUp]) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                if event.type == .leftMouseUp, self.consumedDown {
                    self.consumedDown = false; return nil
                }
                let dragFloor = max(window.contentLayoutRect.maxY,window.frame.height-46)
                guard event.type == .leftMouseDown, event.clickCount == 2, !window.styleMask.contains(.fullScreen),
                      event.locationInWindow.y >= dragFloor else { return event }
                for kind in [NSWindow.ButtonType.closeButton,.miniaturizeButton,.zoomButton] {
                    if let button = window.standardWindowButton(kind),
                       button.convert(button.bounds,to:nil).insetBy(dx:-3,dy:-3).contains(event.locationInWindow) { return event }
                }
                self.consumedDown = true
                switch UserDefaults.standard.string(forKey:"AppleActionOnDoubleClick")?.lowercased() {
                case "minimize": window.performMiniaturize(nil)
                case "none": break
                default: window.performZoom(nil)
                }
                return nil
            }
        }
        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            consumedDown = false
        }
        override func hitTest(_ point:NSPoint) -> NSView? { nil }
    }
    func makeNSView(context:Context) -> Probe { Probe() }
    func updateNSView(_ view:Probe,context:Context) {}
    static func dismantleNSView(_ view:Probe,coordinator:()) { view.stop() }
}
