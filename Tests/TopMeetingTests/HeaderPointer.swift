import AppKit

// The calling terminal owns the permission to post hardware-style events.
// Only send to the explicitly identified, frontmost QA window.
let dir = URL(fileURLWithPath:CommandLine.arguments[1])
let deadline = Date().addingTimeInterval(75)
for step in ["drag","double","restore"] {
    let request = dir.appendingPathComponent(step+".json")
    while !FileManager.default.fileExists(atPath:request.path), Date() < deadline { Thread.sleep(forTimeInterval:0.05) }
    guard let data = try? Data(contentsOf:request),
          let info = try? JSONDecoder().decode([String:Double].self,from:data),
          let pid = info["pid"], let x = info["x"], let y = info["y"],
          NSWorkspace.shared.frontmostApplication?.processIdentifier == pid_t(pid),CGPreflightPostEventAccess() else { exit(1) }
    let source = CGEventSource(stateID:.hidSystemState)
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],0) as? [[String:Any]] ?? []
    let hit = windows.first { item in
        guard item[kCGWindowLayer as String] as? Int == 0, let bounds = item[kCGWindowBounds as String] as? NSDictionary,
              let rect = CGRect(dictionaryRepresentation:bounds) else { return false }
        return rect.contains(CGPoint(x:x,y:y))
    }
    guard hit?[kCGWindowOwnerPID as String] as? Int32 == pid_t(pid) else { exit(1) }
    func mouse(_ kind:CGEventType,_ point:CGPoint,_ clicks:Int64 = 1) {
        let event = CGEvent(mouseEventSource:source,mouseType:kind,mouseCursorPosition:point,mouseButton:.left)!
        event.setIntegerValueField(.mouseEventClickState,value:clicks)
        event.post(tap:.cghidEventTap)
        Thread.sleep(forTimeInterval:0.05)
    }
    let origin = CGPoint(x:x,y:y)
    mouse(.mouseMoved,origin)
    if step == "drag" {
        mouse(.leftMouseDown,origin)
        for i in 1...6 { mouse(.leftMouseDragged,CGPoint(x:x+Double(i)*6,y:y+Double(i)*3)) }
        mouse(.leftMouseUp,CGPoint(x:x+36,y:y+18))
    } else {
        for count:Int64 in [1,2] { mouse(.leftMouseDown,origin,count); mouse(.leftMouseUp,origin,count) }
    }
    try Data().write(to:dir.appendingPathComponent(step+".done"))
}
