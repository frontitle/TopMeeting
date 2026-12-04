import SwiftUI

/// Foundation's Markdown parser exposes the structure the author supplied,
/// including nested lists and table coordinates. No meeting-specific schema.
struct AgentNotesDocument {
    enum Kind: Equatable {
        case prose, heading(Int), code(String?), rule, table
    }
    struct Block: Identifiable {
        let id: Int
        let kind: Kind
        var text = AttributedString()
        var marker: String?
        var depth = 0
        var quoted = false
        var rows: [[AttributedString]] = []
        var alignments: [PresentationIntent.TableColumn.Alignment] = []
    }
    private(set) var blocks: [Block] = []
    private static let citation = try! NSRegularExpression(pattern:#"\[[0-9]{1,3}:[0-9]{2}(?::[0-9]{2})?(?:\s*[-–—]\s*[0-9]{1,3}:[0-9]{2}(?::[0-9]{2})?)?\]"#)

    init(_ raw: String,timeline: NoteTimeline) {
        guard let parsed = try? AttributedString(markdown:raw,options:.init(interpretedSyntax:.full)),
              !parsed.characters.isEmpty else {
            if !raw.isEmpty { blocks = [Block(id:0,kind:.prose,text:AttributedString(raw))] }
            return
        }
        var seenListItems = Set<Int>()
        var literalID = -1
        for run in parsed.runs {
            let intents = run.presentationIntent?.components ?? []
            let leaf = intents.first
            let table = intents.first { if case .table = $0.kind { return true }; return false }
            // A raw HTML block has no presentation intent. Show its source as text.
            let id = table?.identity ?? leaf?.identity ?? literalID
            if leaf == nil { literalID -= 1 }
            let kind: Kind
            switch leaf?.kind {
            case .header(let level): kind = .heading(level)
            case .codeBlock(let language): kind = .code(language)
            case .thematicBreak: kind = .rule
            default: kind = table == nil ? .prose : .table
            }
            if blocks.last?.id != id {
                var block = Block(id:id,kind:kind)
                block.quoted = intents.contains { if case .blockQuote = $0.kind { return true }; return false }
                let items = intents.filter { if case .listItem = $0.kind { return true }; return false }
                block.depth = items.count
                if let item = items.first, case .listItem(let ordinal) = item.kind,
                   seenListItems.insert(item.identity).inserted {
                    for intent in intents {
                        if case .orderedList = intent.kind { block.marker = "\(ordinal)."; break }
                        if case .unorderedList = intent.kind { block.marker = "•"; break }
                    }
                }
                if case .table(let columns) = table?.kind { block.alignments = columns.map(\.alignment) }
                blocks.append(block)
            }
            let index = blocks.count - 1
            var text = AttributedString(parsed[run.range])
            text.presentationIntent = nil
            let isCode: Bool
            if case .code = kind { isCode = true } else { isCode = false }
            if run.inlinePresentationIntent?.contains(.softBreak) == true ||
                run.inlinePresentationIntent?.contains(.lineBreak) == true { text = AttributedString("\n") }
            if let image = run.imageURL {
                text.imageURL = nil
                if Self.isWebLink(image) { text.link = image }
            }
            if let link = text.link, !Self.isWebLink(link) { text.link = nil }
            if !isCode && run.link == nil && run.imageURL == nil &&
                run.inlinePresentationIntent?.contains(.code) != true && run.inlinePresentationIntent?.contains(.inlineHTML) != true &&
                run.inlinePresentationIntent?.contains(.blockHTML) != true {
                Self.linkSources(in:&text,timeline:timeline)
            }
            if case .tableCell(let column) = leaf?.kind, let parent = intents.dropFirst().first {
                let row: Int
                if case .tableRow(let position) = parent.kind { row = position } else { row = 0 }
                let width = max(column+1,blocks[index].alignments.count)
                while blocks[index].rows.count <= row {
                    blocks[index].rows.append(Array(repeating:AttributedString(),count:width))
                }
                blocks[index].rows[row][column].append(text)
            } else { blocks[index].text.append(text) }
        }
    }

    static func isWebLink(_ url:URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return ["https","http","mailto"].contains(scheme)
    }

    private static func linkSources(in value: inout AttributedString,timeline:NoteTimeline) {
        let plain = String(value.characters)
        guard plain.contains("[") else { return }
        let matches = citation.matches(in:plain,range:NSRange(plain.startIndex...,in:plain))
        for match in matches {
            guard let range = Range(match.range,in:plain),
                  let source = NoteSource(text:String(plain[range])), let id = timeline.lineID(at:source.time),
                  let lower = AttributedString.Index(range.lowerBound,within:value),
                  let upper = AttributedString.Index(range.upperBound,within:value) else { continue }
            value[lower..<upper].link = URL(string:"topmeeting-source://passage/"+id.uuidString)
        }
    }
}

struct AgentNotesPage: View, Equatable {
    let raw: String
    let meeting: Meeting
    let reveal: (UUID) -> Void

    static func == (lhs: Self,rhs: Self) -> Bool {
        lhs.raw == rhs.raw && lhs.meeting.id == rhs.meeting.id &&
        lhs.meeting.lines == rhs.meeting.lines && lhs.meeting.duration == rhs.meeting.duration
    }
    var body: some View {
        let document = AgentNotesDocument(raw,timeline:NoteTimeline(meeting))
        VStack(alignment:.leading,spacing:0) {
            ForEach(document.blocks) { block in
                HStack(alignment:.firstTextBaseline,spacing:8) {
                    if let marker = block.marker {
                        Text(verbatim:marker).font(.system(size:13,weight:.medium)).foregroundStyle(MeetingStyle.detail)
                    }
                    content(block)
                }.padding(.leading,CGFloat(max(0,block.depth - 1))*13)
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .padding(.horizontal,block.quoted ? 13 : 0).padding(.vertical,block.quoted ? 9 : 0)
                    .background { if block.quoted { RoundedRectangle(cornerRadius:6).fill(MeetingStyle.selected.opacity(0.43)) } }
                    .overlay(alignment:.leading) { if block.quoted { Capsule().fill(MeetingStyle.accent.opacity(0.58)).frame(width:2) } }
                    .padding(.top,block.id == document.blocks.first?.id ? 0 : blockSpacing(block))
            }
        }.font(.system(size:15)).lineSpacing(5).textSelection(.enabled)
            .foregroundStyle(MeetingStyle.ink).tint(MeetingStyle.accent)
            .environment(\.openURL,OpenURLAction { url in
                if url.scheme == "topmeeting-source",url.host == "passage",let id = UUID(uuidString:url.lastPathComponent) {
                    reveal(id); return .handled
                }
                return AgentNotesDocument.isWebLink(url) ? .systemAction : .discarded
            })
    }
    /// Only validated local citations acquire the time mark and link styling.
    /// Unknown timestamps, inline code, emphasis and external links stay intact.
    private func inline(_ original:AttributedString) -> AttributedString {
        var output = AttributedString()
        for run in original.runs {
            var text = AttributedString(original[run.range])
            if let link = run.link, link.scheme == "topmeeting-source" {
                let label = String(text.characters).trimmingCharacters(in:CharacterSet(charactersIn:"[]"))
                text = AttributedString(" ◷ " + label + " ")
                text.link = link
                text.font = .system(size:11,weight:.medium).monospacedDigit()
                text.foregroundColor = MeetingStyle.accent
                text.backgroundColor = MeetingStyle.selected.opacity(0.65)
            }
            output.append(text)
        }
        return output
    }
    private func blockSpacing(_ block:AgentNotesDocument.Block) -> CGFloat {
        if case .heading = block.kind { return 27 }
        return block.depth > 0 ? 6 : 14
    }
    @ViewBuilder private func content(_ block:AgentNotesDocument.Block) -> some View {
        switch block.kind {
        case .heading(let level):
            Text(inline(block.text)).font(.system(size:level == 1 ? 21 : level == 2 ? 18 : 15,weight:.semibold))
                .accessibilityAddTraits(.isHeader)
        case .rule: Divider().accessibilityHidden(true)
        case .code(let language):
            VStack(alignment:.leading,spacing:4) {
                if let language, !language.isEmpty {
                    Text(verbatim:language).font(MeetingStyle.metadata).foregroundStyle(MeetingStyle.detail)
                }
                ScrollView(.horizontal) {
                    // cmark supplies a terminal newline for each fenced block.
                    Text(verbatim:String(block.text.characters).replacingOccurrences(of:"\n$",with:"",options:.regularExpression))
                        .font(.system(size:12,design:.monospaced)).fixedSize()
                }
            }.padding(10).frame(maxWidth:.infinity,alignment:.leading)
                .background(MeetingStyle.chrome,in:RoundedRectangle(cornerRadius:7))
        case .table:
            ScrollView(.horizontal) {
                Grid(alignment:.leading,horizontalSpacing:0,verticalSpacing:0) {
                    ForEach(block.rows.indices,id:\.self) { row in
                        GridRow {
                            ForEach(block.rows[row].indices,id:\.self) { col in
                                let align = block.alignments.indices.contains(col) ? block.alignments[col] : .left
                                let cell: Alignment = align == .right ? .trailing : align == .center ? .center : .leading
                                Text(inline(block.rows[row][col])).font(.system(size:13,weight:row == 0 ? .semibold : .regular))
                                    .padding(.horizontal,12).padding(.vertical,9)
                                    .containerRelativeFrame(.horizontal,alignment:cell) { width,_ in
                                        max(88,width / CGFloat(max(1,block.alignments.count)))
                                    }.fixedSize(horizontal:false,vertical:true)
                            }
                        }.background(row == 0 ? MeetingStyle.chrome : Color.clear)
                        if row < block.rows.count-1 { Divider().gridCellUnsizedAxes(.horizontal) }
                    }
                }
            }.clipShape(RoundedRectangle(cornerRadius:8))
                .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(MeetingStyle.border,lineWidth:0.8))
        case .prose:
            Text(inline(block.text)).fixedSize(horizontal:false,vertical:true)
        }
    }
}
