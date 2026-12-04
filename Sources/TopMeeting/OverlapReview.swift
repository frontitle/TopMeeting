import AVFoundation
import Foundation

struct OverlapReview {
    private struct Manifest: Decodable {
        let version: Int
        let regions: [Region]
        struct Region: Decodable {
            let start: Double
            let end: Double
            let tracks: [Track]
        }
        struct Track: Decodable {
            let path: String
            let start: Double
            let end: Double
            let speakerID: String?
            let context: [Double]?
        }
    }

    static func clipURL(_ id: UUID, in directory: URL) -> URL {
        directory.appendingPathComponent("separated-audio",isDirectory:true).appendingPathComponent(id.uuidString+".wav")
    }

    /// A split can contain room reflections or fluent leakage. Require aligned,
    /// confident lexical content on both stems before surfacing a second turn.
    static func wordRanges(_ words: [SpeechWord], origin: Double, start: Double, end: Double) -> [ClosedRange<Double>] {
        let spoken = words.filter {
            ($0.confidence ?? 0) >= 0.65 && $0.end > $0.start && $0.end + origin > start && $0.start + origin < end &&
                $0.text.contains(where:{ $0.isLetter || $0.isNumber })
        }.sorted { $0.start < $1.start }
        var ranges: [ClosedRange<Double>] = []
        for word in spoken {
            let range = max(start,origin + word.start)...min(end,origin + word.end)
            if let last = ranges.last, last.upperBound >= range.lowerBound {
                ranges[ranges.count-1] = last.lowerBound...max(last.upperBound,range.upperBound)
            } else { ranges.append(range) }
        }
        return ranges
    }

    /// The separator keeps neighbouring solo speech in its WAV for ASR context.
    /// Use the acoustic region (often wider than its shared lexical core) for the quote.
    static func passageWords(_ words: [SpeechWord], origin: Double, start: Double, end: Double) -> [SpeechWord] {
        words.filter { $0.end > $0.start && origin + $0.end > start && origin + $0.start < end }
    }

    /// A short shared high-confidence syllable can establish simultaneity while
    /// most of a stem's decoded sentence is still uncertain.
    static func supportsQuote(_ words: [SpeechWord]) -> Bool {
        let lexical = words.filter { $0.text.contains(where:{ $0.isLetter || $0.isNumber }) }
        let confident = lexical.filter { ($0.confidence ?? 0) >= 0.65 }
        return confident.count * 2 > lexical.count
    }

    static func simultaneousWords(_ evidence: [[ClosedRange<Double>]]) -> ClosedRange<Double>? {
        guard evidence.count == 2 else { return nil }
        var best: ClosedRange<Double>?
        for first in evidence[0] {
            for second in evidence[1] where first.overlaps(second) {
                let common = max(first.lowerBound,second.lowerBound)...min(first.upperBound,second.upperBound)
                let length = common.upperBound - common.lowerBound
                if length >= 0.12 && length > (best.map { $0.upperBound - $0.lowerBound } ?? 0) { best = common }
            }
        }
        return best
    }

    /// Each run owns its scratch directory. Publish audio only after both tracks
    /// have been read successfully. Callers keep the mix and all manual edits.
    @available(macOS 26, *)
    static func passages(audio: URL, offset: Double, meetingID: UUID, locale: Locale,
                         directory: URL, resources: URL, useContext: Bool = false, terms: [String] = []) async throws -> [OverlapPassage] {
        let fs = FileManager.default
        let scratch = fs.temporaryDirectory.appendingPathComponent("TopMeeting-"+UUID().uuidString,isDirectory:true)
        try fs.createDirectory(at:scratch,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fs.removeItem(at:scratch) }
        let voice = resources.appendingPathComponent("voice_engine")
        let output = scratch.appendingPathComponent("result.json")
        guard fs.createFile(atPath:output.path,contents:nil) else { throw Gateway.error("分轨结果写入失败") }
        let log = try FileHandle(forWritingTo:output)
        defer { try? log.close() }
        let process = Process()
        process.executableURL = resources.appendingPathComponent("VoiceRuntime/bin/python3")
        process.arguments = ["-I","-B",voice.appendingPathComponent("overlap_recovery.py").path,"--audio",audio.path,
                             "--model",voice.appendingPathComponent("models/mossformer2_ss_16k.onnx").path,
                             "--voice-models",voice.appendingPathComponent("models").path,"--output",scratch.path,
                             "--profiles",directory.appendingPathComponent("voice-profiles.json").path,"--meeting-id",meetingID.uuidString] + (useContext ? ["--context"] : [])
        process.standardOutput = log
        process.standardError = FileHandle.nullDevice
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try process.run()
            if Task.isCancelled && process.isRunning { process.terminate() }
            await Task.detached(priority:.utility) { process.waitUntilExit() }.value
            try Task.checkCancellation()
        } onCancel: { if process.isRunning { process.terminate() } }
        guard process.terminationStatus == 0 else { throw Gateway.error("本地声音分离未完成，可以重试。") }
        let manifest = try JSONDecoder().decode(Manifest.self,from:Data(contentsOf:output))
        guard manifest.version == 1 else { throw Gateway.error("本地声音分离组件版本不匹配。") }
        var result: [OverlapPassage] = []
        var clips: [(URL,URL)] = []
        for region in manifest.regions where region.tracks.count == 2 && region.start >= 0 && region.end > region.start {
            try Task.checkCancellation()
            var tracks: [OverlapTrack] = []
            var evidence: [[ClosedRange<Double>]] = []
            var regionClips: [(URL,URL)] = []
            for stem in region.tracks {
                let file = URL(fileURLWithPath:stem.path).resolvingSymlinksInPath()
                let prefix = scratch.resolvingSymlinksInPath().path + "/"
                guard file.path.hasPrefix(prefix), file.pathExtension.lowercased() == "wav",
                      stem.start >= 0, stem.end > stem.start else { throw Gateway.error("本地分轨文件无效。") }
                let words = try await OverlapTranscriber.words(in:file,locale:locale,terms:terms)
                evidence.append(wordRanges(words,origin:stem.start,start:region.start,end:region.end))
                // A single low-confidence syllable on a quiet stem is unusable as a quote.
                let inRegion = passageWords(words,origin:stem.start,start:region.start,end:region.end)
                let lexical = inRegion.filter { $0.text.contains(where:{ $0.isLetter || $0.isNumber }) }
                let guess = lexical.count == 1 && (lexical.first?.confidence ?? 0) < 0.5
                let text = guess || lexical.isEmpty ? "" : inRegion.map(\.text).joined().trimmingCharacters(in:.whitespacesAndNewlines)
                let id = UUID()
                var anchors: [Double]?
                if let context = stem.context, context.count == 2, context[0] >= 0,
                   context[0] < region.start, context[1] >= region.end {
                    anchors = context.map { $0 + offset }
                }
                let firstWord = lexical.first.map { max(region.start, stem.start + $0.start) + offset }
                let lastWord = lexical.last.map { min(region.end, stem.start + $0.end) + offset }
                tracks.append(OverlapTrack(text:text,speakerID:stem.speakerID,label:nil,clip:id,context:anchors,start:firstWord,end:lastWord,supported:supportsQuote(inRegion)))
                regionClips.append((file,clipURL(id,in:directory)))
            }
            // If both decoders followed the same leaked voice, there is no
            // independent second transcript to attribute to another person.
            let normalized = tracks.map { $0.text.lowercased().filter { $0.isLetter || $0.isNumber } }
            if !normalized[0].isEmpty && normalized[0] == normalized[1] {
                for index in tracks.indices { tracks[index].text = "" }
                evidence.removeAll()
            }
            clips.append(contentsOf:regionClips)
            let common = simultaneousWords(evidence)
            for index in tracks.indices { tracks[index].supported = common != nil && tracks[index].supported == true }
            result.append(OverlapPassage(start:(common?.lowerBound ?? region.start)+offset,
                                         end:(common?.upperBound ?? region.end)+offset,tracks:tracks,
                                         needsListening:tracks.contains { $0.supported != true }))
        }
        var saved: [URL] = []
        do {
            for (from,to) in clips {
                try Task.checkCancellation()
                try fs.createDirectory(at:to.deletingLastPathComponent(),withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                try fs.copyItem(at:from,to:to); saved.append(to)
                try fs.setAttributes([.posixPermissions:0o600],ofItemAtPath:to.path)
            }
        } catch {
            for url in saved { try? fs.removeItem(at:url) }
            throw error
        }
        return result
    }
}
