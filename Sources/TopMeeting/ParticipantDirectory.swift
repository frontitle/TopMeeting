import Foundation

struct LibraryPerson: Identifiable {
    let id: String
    var name: String
    var meetingIDs: [UUID] = []
    var favorite = false
    var canManage: Bool { Self.stable(id) }
    static func stable(_ id: String) -> Bool {
        !id.isEmpty && id != "unknown" && !["name:","guest","split:","manual:"].contains(where:id.hasPrefix)
    }
    static func named(_ name: String) -> Bool {
        !["","unknown","未知说话人","未标记"].contains(name) && name.range(of:#"^说话人\s*\d+$"#,options:.regularExpression) == nil
    }
}

/// User edits are authoritative even while the offline voice worker is loading.
struct PeopleDirectory: Codable, Equatable {
    var names: [String:String] = [:]
    var aliases: [String:String] = [:]
    var favorites: Set<String> = []

    func resolved(_ id: String) -> String {
        var current = id, visited = Set<String>()
        while let target = aliases[current], visited.insert(current).inserted { current = target }
        return current
    }
    func projected(_ profiles: [VoiceProfile]) -> [VoiceProfile] {
        var people: [String:VoiceProfile] = [:]
        for person in profiles {
            let id = resolved(person.id)
            people[id] = VoiceProfile(id:id,name:names[id] ?? person.name,seconds:max(people[id]?.seconds ?? 0,person.seconds))
        }
        for (id,name) in names where aliases[id] == nil && people[id] == nil {
            people[id] = VoiceProfile(id:id,name:name,seconds:0)
        }
        return people.values.sorted { $0.name == $1.name ? $0.id < $1.id : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
    func apply(to meeting: inout Meeting) {
        guard !names.isEmpty || !aliases.isEmpty else { return }
        var used = Set((meeting.voiceAliases ?? [:]).values)
        used.formUnion(meeting.lines.compactMap(\.personID))
        for turn in meeting.voiceTurns ?? [] { used.formUnion(turn.speakerIDs); used.formUnion(turn.sourceIDs ?? []) }
        for passage in meeting.overlapPassages ?? [] {
            used.formUnion(passage.tracks.compactMap(\.speakerID))
            used.formUnion((passage.participants ?? []).map(\.id))
        }
        for edit in meeting.speakerSplits ?? [] { used.insert(edit.target) }
        apply(to:&meeting,identities:used)
    }
    func apply(to meeting: inout Meeting, identities: Set<String>) {
        for raw in identities {
            let id = resolved(raw)
            if raw != id {
                if meeting.voiceAliases == nil { meeting.voiceAliases = [:] }
                meeting.voiceAliases?[raw] = id
            }
            if let name = names[id], meeting.voiceNames?[id] != name {
                if meeting.voiceNames == nil { meeting.voiceNames = [:] }
                meeting.voiceNames?[id] = name
            }
        }
    }
}

extension Meeting {
    /// Voice packets include the global roster. Only spoken lines, turns and
    /// reviewed overlap references count towards meeting attendance.
    var libraryParticipants: [String:String] {
        var result: [String:String] = [:]
        func add(_ identity: String?,_ label: String) {
            let rawID = identity.map(resolvedSpeaker)
            let name = rawID.flatMap { voiceNames?[$0] } ?? label
            guard LibraryPerson.named(name) else { return }
            if let rawID, !rawID.hasPrefix("name:") {
                if LibraryPerson.stable(rawID) { result[rawID] = name }
            } else {
                // A name written in two meetings is not evidence of identity.
                result["name:" + id.uuidString + ":" + name] = name
            }
        }
        for line in lines where line.live != true { add(line.personID,line.speaker) }
        for turn in reviewedVoiceTurns {
            for (index,raw) in (turn.sourceIDs ?? turn.speakerIDs).enumerated() {
                add(raw,turn.speakers.indices.contains(index) ? turn.speakers[index] : "")
            }
        }
        for passage in overlapPassages ?? [] {
            for person in passage.participants ?? [] { add(person.id,person.name) }
            for track in passage.tracks where track.verified == true { add(track.speakerID,track.label ?? "") }
        }
        return result
    }
}

extension MeetingStore {
    var canManageLibrary: Bool {
        archiveAvailable && !recording && !starting && !ending && !replayingVoices && !identityBusy && reviewingOverlaps.isEmpty
    }
    var libraryPeople: [LibraryPerson] {
        var people: [String:LibraryPerson] = [:], dates: [String:Date] = [:]
        for person in peopleDirectory.projected(rememberedPeople + voiceProfiles)
            where LibraryPerson.stable(person.id) && LibraryPerson.named(person.name) {
            people[person.id] = LibraryPerson(id:person.id,name:person.name,favorite:peopleDirectory.favorites.contains(person.id))
        }
        for meeting in meetings.filter({ $0.deletedAt == nil }).sorted(by:{ $0.date > $1.date }) {
            for (rawID,rawName) in meeting.libraryParticipants {
                let id = peopleDirectory.resolved(rawID)
                var person = people[id] ?? LibraryPerson(id:id,name:peopleDirectory.names[id] ?? rawName,favorite:peopleDirectory.favorites.contains(id))
                if person.meetingIDs.last != meeting.id { person.meetingIDs.append(meeting.id) }
                people[id] = person
                if dates[id] == nil { dates[id] = meeting.date }
            }
        }
        return people.values.sorted {
            if $0.favorite != $1.favorite { return $0.favorite }
            if $0.meetingIDs.count != $1.meetingIDs.count { return $0.meetingIDs.count > $1.meetingIDs.count }
            if dates[$0.id] != dates[$1.id] { return (dates[$0.id] ?? .distantPast) > (dates[$1.id] ?? .distantPast) }
            return $0.name == $1.name ? $0.id < $1.id : $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
    private func libraryName(_ text: String) throws -> String {
        let name = text.trimmingCharacters(in:.whitespacesAndNewlines)
        guard LibraryPerson.named(name), name.count <= 60, !name.contains(where:\.isNewline) else { throw Gateway.error("请输入 1–60 个字的姓名。") }
        return name
    }
    private func checkLibraryEdit() throws {
        guard canManageLibrary else { throw Gateway.error("请等待当前录音或人员操作完成。") }
    }
    private func managedPerson(_ id: String) throws -> LibraryPerson {
        guard let person = libraryPeople.first(where:{ $0.id == id && $0.canManage }) else { throw Gateway.error("该记录缺少可复用的人员身份。") }
        return person
    }
    @discardableResult func addLibraryPerson(_ name: String) throws -> String {
        try checkLibraryEdit()
        let id = UUID().uuidString.lowercased(), clean = try libraryName(name)
        var next = peopleDirectory; next.names[id] = clean
        try commitPeopleDirectory(next)
        return id
    }
    func setLibraryFavorite(_ id: String,_ favorite: Bool) throws {
        try checkLibraryEdit(); _ = try managedPerson(id)
        var next = peopleDirectory
        if favorite { next.favorites.insert(id) } else { next.favorites.remove(id) }
        try commitPeopleDirectory(next)
    }
    func renameLibraryPerson(_ id: String,to name: String) throws {
        try checkLibraryEdit(); _ = try managedPerson(id)
        var next = peopleDirectory; next.names[id] = try libraryName(name)
        try commitPeopleDirectory(next)
    }
    func mergeLibraryPerson(_ source: String,into target: String) throws {
        try checkLibraryEdit()
        guard source != target else { throw Gateway.error("请选择两位不同的参会人。") }
        let keep = try managedPerson(target); _ = try managedPerson(source)
        var next = peopleDirectory
        next.aliases[source] = target; next.names[source] = nil; next.names[target] = keep.name
        if next.favorites.remove(source) != nil { next.favorites.insert(target) }
        try commitPeopleDirectory(next)
    }
    func renameLibraryMeeting(_ id: UUID,to title: String) throws {
        try checkLibraryEdit()
        let clean = title.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !clean.isEmpty, clean.count <= 160 else { throw Gateway.error("请输入 1–160 个字的会议名称。") }
        try editMetadata(id) { $0.title = clean }
    }
    func setLibraryProject(_ id: UUID,to project: String) throws {
        try checkLibraryEdit()
        let clean = project.trimmingCharacters(in:.whitespacesAndNewlines)
        guard clean.count <= 60, !clean.contains(where:\.isNewline) else { throw Gateway.error("项目名称最多 60 个字。") }
        try editMetadata(id) { $0.project = clean.isEmpty ? nil : clean }
    }
    private func editMetadata(_ id: UUID,_ edit: (inout Meeting) -> Void) throws {
        guard let i = meetings.firstIndex(where:{ $0.id == id && $0.deletedAt == nil }) else { throw Gateway.error("会议已变更，请重新选择。") }
        var next = meetings; edit(&next[i])
        try archive.save(next); meetings = next
    }
}
