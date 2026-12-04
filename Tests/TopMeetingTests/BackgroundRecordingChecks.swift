import AppKit
import AVFoundation

/// The app uses its normal Window scene, store, archive, audio writer and HUD.
/// Supply deterministic input without opening a microphone or using ASR assets.
@MainActor private final class RoomCapture: SpeechCapture {
    private let sink = AudioSink()
    private var pump: Task<Void,Never>?
    private(set) var frames = 0

    override func start(url:URL,gain:Float,device:UInt32,localeIdentifier:String) async throws {
        let format = AVAudioFormat(standardFormatWithSampleRate:16_000,channels:1)!
        let buffer = AVAudioPCMBuffer(pcmFormat:format,frameCapacity:1600)!
        buffer.frameLength = buffer.frameCapacity
        for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData![0][i] = 0.1 * sin(Float(i) * 0.07) }
        sink.configure(file:try AVAudioFile(forWriting:url,settings:format.settings),gain:1)
        pump = Task {
            var utterance = UUID()
            while !Task.isCancelled {
                try? await Task.sleep(for:.milliseconds(100))
                guard !Task.isCancelled else { return }
                do { try sink.append(buffer) } catch { onWriteFailure?(); return }
                frames += Int(buffer.frameLength)
                let chunk = frames / Int(buffer.frameLength)
                let final = chunk.isMultiple(of:5)
                onLevel?(sink.snapshot().0)
                onText?(utterance,"测试发言 \((chunk-1)/5+1)，采集 \(chunk)。",final,Double((chunk-1)/5)*0.5)
                if final { utterance = UUID() }
            }
        }
    }
    override func stop() async -> TimeInterval {
        pump?.cancel()
        await pump?.value
        return sink.closeRecording()
    }
}

@MainActor enum BackgroundRecordingChecks {
    private static func require(_ condition:Bool,_ message:String) throws {
        if !condition { throw NSError(domain:"BackgroundRecordingChecks",code:1,userInfo:[NSLocalizedDescriptionKey:message]) }
    }

    private static func until(_ message:String,_ condition:() -> Bool) async throws {
        let clock = ContinuousClock()
        let limit = clock.now.advanced(by:.seconds(8))
        while !condition() && clock.now < limit { try await Task.sleep(for:.milliseconds(50)) }
        if !condition() {
            let windows = NSApp.windows.map { (title:$0.title,visible:$0.isVisible,main:$0.isMainWindow) }
            try require(false,"\(message) [active=\(NSApp.isActive) windows=\(windows)]")
        }
    }

    static func store() -> MeetingStore {
        let root = Bundle.main.bundleURL.deletingLastPathComponent()
        try! Data(String(ProcessInfo.processInfo.processIdentifier).utf8).write(to:root.appendingPathComponent("pid"))
        let capture = RoomCapture()
        let store = MeetingStore(root:root.appendingPathComponent("archive"),reviewResources:nil,speechCapture:capture)
        store.base = ""; store.token = ""; store.feishuAutoSync = false; store.documentAutomatic = [:]
        Task {
            do {
                try await run(store:store,capture:capture,root:root)
                try Data("PASS".utf8).write(to:root.appendingPathComponent("finished"))
                Darwin.exit(0)
            } catch {
                FileHandle.standardError.write(Data(("FAIL: "+error.localizedDescription+"\n").utf8))
                Darwin.exit(1)
            }
        }
        return store
    }

    private static func run(store:MeetingStore,capture:RoomCapture,root:URL) async throws {
        let app = NSApplication.shared
        try await until("Production workspace or listening panel did not initialize") {
            app.isActive && app.windows.contains { $0.title == "TopMeeting" && $0.isVisible } &&
                app.windows.contains { $0.title == "TopMeeting 实时聆听" }
        }
        let main = app.windows.first { $0.title == "TopMeeting" }!
        let panel = app.windows.first { $0.title == "TopMeeting 实时聆听" }!
        let returnFile = root.appendingPathComponent("return-to-meeting")
        store.startNewRecording()
        try await until("Recording did not start") { store.recording && capture.frames > 0 }
        let id = store.selected
        let recording = store.current!.recordingPaths[0]
        FileHandle.standardError.write(Data("Recording started in foreground; launching external companion.\n".utf8))
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        configuration.arguments = ["--foreground-peer",String(ProcessInfo.processInfo.processIdentifier),returnFile.path]
        let companion = try await NSWorkspace.shared.openApplication(at:root.appendingPathComponent("FocusPeer.app"),configuration:configuration)
        defer { companion.terminate() }

        for pass in 1...2 {
            FileHandle.standardError.write(Data("Recording active; switching away (pass \(pass)).\n".utf8))
            if app.isActive { app.yieldActivation(to:companion) }
            companion.activate(options:[])
            try await until("Switching to the other app did not hand off recording controls") {
                !app.isActive && !main.isVisible && panel.isVisible
            }
            let frames = capture.frames
            let lines = store.current?.lines.filter { $0.live != true }.count ?? 0
            let caption = store.liveCaption
            try await until("Background audio, transcript or caption stalled") {
                capture.frames >= frames + 16_000 && (store.current?.lines.filter { $0.live != true }.count ?? 0) > lines &&
                    !store.liveCaption.isEmpty && store.liveCaption != caption
            }
            try require(store.selected == id && store.recording && !app.isActive,"Recording lost the active meeting or stole focus")
            if pass == 2 {
                guard let end = panel.contentView?.subviews.compactMap({ $0 as? NSButton }).first(where:{ $0.accessibilityIdentifier() == "meeting.end" }) else {
                    throw NSError(domain:"Missing HUD end action",code:1)
                }
                end.performClick(nil)
                try await until("Recording did not finish in the background") { !store.recording && !store.ending && !panel.isVisible }
                try require(!app.isActive,"Finishing the background recording activated the app")
            }
            if pass == 1 {
                let restore = panel.contentView?.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == "meeting.restore" }
                try require(restore != nil,"Missing HUD restore action")
                restore?.performClick(nil)
            } else {
                // A Dock reopen is delivered by LaunchServices even when no window is ordered front.
                let reopened = try await NSWorkspace.shared.openApplication(at:Bundle.main.bundleURL,configuration:.init())
                try require(reopened.processIdentifier == ProcessInfo.processInfo.processIdentifier,"Dock relaunched the recording process")
            }
            try await until("Returning to the app did not restore its workspace") { app.isActive && main.isVisible && !panel.isVisible }
            try require(app.windows.filter { $0.title == "TopMeeting" }.count == 1,"Returning duplicated the workspace")
        }
        let saved = try MeetingArchive(directory:store.directory).load()
        let audio = try AVAudioFile(forReading:URL(fileURLWithPath:recording))
        try require(saved.count == 1 && saved[0].id == id && saved[0].recordingPaths == [recording] &&
                    saved[0].lines.count >= 4 && audio.length == AVAudioFramePosition(capture.frames) &&
                    abs(saved[0].duration - Double(audio.length)/16_000) < 0.001,"The recovered archive and recorded audio disagree")
        print("PASS: two actual app switches, continued HUD captions/PCM/final transcript, background stop and workspace return; \(audio.length) frames, \(saved[0].lines.count) paragraphs")
    }
}
