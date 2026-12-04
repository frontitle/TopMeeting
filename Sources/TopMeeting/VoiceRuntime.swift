import Foundation
import AVFoundation

struct VoiceProfile: Codable, Identifiable {
    var id: String
    var name: String
    var seconds: Double
}
struct VoiceTurn: Codable, Identifiable, Equatable {
    var start: Double
    var end: Double
    var speakers: [String]
    var speakerIDs: [String]
    var confidence: Double
    var overlap: Bool
    var sourceIDs: [String]? = nil
    var id: String { "\(Int(start*1000))-\(Int(end*1000))-\(speakerIDs.joined(separator:"-"))" }
}
struct VoicePacket: Decodable {
    var type: String
    var profiles: [VoiceProfile]?
    var events: [VoiceTurn]?
    var replaceFrom: Double?
    var end: Double?
    var inferenceSeconds: Double?
    var message: String?
    var requestID: String?
    var sessionID: String?
    var meetingID: String?
    var mappings: [String:String]?
    var names: [String:String]?
    var learned: Int?
    var quarantined: Int?
    var canUndo: Bool?
    var undone: Bool?
    var localOnly: Bool?
    var personID: String?
    var personName: String?
}

// Bound the pipe backlog: the audio render thread must never wait for inference.
final class VoiceRuntime: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let errors = Pipe()
    private let writer = DispatchQueue(label:"TopMeeting.voice.write")
    private let lock = NSLock()
    private var pendingBytes = 0
    private var queuedAudio = Data()
    private var currentRate = 0.0
    private var activeSession = ""
    func session(_ id: String, meetingID: String? = nil, offset: Double = 0) {
        lock.lock(); defer { lock.unlock() }
        activeSession = id; queuedAudio = Data()
        enqueueCommand(["command":"reset","meetingID":meetingID ?? id,"offset":offset,"sessionID":id])
    }
    var onPacket: (@MainActor (VoicePacket) -> Void)?
    var onFailure: (@MainActor (String) -> Void)?
    var isRunning: Bool { process.isRunning }
    func start(profiles: URL, resourceOverride: URL? = nil) throws {
        guard !process.isRunning else { return }
        guard let resources = resourceOverride ?? Bundle.main.resourceURL else { throw Gateway.error("声纹资源目录不可用。") }
        let runtime = resources.appendingPathComponent("VoiceRuntime/bin/python3")
        let script = resources.appendingPathComponent("voice_engine/engine.py")
        guard FileManager.default.fileExists(atPath:runtime.path), FileManager.default.fileExists(atPath:script.path) else { throw Gateway.error("本构建未包含声纹引擎，请重新打包应用。") }
        process.executableURL = runtime
        process.arguments = ["-I","-B","-u",script.path,resources.appendingPathComponent("voice_engine/models").path,profiles.path]
        process.standardInput = input; process.standardOutput = output; process.standardError = errors
        var env = ProcessInfo.processInfo.environment
        env["PYTHONDONTWRITEBYTECODE"] = "1"; env["PYTHONUNBUFFERED"] = "1"; env["PYTHONNOUSERSITE"] = "1"
        env["OMP_NUM_THREADS"] = "2"; process.environment = env
        errors.fileHandleForReading.readabilityHandler = { handle in if handle.availableData.isEmpty { handle.readabilityHandler = nil } }
        try process.run()
        let handle = output.fileHandleForReading
        DispatchQueue.global(qos:.userInitiated).async { [weak self] in
            var buffer = Data()
            while true {
                    let chunk = handle.availableData
                    if chunk.isEmpty { break }
                    buffer.append(chunk)
                    while let newline = buffer.firstIndex(of:10) {
                        let line = buffer.prefix(upTo:newline); buffer.removeSubrange(...newline)
                        if let packet = try? JSONDecoder().decode(VoicePacket.self,from:line) {
                            Task { @MainActor [weak self] in self?.onPacket?(packet) }
                        }
                    }
            }
            Task { @MainActor [weak self] in self?.onFailure?("声纹引擎已退出。录音与文字识别仍可继续，请重新打开应用恢复声纹分析。") }
        }
    }
    func command(_ object: [String:Any]) {
        var object = object
        lock.lock(); defer { lock.unlock() }
        if ["audio","reset","flush"].contains(object["command"] as? String ?? "") { object["sessionID"] = activeSession }
        enqueueCommand(object)
    }
    // Schedule while holding lock so audio, session changes and flush keep their capture order.
    private func enqueueCommand(_ object: [String:Any]) {
        writer.async { [weak self] in self?.write(object) }
    }
    private func write(_ object: [String:Any]) {
        guard process.isRunning else { return }
        do {
            var message = try JSONSerialization.data(withJSONObject:object)
            message.append(10)
            try input.fileHandleForWriting.write(contentsOf:message)
        } catch {
            Task { @MainActor [weak self] in self?.onFailure?("声纹分析通道中断，请重新打开应用。") }
        }
    }
    func audio(_ data: Data,rate: Double) {
        guard !data.isEmpty, rate.isFinite, rate >= 1, rate < Double(Int.max / MemoryLayout<Float>.stride) else { return }
        lock.lock(); defer { lock.unlock() }
        if rate != currentRate {
            enqueueBufferedAudio()
            currentRate = rate
        }
        // Each model packet is one second; a hardware tap can straddle that boundary.
        // Keep the unused frames for the next packet, including across a recording pause.
        let packetBytes = Int(rate) * MemoryLayout<Float>.stride
        var start = data.startIndex
        while start < data.endIndex {
            let count = min(packetBytes - queuedAudio.count, data.endIndex - start)
            if queuedAudio.isEmpty { queuedAudio.reserveCapacity(packetBytes) }
            queuedAudio.append(data[start..<start+count])
            start += count
            if queuedAudio.count == packetBytes { enqueueBufferedAudio() }
        }
    }
    private func enqueueBufferedAudio(final: Bool = false) {
        guard !queuedAudio.isEmpty else { return }
        let chunk = queuedAudio, rate = Int(currentRate), session = activeSession
        queuedAudio = Data()
        guard final || pendingBytes + chunk.count <= 4_000_000 else {
            Task { @MainActor [weak self] in self?.onFailure?("声纹分析未跟上录音，部分声音未标记。原音与转写继续保存。") }
            return
        }
        pendingBytes += chunk.count
        writer.async { [weak self] in
            guard let self else { return }
            defer { self.lock.lock(); self.pendingBytes -= chunk.count; self.lock.unlock() }
            self.write(["command":"audio","pcm":chunk.base64EncodedString(),"rate":rate,"sessionID":session])
        }
    }
    func reset() {
        lock.lock(); defer { lock.unlock() }
        queuedAudio = Data()
        enqueueCommand(["command":"reset","sessionID":activeSession])
    }
    func flush() {
        lock.lock(); defer { lock.unlock() }
        enqueueBufferedAudio(final:true)
        enqueueCommand(["command":"flush","requestID":"final-flush","sessionID":activeSession])
    }
    deinit {
        errors.fileHandleForReading.readabilityHandler = nil
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.terminate() }
    }
}

