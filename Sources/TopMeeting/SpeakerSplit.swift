import Foundation
import AVFoundation

struct SpeakerSpan: Codable, Hashable, Identifiable {
    var start: Double
    var end: Double
    var id: Self { self }
}

struct SpeakerSplitEdit: Codable, Equatable {
    var source: String
    var target: String
    var name: String
    var spans: [SpeakerSpan]
}

struct SpeakerComparisonRow: Decodable {
    let span: SpeakerSpan
    let first: Double?
    let second: Double?
    let decision: String
}

extension Meeting {
    /// Keep the original detector output. Apply reviewed intervals only to the
    /// original sample times. A new replay may replace anonymous cluster IDs.
    /// Each edit was constrained to this source's solo intervals before saving.
    var reviewedVoiceTurns: [VoiceTurn] {
        guard let edits = speakerSplits, !edits.isEmpty else { return voiceTurns ?? [] }
        var turns = (voiceTurns ?? []).sorted { $0.start < $1.start }
        for edit in edits {
            let spans = edit.spans.sorted { $0.start < $1.start }
            var first = 0
            turns = turns.flatMap { turn -> [VoiceTurn] in
                guard !turn.overlap, (turn.sourceIDs ?? turn.speakerIDs).count == 1 else { return [turn] }
                while first < spans.count && spans[first].end <= turn.start { first += 1 }
                var cursor = turn.start
                var output: [VoiceTurn] = []
                for span in spans[first...] {
                    if span.start >= turn.end { break }
                    let start = max(cursor,span.start), end = min(turn.end,span.end)
                    guard end > start else { continue }
                    if cursor < start {
                        var prefix = turn
                        prefix.start = cursor; prefix.end = start
                        output.append(prefix)
                    }
                    var assigned = turn
                    assigned.start = start; assigned.end = end
                    assigned.sourceIDs = [edit.target]; assigned.speakerIDs = [resolvedSpeaker(edit.target)]
                    assigned.speakers = [voiceNames?[resolvedSpeaker(edit.target)] ?? edit.name]
                    output.append(assigned)
                    cursor = end
                }
                if cursor < turn.end {
                    var tail = turn; tail.start = cursor; output.append(tail)
                }
                return output
            }
        }
        return turns
    }

    func soloSpans(for identity: String) -> [SpeakerSpan] {
        var excluded = lines.compactMap { line -> SpeakerSpan? in
            guard line.live != true, line.personID != nil || line.speaker != "未标记" else { return nil }
            return SpeakerSpan(start:line.words?.first?.start ?? line.time,end:endOfSpeech(line) ?? duration)
        } + (overlapPassages ?? []).map { SpeakerSpan(start:$0.start,end:$0.end) }
        let turns = reviewedVoiceTurns.sorted { $0.start < $1.start }
        var previousEnd = -Double.infinity
        for turn in turns {
            if turn.start < previousEnd - 0.001 {
                excluded.append(SpeakerSpan(start:turn.start,end:min(previousEnd,turn.end)))
            }
            previousEnd = max(previousEnd,turn.end)
        }
        excluded.sort { $0.start < $1.start }
        var protected: [SpeakerSpan] = []
        for span in excluded where span.end > span.start {
            if let last = protected.last, last.end >= span.start {
                protected[protected.count - 1].end = max(last.end,span.end)
            } else { protected.append(span) }
        }
        // A resumed meeting has several files. Playback and the acoustic
        // comparison must agree on exactly which part of which file was heard.
        var boundaries: [Double] = []
        var offset = 0.0
        for path in recordingPaths.dropLast() {
            guard let file = try? AVAudioFile(forReading:URL(fileURLWithPath:path)),
                  file.processingFormat.sampleRate > 0 else { return [] }
            offset += Double(file.length) / file.processingFormat.sampleRate
            boundaries.append(offset)
        }
        var spans: [SpeakerSpan] = []
        var adjacent = false
        func append(_ start: Double, _ end: Double) {
            guard end > start else { return }
            var cursor = start
            for limit in boundaries.filter({ $0 > start && $0 < end }) + [end] {
                if adjacent, let last = spans.last, cursor - last.end <= 0.08,
                   !boundaries.contains(where:{ $0 >= last.end && $0 <= cursor }),
                   !protected.contains(where:{ $0.start < cursor && $0.end > last.end }),
                   limit - last.start <= 8 {
                    spans[spans.count-1].end = limit
                } else {
                    while cursor < limit {
                        let next = min(cursor + 8,limit)
                        spans.append(SpeakerSpan(start:cursor,end:next))
                        cursor = next
                    }
                }
                cursor = limit
                adjacent = limit == end
            }
        }
        var first = 0
        for turn in turns {
            guard !turn.overlap, (turn.sourceIDs ?? turn.speakerIDs).count == 1,
                  namesFor(turn).ids == [identity] else { adjacent = false; continue }
            var cursor = turn.start
            while first < protected.count && protected[first].end <= cursor { first += 1 }
            for excluded in protected[first...] {
                if excluded.start >= turn.end { break }
                append(cursor,min(turn.end,excluded.start))
                cursor = max(cursor,excluded.end)
                adjacent = false
            }
            append(cursor,turn.end)
        }
        return spans
    }
}

enum SpeakerComparison {
    private struct Request: Encodable {
        let paths: [String]
        let anchors: [SpeakerSpan]
        let spans: [SpeakerSpan]
    }
    private struct Response: Decodable {
        let rows: [SpeakerComparisonRow]?
        let error: String?
    }
    static func run(resources: URL, paths: [String], anchors: [SpeakerSpan], spans: [SpeakerSpan]) async throws -> [SpeakerComparisonRow] {
        let fs = FileManager.default
        let scratch = fs.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try fs.createDirectory(at:scratch,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fs.removeItem(at:scratch) }
        let request = scratch.appendingPathComponent("request.json")
        try JSONEncoder().encode(Request(paths:paths,anchors:anchors,spans:spans)).write(to:request)
        let output = scratch.appendingPathComponent("result.json")
        guard fs.createFile(atPath:output.path,contents:nil) else { throw Gateway.error("无法保存声纹对比结果。") }
        let log = try FileHandle(forWritingTo:output)
        defer { try? log.close() }
        let process = Process()
        let scripts = resources.appendingPathComponent("voice_engine")
        process.executableURL = resources.appendingPathComponent("VoiceRuntime/bin/python3")
        process.arguments = ["-I","-B",scripts.appendingPathComponent("speaker_split.py").path,scripts.appendingPathComponent("models").path,request.path]
        process.standardOutput = log
        process.standardError = FileHandle.nullDevice
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try process.run()
            if Task.isCancelled && process.isRunning { process.terminate() }
            await Task.detached(priority:.utility) { process.waitUntilExit() }.value
            try Task.checkCancellation()
        } onCancel: { if process.isRunning { process.terminate() } }
        guard process.terminationStatus == 0 else { throw Gateway.error("声纹对比失败，请检查原始录音和本地模型。") }
        let result = try JSONDecoder().decode(Response.self,from:Data(contentsOf:output))
        if let message = result.error { throw Gateway.error(message) }
        guard let rows = result.rows, rows.map(\.span) == spans else { throw Gateway.error("声纹对比结果不完整。") }
        return rows
    }
}
