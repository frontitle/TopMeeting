import Foundation
import Security

struct SpeechWord: Codable, Equatable {
    var text: String
    var start: Double
    var end: Double
    var confidence: Double? = nil
}
struct DisplaySpeech: Identifiable {
    var id: String
    var source: Line
    var time: Double
    var text: String
    var speaker: String
    var overlap: Bool
    var confidence: Double
    var speakerIDs: [String] = []
    var speakerNames: [String:String] = [:]
    var hasUnconfirmedSpeech = false
    var sourceRange: NSRange? = nil
}
struct Line: Codable, Identifiable, Equatable {
    var id = UUID()
    var time: TimeInterval
    var speaker: String
    var text: String
    var original: String?
    var live: Bool?
    var words: [SpeechWord]?
    var inlineCorrected: Bool?
    var personID: String?
}
/// A/B identify separated signals inside one passage. A stable person ID needs
/// independent clean speech or an explicit correction.
struct OverlapTrack: Codable, Equatable {
    var text: String
    var speakerID: String?
    var label: String?
    var clip: UUID?
    var verified: Bool?
    var context: [Double]?
    /// Time on the meeting clock of the first word recovered for this voice.
    var start: TimeInterval?
    var end: TimeInterval?
    /// Independent aligned words were detected on both stems. Human review is tracked separately.
    var supported: Bool?
    var original: String?
}
struct OverlapPassage: Codable, Identifiable, Equatable {
    var id = UUID()
    var start: TimeInterval
    var end: TimeInterval
    var tracks: [OverlapTrack]
    var needsListening: Bool?
    /// An unordered pair heard by the reviewer. It does not identify either separated track.
    var participants: [OverlapParticipant]?

    static func timeLabel(_ seconds: Double) -> String {
        let ticks = Int((seconds * 100).rounded())
        return String(format:"%02d:%02d.%02d",ticks / 6000,(ticks / 100) % 60,ticks % 100)
    }
    var displayRange: String { Self.timeLabel(start) + "–" + Self.timeLabel(end) }
}

/// Maps timed tokens back to the exact UTF-16 ranges used by inline correction.
private struct TranscriptWordIndex {
    let source: NSString
    let tokens: [(word:SpeechWord, range:NSRange)]

    init?(_ line: Line) {
        guard line.personID == nil, line.original == nil, line.speaker == "未标记", let words = line.words, !words.isEmpty else { return nil }
        let source = line.text as NSString
        var cursor = 0
        var tokens: [(SpeechWord,NSRange)] = []
        for word in words {
            let range = source.range(of:word.text,range:NSRange(location:cursor,length:source.length-cursor))
            guard range.location != NSNotFound else { return nil }
            tokens.append((word,range)); cursor = NSMaxRange(range)
        }
        self.source = source
        self.tokens = tokens
    }

    func matchingRange(_ row: SeparatedSpeech) -> NSRange? {
        let end = row.track.end ?? row.passage.end
        let timed = tokens.filter { $0.word.end > row.time && $0.word.start < end }
        guard let first = timed.first, let last = timed.last else { return nil }
        let range = NSUnionRange(first.range,last.range)
        func quoteKey(_ text: String) -> String {
            text.filter { !$0.isWhitespace }.trimmingCharacters(in:CharacterSet(charactersIn:"，。！？；、,;!?"))
        }
        let words = quoteKey(source.substring(with:range))
        let quote = row.track.original ?? row.track.text
        guard !words.isEmpty, words == quoteKey(quote) else { return nil }
        return range
    }

    func remaining(_ row: DisplaySpeech, removing ranges:[NSRange]) -> [DisplaySpeech] {
        let original = row.sourceRange ?? NSRange(location:0,length:source.length)
        let cuts = ranges.map { NSIntersectionRange(original,$0) }.filter { $0.length > 0 }.sorted { $0.location < $1.location }
        guard !cuts.isEmpty else { return [row] }
        var result: [DisplaySpeech] = [], cursor = original.location
        func keep(upTo end: Int) {
            guard end > cursor else { return }
            let range = NSRange(location:cursor,length:end-cursor)
            var fragment = row
            fragment.text = source.substring(with:range)
            guard fragment.text.contains(where:{ !$0.isWhitespace && !"，。！？；、,;!?.".contains($0) }) else { return }
            if !result.isEmpty { fragment.id += "-after-\(cursor)" }
            if cursor != original.location {
                // Skip inter-word punctuation left behind after the preceding cut.
                let prefix = fragment.text.prefix(while:{ $0.isWhitespace || "，。！？；、,;!?".contains($0) })
                let offset = prefix.utf16.count
                let span = NSRange(location:cursor+offset,length:range.length-offset)
                fragment.sourceRange = span
                fragment.text = source.substring(with:span)
                fragment.time = tokens.first { NSIntersectionRange($0.range,span).length > 0 }?.word.start ?? row.time
            } else { fragment.sourceRange = range }
            result.append(fragment)
        }
        for cut in cuts { keep(upTo:cut.location); cursor = max(cursor,NSMaxRange(cut)) }
        keep(upTo:NSMaxRange(original))
        return result
    }
}

struct SeparatedSpeech: Identifiable {
    let passage: OverlapPassage
    let index: Int
    var replacedLine: Line?
    var track: OverlapTrack { passage.tracks[index] }
    var time: TimeInterval { track.start ?? passage.start }
    var citationID: UUID { track.clip ?? passage.id }
    var id: String { "stem-\(passage.id)-\(index)" }
}

enum TranscriptItem: Identifiable {
    case speech(DisplaySpeech)
    case separated(SeparatedSpeech)
    case review(OverlapPassage)
    var id: String {
        switch self {
        case .speech(let speech): return speech.id
        case .separated(let speech): return speech.id
        case .review(let passage): return "review-" + passage.id.uuidString
        }
    }
    var time: TimeInterval {
        switch self {
        case .speech(let speech): return speech.time
        case .separated(let speech): return speech.time
        case .review(let passage): return passage.start
        }
    }
}

extension OverlapPassage {
    func includesInTranscript(_ track: OverlapTrack) -> Bool {
        guard !track.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return false }
        return track.verified == true || (track.verified == nil && (track.supported ?? (needsListening == false)))
    }
}

struct OverlapParticipant: Codable, Equatable, Identifiable {
    var id: String
    var name: String
}

struct ChatMessage: Codable, Identifiable {
    var id = UUID()
    var role: String
    var text: String
    var state = "complete"
}
struct MeetingDocumentLink: Codable {
    var status: String
    var url: String?
    var detail: String?
}

/// Index a transcript snapshot once so each word and paragraph can look up
/// nearby turns, including overlapping intervals from older recordings.
private struct VoiceTimeline {
    let turns: [VoiceTurn]
    private let latestEnd: [TimeInterval]

    init(_ source: [VoiceTurn]) {
        turns = source.sorted { $0.start < $1.start }
        var end = -Double.infinity
        latestEnd = turns.map { end = max(end, $0.end); return end }
    }

    func near(_ start: TimeInterval, _ end: TimeInterval) -> ArraySlice<VoiceTurn> {
        var low = 0, high = turns.count
        while low < high {
            let mid = low + (high - low) / 2
            if latestEnd[mid] <= start { low = mid + 1 } else { high = mid }
        }
        let first = low
        high = turns.count
        while low < high {
            let mid = low + (high - low) / 2
            if turns[mid].start <= end { low = mid + 1 } else { high = mid }
        }
        return turns[first..<low]
    }
}

struct Meeting: Codable, Identifiable {
    var id = UUID()
    var title = "未命名会议"
    var project: String?
    var date = Date()
    var lines: [Line] = []
    /// A local preview helps distinguish unnamed recordings without changing their saved titles.
    var sidebarTitle: String {
        let name = title.trimmingCharacters(in:.whitespacesAndNewlines)
        guard ["", "未命名会议", "新会议"].contains(name) else { return name }
        for line in lines where line.live != true {
            let words = line.text.split(whereSeparator:\.isWhitespace)
            guard !words.isEmpty else { continue }
            let preview = words.joined(separator:" ")
            let prefix = preview.prefix(42)
            return prefix.endIndex == preview.endIndex ? preview : String(prefix) + "…"
        }
        return name.isEmpty ? "未命名会议" : name
    }
    var notes = ""
    var context = ""
    var corrections: [TermCorrection]?
    var audioPath: String?
    var audioSegments: [String]?
    var recordingPaths: [String] {
        var paths = audioSegments ?? []
        if let audioPath, !audioPath.isEmpty, !paths.contains(audioPath) { paths.append(audioPath) }
        return paths
    }
    var isEmptyRecordingDraft: Bool {
        deletedAt == nil && title == "未命名会议" && duration == 0 && recordingPaths.isEmpty &&
        lines.isEmpty && notes.isEmpty && context.isEmpty && conversation.isEmpty &&
        project == nil && (corrections ?? []).isEmpty && (voiceTurns ?? []).isEmpty &&
        (voiceAliases ?? [:]).isEmpty && (voiceNames ?? [:]).isEmpty && canUndoIdentity != true &&
        (overlapPassages ?? []).isEmpty && (speakerSplits ?? []).isEmpty && feishu == nil && (documentLinks ?? [:]).isEmpty
    }
    mutating func appendRecording(at path: String) {
        audioSegments = recordingPaths + [path]
        audioPath = path
    }
    var duration: TimeInterval = 0
    var deletedAt: Date?
    var overlapPassages: [OverlapPassage]?
    var reviewedRecordings: [String]?
    var recordingLocales: [String:String]?
    var voiceTurns: [VoiceTurn]?
    var voiceAliases: [String:String]?
    var voiceNames: [String:String]?
    var speakerSplits: [SpeakerSplitEdit]?
    var canUndoIdentity: Bool?
    // Retain earlier clients’ conversation history in local archives and explicit exports.
    var messages: [ChatMessage]?
    var summaryState: String?
    var summaryError: String?
    var summaryLanguage: String?
    var summarizedAt: Date?
    var summaryFingerprint: String?
    var documentLinks: [String:MeetingDocumentLink]?
    var feishu: FeishuDocument?
    var conversation: [ChatMessage] { messages ?? [] }
    var userClarifications: String {
        conversation.filter { $0.role == "user" }.map(\.text).joined(separator:"\n")
    }
    /// Group each recovered exchange under one original paragraph. Speech
    /// outside recognized word ranges stays independently visible.
    var groupedOverlapPassages: [UUID?:[OverlapPassage]] {
        guard let passages = overlapPassages, !passages.isEmpty else { return [:] }
        let paragraphs = lines.filter { $0.live != true }.sorted { $0.time < $1.time }
        var result: [UUID?:[OverlapPassage]] = [:]
        var first = 0
        for passage in passages.sorted(by:{ $0.start < $1.start }) {
            var best: (id:UUID, seconds:Double)?
            for index in first..<paragraphs.count {
                let line = paragraphs[index]
                let start = line.words?.first?.start ?? line.time
                let next = index + 1 < paragraphs.count ? paragraphs[index + 1].time : duration
                let end = line.words?.last?.end ?? next
                if end <= passage.start {
                    if index == first { first += 1 }
                    continue
                }
                if start >= passage.end { break }
                let seconds = min(end,passage.end) - max(start,passage.start)
                if seconds > (best?.seconds ?? 0) { best = (line.id,seconds) }
            }
            result[best?.id,default:[]].append(passage)
        }
        return result
    }

    /// Both the UI and the shared transcript are projections of the archived tracks.
    /// Edits, removals and reopens therefore reuse the same row identities.
    func transcriptItems(_ paragraphs: [DisplaySpeech], sharing: Bool = false) -> [TranscriptItem] {
        guard let passages = overlapPassages, !passages.isEmpty else { return paragraphs.map(TranscriptItem.speech) }
        var recovered: [TranscriptItem] = []
        var cuts: [UUID:[NSRange]] = [:]
        var ownerByPassage: [UUID: UUID] = [:]
        var words: [UUID:TranscriptWordIndex] = [:]
        let sources = Dictionary(grouping:paragraphs,by:{ $0.source.id })
        for (id, group) in groupedOverlapPassages {
            guard let id, let line = sources[id]?.first?.source, let index = TranscriptWordIndex(line) else { continue }
            words[id] = index
            for passage in group { ownerByPassage[passage.id] = id }
        }
        for passage in passages.sorted(by:{ $0.start < $1.start }) {
            var pending = false
            for (index, track) in passage.tracks.enumerated() {
                guard passage.includesInTranscript(track), !sharing || track.verified == true else { pending = true; continue }
                var speech = SeparatedSpeech(passage:passage,index:index)
                // Suppress only a verbatim, time-aligned span of untouched mixed text.
                if let lineID = ownerByPassage[passage.id], let range = words[lineID]?.matchingRange(speech) {
                    cuts[lineID,default:[]].append(range)
                    speech.replacedLine = sources[lineID]?.first?.source
                }
                recovered.append(.separated(speech))
            }
            // Unresolved evidence stays accessible once, even when one sibling has entered the queue.
            if (!sharing && pending) || passage.participants?.count == 2 {
                recovered.append(.review(passage))
            }
        }
        let originals = paragraphs.flatMap { row -> [TranscriptItem] in
            guard let ranges = cuts[row.source.id], let index = words[row.source.id] else { return [.speech(row)] }
            return index.remaining(row,removing:ranges).map(TranscriptItem.speech)
        }
        // Swift's stable sort keeps source order and A/B order when starting times coincide.
        return (originals + recovered).sorted { $0.time < $1.time }
    }

    /// Each source anchor must be backed by a different, explicitly attributed
    /// paragraph. Automatic clusters and turns containing a second voice cannot supply a name.
    func contextSpeaker(at anchors: [Double]?) -> (id:String,name:String)? {
        guard let anchors, anchors.count == 2, anchors[0] < anchors[1] else { return nil }
        var identified: [(line:UUID,id:String,name:String)] = []
        for time in anchors {
            let covering = lines.filter { line in
                line.live != true && line.words?.contains(where:{ $0.start <= time && time < $0.end }) == true
            }
            guard covering.count == 1, let line = covering.first,
                  let identity = line.personID, identity != "unknown",
                  let start = line.words?.first?.start, let end = line.words?.last?.end else { return nil }
            let activity = (voiceTurns ?? []).filter { $0.start < end && $0.end > start }
            guard !(overlapPassages ?? []).contains(where:{ $0.participants?.count == 2 && $0.start < end && $0.end > start }),
                  !activity.contains(where:{ $0.overlap }),
                  Set(activity.flatMap { $0.speakerIDs }.map(resolvedSpeaker)).count <= 1 else { return nil }
            let resolved = resolvedSpeaker(identity)
            identified.append((line.id,resolved,voiceNames?[resolved] ?? line.speaker))
        }
        let before = identified[0], after = identified[1]
        guard before.line != after.line, before.id == after.id, !before.name.isEmpty, before.name != "未标记" else { return nil }
        return (before.id,before.name)
    }

    func trackName(_ track: OverlapTrack) -> String? {
        guard let id = track.speakerID, id != "unknown" else { return track.label ?? contextSpeaker(at:track.context)?.name }
        let resolved = resolvedSpeaker(id)
        if let name = voiceNames?[resolved] ?? track.label { return name }
        for turn in reviewedVoiceTurns {
            let ids = turn.sourceIDs ?? turn.speakerIDs
            if let index = ids.firstIndex(where:{ resolvedSpeaker($0) == resolved }), index < turn.speakers.count {
                return turn.speakers[index]
            }
        }
        return nil
    }

    func overlapParticipantNames(_ passage: OverlapPassage) -> [String] {
        guard let pair = passage.participants, pair.count == 2 else { return [] }
        let ids = pair.map { resolvedSpeaker($0.id) }
        // An explicit pair is evidence of two people even after a later erroneous merge.
        guard ids[0] != ids[1] else { return pair.map(\.name) }
        return zip(pair,ids).map { voiceNames?[$1] ?? $0.name }
    }

    func overlapBounds(for line: Line) -> ClosedRange<Double>? {
        guard line.live != true else { return nil }
        let start = line.words?.first?.start ?? line.time
        let end = endOfSpeech(line) ?? duration
        guard start.isFinite, end.isFinite, start >= 0, end > start else { return nil }
        return start...end
    }

    func resolvedSpeaker(_ identity: String) -> String {
        var result = identity, seen = Set<String>()
        while let target = voiceAliases?[result], !seen.contains(result) { seen.insert(result); result = target }
        return result
    }
    func namesFor(_ turn: VoiceTurn?) -> (ids:[String],text:String) {
        guard let turn else { return ([],"未标记") }
        var ids: [String] = [], names: [String] = []
        for (index,rawID) in (turn.sourceIDs ?? turn.speakerIDs).enumerated() {
            let id = resolvedSpeaker(rawID)
            if !ids.contains(id) {
                ids.append(id)
                names.append(voiceNames?[id] ?? (index < turn.speakers.count ? turn.speakers[index] : "未标记"))
            }
        }
        return (ids,names.joined(separator:" + "))
    }
    /// Voice analysis trails audio slightly. Never label a fresh utterance with
    /// an identity left over from a long pause or a future replay event.
    func listeningSpeaker(at time: TimeInterval) -> String {
        guard let turn = (voiceTurns ?? []).filter({ $0.start <= time && $0.end >= time - 3 })
            .max(by:{ $0.end < $1.end }) else { return "识别说话人…" }
        let identity = namesFor(turn)
        guard identity.ids.contains(where:{ $0 != "unknown" }) else {
            return turn.overlap ? "重叠发言 · 说话人待确认" : "说话人待确认"
        }
        return turn.overlap ? "重叠 · " + identity.text : identity.text
    }
    var attributedLines: [DisplaySpeech] {
        attributedLines(using:VoiceTimeline(reviewedVoiceTurns))
    }
    private func attributedLines(using timeline: VoiceTimeline) -> [DisplaySpeech] {
        lines.flatMap { line -> [DisplaySpeech] in
            // An explicit human correction remains authoritative.
            guard (line.original == nil || line.inlineCorrected == true), line.speaker == "未标记", let words = line.words, !words.isEmpty else {
                let lineEnd = line.words?.last?.end ?? (line.time + 0.1)
                let relevant = line.words == nil ? [] : timeline.near(line.time,lineEnd).filter { $0.start < lineEnd && $0.end > line.time }
                let turn = relevant.first
                let hasOverlap = relevant.contains { $0.overlap }
                let personID = line.personID.map { resolvedSpeaker($0) }
                let displayName = personID.flatMap { voiceNames?[$0] } ?? (line.speaker == "未标记" ? namesFor(turn).text : line.speaker)
                return [DisplaySpeech(id:line.id.uuidString,source:line,time:line.time,text:line.text,speaker:displayName,overlap:hasOverlap,confidence:turn?.confidence ?? 0,speakerIDs:personID.map { [$0] } ?? namesFor(turn).ids,sourceRange:NSRange(location:0,length:(line.text as NSString).length))]
            }
            var groups: [DisplaySpeech] = []
            let source = line.text as NSString
            var cursor = 0
            for word in words {
                let found = source.range(of:word.text,range:NSRange(location:cursor,length:source.length-cursor))
                guard found.location != NSNotFound else { continue }
                let span = NSRange(location:cursor,length:NSMaxRange(found)-cursor)
                cursor = NSMaxRange(found)
                let midpoint = (word.start + word.end)/2
                let turn = timeline.near(midpoint,midpoint).first { $0.start <= midpoint && $0.end > midpoint }
                let identity = namesFor(turn)
                let speaker = identity.text
                let overlap = turn?.overlap ?? false
                if let last = groups.last, last.speakerIDs == identity.ids, last.speaker == speaker, last.overlap == overlap {
                    let start = groups[groups.count-1].sourceRange?.location ?? span.location
                    let combined = NSRange(location:start,length:NSMaxRange(span)-start)
                    groups[groups.count-1].text = source.substring(with:combined)
                    groups[groups.count-1].sourceRange = combined
                } else {
                    groups.append(DisplaySpeech(id:"\(line.id)-\(groups.count)",source:line,time:word.start,text:source.substring(with:span),speaker:speaker,overlap:overlap,confidence:turn?.confidence ?? 0,speakerIDs:identity.ids,sourceRange:span))
                }
            }
            if groups.isEmpty {
                return [DisplaySpeech(id:line.id.uuidString,source:line,time:line.time,text:line.text,speaker:line.speaker,overlap:false,confidence:0,sourceRange:NSRange(location:0,length:source.length))]
            }
            if !groups.isEmpty, cursor < source.length {
                groups[groups.count-1].text += source.substring(from:cursor)
                if let span = groups[groups.count-1].sourceRange { groups[groups.count-1].sourceRange = NSRange(location:span.location,length:source.length-span.location) }
            }
            return groups
        }
    }
    /// The transcript is one immutable-boundary row per finalized ASR paragraph.
    /// Acoustic spans annotate the header, never split the visible source text.
    var transcriptParagraphs: [DisplaySpeech] {
        var stable = self
        stable.lines = lines.filter { $0.live != true }
        let timeline = VoiceTimeline(reviewedVoiceTurns)
        let spans = Dictionary(grouping:stable.attributedLines(using:timeline),by:{ $0.source.id })
        var labels = voiceNames ?? [:]
        for turn in reviewedVoiceTurns {
            for (index,rawID) in (turn.sourceIDs ?? turn.speakerIDs).enumerated() {
                let id = resolvedSpeaker(rawID)
                if labels[id] == nil, index < turn.speakers.count { labels[id] = turn.speakers[index] }
            }
        }
        return stable.lines.map { line in
            let pieces = spans[line.id] ?? []
            var ids: [String] = []
            var names: [String] = []
            let automatic = line.personID == nil && line.speaker == "未标记"
            var hasUnknown = false
            for piece in pieces {
                if piece.speakerIDs.contains("unknown") { hasUnknown = true }
                for id in piece.speakerIDs where id != "unknown" && !ids.contains(id) { ids.append(id) }
                if piece.speakerIDs.count == 1, let id = piece.speakerIDs.first, id != "unknown" {
                    labels[id] = piece.speaker
                }
            }
            // Interruptions can fall between recognized words. Preserve the
            // acoustic evidence on the paragraph without assigning either
            // speaker the other person's recognized words.
            var hasOverlap = pieces.contains { $0.overlap }
            if let first = line.words?.first, let last = line.words?.last {
                for turn in timeline.near(first.start,last.end) {
                    let duration = min(last.end,turn.end) - max(first.start,turn.start)
                    guard duration >= 0.12 else { continue }
                    if turn.overlap { hasOverlap = true }
                    guard automatic else { continue }
                    let turnIDs = (turn.sourceIDs ?? turn.speakerIDs).map(resolvedSpeaker)
                    if turnIDs.contains("unknown") { hasUnknown = true }
                    if turn.overlap {
                        for id in turnIDs where id != "unknown" && !ids.contains(id) { ids.append(id) }
                    }
                }
            }
            if line.speaker != "未标记", line.personID == nil { ids = [] }
            for id in ids { names.append(labels[id] ?? "未标记") }
            let name = names.isEmpty ? (pieces.first?.speaker ?? line.speaker) : names.joined(separator:" + ")
            return DisplaySpeech(id:line.id.uuidString,source:line,time:line.time,text:line.text,
                                 speaker:name,overlap:hasOverlap,
                                 confidence:pieces.map(\.confidence).min() ?? 0,speakerIDs:ids,
                                 speakerNames:labels.filter { ids.contains($0.key) },
                                 hasUnconfirmedSpeech:automatic && !ids.isEmpty && hasUnknown,
                                 sourceRange:NSRange(location:0,length:(line.text as NSString).length))
        }
    }
    mutating func replaceVoiceTurns(_ events: [VoiceTurn],from: Double) {
        var kept = (voiceTurns ?? []).filter { $0.end <= from }
        for var crossing in (voiceTurns ?? []) where crossing.start < from && crossing.end > from { crossing.end = from; kept.append(crossing) }
        voiceTurns = (kept + events).sorted { $0.start < $1.start }
    }
    mutating func acceptSpeech(id: UUID,text: String,final: Bool,time: TimeInterval) {
        if let index = lines.firstIndex(where:{$0.id == id}) {
            if lines[index].original == nil { lines[index].text = text }
            lines[index].live = !final
        } else if !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            lines.append(Line(id:id,time:time,speaker:"未标记",text:text,live:!final))
        }
    }
}
// Summaries may cite dozens of passages in a long recording. Index the
// transcript once per document render; resolve individual timestamps by search.
struct NoteTimeline {
    private let segments: [(start: Double, end: Double, id: UUID)]

    private let recovered: [(start:Double,end:Double,id:UUID)]

    init(_ meeting: Meeting) {
        let lines = meeting.lines.filter { $0.live != true }.sorted { $0.time < $1.time }
        segments = lines.enumerated().map { index, line in
            let next = lines.indices.contains(index + 1) ? lines[index + 1].time : nil
            let lastWord = line.words?.last.flatMap { $0.end > line.time ? $0.end : nil }
            let end = min(next ?? .infinity, lastWord ?? next ?? max(line.time, meeting.duration))
            return (floor(line.time), ceil(end), line.id)
        }
        recovered = (meeting.overlapPassages ?? []).flatMap { passage in
            passage.tracks.compactMap { track -> (Double,Double,UUID)? in
                guard track.verified == true, passage.includesInTranscript(track) else { return nil }
                return (floor(track.start ?? passage.start),ceil(track.end ?? passage.end),track.clip ?? passage.id)
            }
        }.sorted { $0.0 < $1.0 }

    }

    func lineID(at time: Double) -> UUID? {
        var lower = 0, upper = segments.count
        while lower < upper {
            let mid = lower + (upper - lower) / 2
            if segments[mid].start <= time { lower = mid + 1 }
            else { upper = mid }
        }
        if lower > 0 {
            let segment = segments[lower - 1]
            if time <= segment.end { return segment.id }
        }
        return recovered.last { $0.start <= time && time <= $0.end }?.id
    }
}

enum Vault {
    static func read(account: String = "token") -> String {
        let q: [String: Any] = [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:"com.topmeeting.gateway", kSecAttrAccount as String:account, kSecReturnData as String:true]
        var result: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return "" }
        return String(data:data, encoding:.utf8) ?? ""
    }
    static func save(_ token: String,account: String = "token") throws {
        let q: [String: Any] = [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:"com.topmeeting.gateway", kSecAttrAccount as String:account]
        if token.isEmpty { SecItemDelete(q as CFDictionary); return }
        let data = Data(token.utf8)
        var status = SecItemUpdate(q as CFDictionary, [kSecValueData as String:data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = q; add[kSecValueData as String] = data
            status = SecItemAdd(add as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NSError(domain:"Keychain", code:Int(status), userInfo:[NSLocalizedDescriptionKey:"无法保存连接令牌（\(status)）"]) }
    }
}
func clock(_ seconds: TimeInterval) -> String {
    let n = max(0, Int(seconds)); return String(format:"%02d:%02d", n / 60, n % 60)
}


/// Active recording time excludes pauses, matching the continuous audio file.
struct RecordingClock {
    private var began: Date?
    private var pausedAt: Date?
    private var pausedDuration: TimeInterval = 0
    mutating func start(at date: Date = Date()) { began = date; pausedAt = nil; pausedDuration = 0 }
    mutating func pause(at date: Date = Date()) { if began != nil && pausedAt == nil { pausedAt = date } }
    mutating func resume(at date: Date = Date()) {
        if let pausedAt { pausedDuration += max(0,date.timeIntervalSince(pausedAt)); self.pausedAt = nil }
    }
    func elapsed(at date: Date = Date()) -> TimeInterval {
        guard let began else { return 0 }
        return max(0,(pausedAt ?? date).timeIntervalSince(began)-pausedDuration)
    }
}


enum MeetingFilter: String, CaseIterable, Identifiable {
    case all = "全部会议", complete = "已总结", pending = "待总结"
    var id: String { rawValue }
    func includes(_ meeting: Meeting) -> Bool {
        switch self {
        case .all: return true
        case .complete: return meeting.summaryState == "complete"
        case .pending: return meeting.summaryState != "complete"
        }
    }
}
struct MeetingGroup: Identifiable {
    let id: String
    let meetings: [Meeting]
}
extension Meeting {
    var hasShareableTranscript: Bool {
        lines.contains { $0.live != true } || (overlapPassages ?? []).contains { passage in
            passage.tracks.contains { $0.verified == true && passage.includesInTranscript($0) }
        }
    }
    var hasConfirmedSpeakerPair: Bool {
        (overlapPassages ?? []).contains { $0.participants?.count == 2 }
    }
    /// Only a human-reviewed track becomes part of the export and notes context.
    var confirmedOverlapText: String {
        (overlapPassages ?? []).flatMap { passage in
            let pair = overlapParticipantNames(passage)
            var lines = pair.isEmpty ? [] : ["[\(passage.displayRange)] \(pair.joined(separator:" + ")) 同时发言"]
            lines += passage.tracks.enumerated().compactMap { index,track -> String? in
                guard track.verified == true, !track.text.isEmpty else { return nil }
                let name = trackName(track) ?? (index == 0 ? "A" : "B")
                return "[\(clock(passage.start))] \(name)：\(track.text)"
            }
            return lines
        }.joined(separator:"\n")
    }
    func sharedTranscript(_ paragraphs: [DisplaySpeech], speech: (Double,String,Bool,String) -> String,
                          pair: (String) -> String) -> [String] {
        transcriptItems(paragraphs,sharing:true).compactMap { item in
            switch item {
            case .speech(let row):
                let attribution = row.hasUnconfirmedSpeech ? "\(row.speaker)（部分发言身份待确认）" : row.speaker
                return speech(row.time,attribution,row.overlap,row.text)
            case .separated(let row):
                let name = trackName(row.track) ?? (row.index == 0 ? "A" : "B")
                return speech(row.time,name,false,row.track.text)
            case .review(let passage):
                let names = overlapParticipantNames(passage)
                return names.isEmpty ? nil : pair("[\(passage.displayRange)] \(names.joined(separator:" + ")) 同时发言")
            }
        }
    }

    var markdown: String {
        let dialogue = conversation.map { "**\($0.role == "user" ? "我" : "AI")**：\($0.text)" }.joined(separator:"\n\n")
        let transcript = sharedTranscript(transcriptParagraphs) { time,speaker,overlap,text in
            "[\(clock(time))] **\(speaker)**\(overlap ? "（重叠发言）" : "")：\(text)"
        } pair: { $0 }
        let pastNotes = [context,dialogue].filter { !$0.isEmpty }.joined(separator:"\n\n")
        let history = pastNotes.isEmpty ? "" : "\n\n## 会议对话与补充\n\n" + pastNotes
        return "# \(title)\n\n\(notes)\(history)\n\n## 全文转写\n" + transcript.joined(separator:"\n\n")
    }

    func endOfSpeech(_ line: Line) -> TimeInterval? {
        let next = lines.lazy.filter { $0.live != true && $0.time > line.time }.map(\.time).min()
        guard let lastWord = line.words?.last, lastWord.end > line.time else { return next }
        return min(next ?? lastWord.end, lastWord.end)
    }

    func matchesSearch(_ query: String) -> Bool {
        let terms = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !terms.isEmpty else { return true }
        let details = [title, project ?? "", notes, context, userClarifications]
        return terms.allSatisfy { term in
            if details.contains(where:{ $0.localizedCaseInsensitiveContains(term) }) { return true }
            if lines.contains(where:{ line in
                guard line.live != true else { return false }
                let name = line.personID.flatMap { voiceNames?[resolvedSpeaker($0)] } ?? line.speaker
                return name.localizedCaseInsensitiveContains(term) || line.text.localizedCaseInsensitiveContains(term)
            }) { return true }
            if (overlapPassages ?? []).contains(where:{ passage in
                overlapParticipantNames(passage).contains { $0.localizedCaseInsensitiveContains(term) } ||
                    passage.tracks.contains { $0.text.localizedCaseInsensitiveContains(term) || trackName($0)?.localizedCaseInsensitiveContains(term) == true }
            }) { return true }
            return reviewedVoiceTurns.contains { namesFor($0).text.localizedCaseInsensitiveContains(term) }
        }
    }
}
