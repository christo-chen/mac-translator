import SwiftUI

struct ChineseWordRows: View {
    let entries: [DictionaryEntry]
    let identifierPrefix: String
    var open: (String) -> Void
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(entries.enumerated()),id: \.offset) { index,entry in
                if index > 0 { BrutalRule(thin: true) }
                Button { open(entry.word) } label: {
                    HStack(spacing: Theme.compact) {
                        Text(entry.word).font(Theme.font(Theme.body,weight: .bold)).fixedSize(horizontal: true,vertical: false).layoutPriority(1)
                        Text(DictionaryPresentation.reverseMeaning(entry)).font(Theme.font(Theme.caption)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity,alignment: .trailing)
                    }.frame(maxWidth: .infinity,minHeight: 30,maxHeight: 30,alignment: .leading)
                }.buttonStyle(BrutalButtonStyle()).resultCopy(entry.word+" "+DictionaryPresentation.reverseMeaning(entry))
                    #if DEBUG
                    .accessibilityIdentifier(identifierPrefix+".\(index)")
                    #endif
            }
        }
    }
}
#if !APP_STORE
struct ChineseOxfordView: View {
    let raw: String
    var exampleLimit = OxfordFormatter.examplesPerSense
    var showHeader = true
    var body: some View {
        let entry = ChineseOxfordFormatter.entry(raw,exampleLimit: exampleLimit)
        VStack(alignment: .leading,spacing: 6) {
            if showHeader {
                HStack(alignment: .firstTextBaseline) {
                    Text(entry.headword).resultCopy(entry.headword).font(Theme.font(Theme.body,weight: .bold))
                    Text(entry.pinyin).resultCopy(entry.pinyin).font(Theme.mono(Theme.shortcut)).foregroundStyle(Theme.muted)
                }
            }
            ForEach(Array(entry.blocks.enumerated()),id: \.offset) { _,block in
                switch block {
                case .part(let part): InverseTag(part).padding(.top,6)
                case .sense(let number,let text):
                    HStack(alignment: .firstTextBaseline,spacing: 8) {
                        if !number.isEmpty { Text(number).font(Theme.mono(Theme.body)) }
                        Text(englishEmphasis(text)).resultCopy(text).fixedSize(horizontal: false,vertical: true)
                    }
                case .example(let text):
                    Text("▸ "+text).resultCopy(text).font(Theme.font(Theme.shortcut)).foregroundStyle(Theme.muted).fixedSize(horizontal: false,vertical: true).padding(.leading,22)
                case .more(let count): Text("另有 \(count) 条例句").font(Theme.mono(Theme.caption)).foregroundStyle(Theme.muted).padding(.leading,22)
                case .pronunciation(let text),.text(let text): Text(text).resultCopy(text)
                }
            }
        }
    }
    private func englishEmphasis(_ text: String) -> AttributedString {
        let value = NSMutableAttributedString(string: text,attributes: [.font:NSFont.systemFont(ofSize: Theme.body)])
        let pattern = try! NSRegularExpression(pattern: "[A-Za-z][A-Za-z0-9 ’'.,/–-]*")
        for match in pattern.matches(in: text,range: NSRange(location: 0,length: value.length)) { value.addAttribute(.font,value: NSFont.systemFont(ofSize: Theme.body,weight: .bold),range: match.range) }
        return AttributedString(value)
    }
}
/// Detail-only Oxford rendering. Each part owns its expansion state, scoped to
/// the current detail presentation identity rather than persisted preferences.
@MainActor final class OxfordDetailExpansion: ObservableObject {
    @Published var values: Set<String>
    init(_ values: Set<String> = []) { self.values = values }
    func toggle(_ key: String) { if values.contains(key) { values.remove(key) } else { values.insert(key) } }
}
struct OxfordRecordsView: View {
    let entries: [OxfordRecordPresentation.Entry]
    let chinese: Bool
    @StateObject private var expansion: OxfordDetailExpansion
    init(entries: [OxfordRecordPresentation.Entry],chinese: Bool,expandedInitially: Bool = false) {
        self.entries = entries; self.chinese = chinese
        _expansion = StateObject(wrappedValue: OxfordDetailExpansion(expandedInitially ? Set(entries.flatMap { $0.parts.map(\.id) }+OxfordEnglishSections.Kind.allCases.map { "supplement."+$0.rawValue }) : []))
    }
    var body: some View {
        VStack(alignment: .leading,spacing: Theme.padding) {
            ForEach(Array(entries.enumerated()).filter { !$0.element.parts.isEmpty || $0.element.fallbackRaw != nil },id: \.element.id) { index,entry in
                VStack(alignment: .leading,spacing: Theme.compact) {
                    if let raw = entry.fallbackRaw {
                        Text(raw).resultCopy(raw).fixedSize(horizontal: false,vertical: true)
                    } else {
                        HStack(alignment: .firstTextBaseline,spacing: Theme.compact) {
                            Text(entry.headword).resultCopy(entry.headword).font(Theme.font(Theme.body,weight: .bold))
                            Text(entry.pronunciation).resultCopy(entry.pronunciation).font(Theme.mono(Theme.shortcut)).foregroundStyle(Theme.muted)
                            if !entry.forms.isEmpty {
                                Text(entry.forms).resultCopy(entry.forms).font(Theme.mono(Theme.caption)).foregroundStyle(Theme.muted)
                                    .multilineTextAlignment(.trailing).frame(maxWidth: .infinity,alignment: .trailing)
                                    .fixedSize(horizontal: false,vertical: true).resultFrame("oxford.forms."+entry.id)
                            }
                        }
                        ForEach(entry.parts) { part in
                            VStack(alignment: .leading,spacing: 6) {
                                InverseTag(part.name).padding(.top,6)
                                if !part.forms.isEmpty { Text(part.forms).resultCopy(part.forms).font(Theme.mono(Theme.caption)).foregroundStyle(Theme.muted) }
                                ForEach(Array(part.visibleSenses(expanded: expansion.values.contains(part.id)).enumerated()),id: \.offset) { _,sense in
                                    if !sense.primary.isEmpty {
                                        HStack(alignment: .firstTextBaseline,spacing: 8) {
                                            if !sense.number.isEmpty { Text(sense.number).font(Theme.mono(Theme.body)) }
                                            Text(meaning(sense)).resultCopy(sense.raw).fixedSize(horizontal: false,vertical: true)
                                        }
                                    }
                                    ForEach(Array(sense.examples.enumerated()),id: \.offset) { _,example in
                                        Text("▸ "+example).resultCopy(example).font(Theme.font(Theme.shortcut)).foregroundStyle(Theme.muted)
                                            .fixedSize(horizontal: false,vertical: true).padding(.leading,22)
                                    }
                                }
                                if let title = part.buttonTitle(expanded: expansion.values.contains(part.id)) {
                                    Button {
                                        expansion.toggle(part.id)
                                    } label: { Text(title).font(Theme.mono(Theme.caption)).padding(.vertical,Theme.compact) }
                                        .buttonStyle(BrutalButtonStyle())
                                        #if DEBUG
                                        .accessibilityIdentifier("query.detail.oxford.part."+part.id+".toggle")
                                        #endif
                                }
                            }.accessibilityElement(children: .contain)
                        }
                    }
                }.accessibilityElement(children: .contain)
                #if DEBUG
                .accessibilityIdentifier("query.oxford.record.\(index)")
                #endif
            }
            if !chinese {
                ForEach(OxfordEnglishSections.Kind.allCases,id: \.rawValue) { kind in
                    let rows = entries.flatMap(\.supplements).filter { $0.kind == kind }
                    if !rows.isEmpty {
                        let key = "supplement."+kind.rawValue
                        VStack(alignment: .leading,spacing: Theme.compact) {
                            Button { expansion.toggle(key) } label: {
                                HStack {
                                    Text(kind.title+"（\(rows.count) 个）").font(Theme.font(Theme.caption,weight: .bold))
                                    Spacer()
                                    Text(expansion.values.contains(key) ? "−" : "+").font(Theme.mono(Theme.caption))
                                }.padding(Theme.compact)
                            }.buttonStyle(BrutalButtonStyle())
                            #if DEBUG
                            .accessibilityIdentifier("query.detail.oxford."+kind.rawValue+".toggle")
                            #endif
                            if expansion.values.contains(key) {
                                ForEach(rows) { row in
                                    if let summary = row.summary {
                                        Text("\(Text(row.headword).bold())　\(summary)\(Text(row.notes.isEmpty ? "" : "　"+row.notes).font(Theme.font(Theme.caption)).foregroundColor(Theme.muted))")
                                            .resultCopy(row.original).fixedSize(horizontal: false,vertical: true)
                                    } else if !row.headword.isEmpty,row.fallbackText.hasPrefix(row.headword) {
                                        Text("\(Text(row.headword).bold())\(String(row.fallbackText.dropFirst(row.headword.count)))")
                                            .resultCopy(row.original).fixedSize(horizontal: false,vertical: true)
                                    } else {
                                        Text(row.fallbackText).resultCopy(row.original).fixedSize(horizontal: false,vertical: true)
                                    }
                                }
                            }
                        }.padding(.leading,Theme.compact).accessibilityElement(children: .contain)
                    }
                }
            }
        }.textSelection(.enabled).frame(maxWidth: .infinity,alignment: .leading)
    }
    private func meaning(_ sense: OxfordRecordPresentation.Sense) -> AttributedString {
        if chinese {
            let text = NSMutableAttributedString(string: sense.primary,attributes: [.font:NSFont.systemFont(ofSize: Theme.body)])
            let pattern = try! NSRegularExpression(pattern: "[A-Za-z][A-Za-z0-9 ’'.,/–-]*")
            for match in pattern.matches(in: sense.primary,range: NSRange(location: 0,length: text.length)) {
                text.addAttribute(.font,value: NSFont.systemFont(ofSize: Theme.body,weight: .bold),range: match.range)
            }
            return AttributedString(text)
        }
        var result = AttributedString(sense.primary)
        result.font = Theme.font(Theme.body,weight: sense.styled ? .bold : .regular)
        if !sense.annotations.isEmpty {
            var note = AttributedString(" "+sense.annotations)
            note.font = Theme.font(Theme.shortcut); note.foregroundColor = Theme.muted
            result += note
        }
        return result
    }
}
#endif
struct ChineseQueryResults: View {
    @ObservedObject var model: QueryModel
    var body: some View {
        if !model.chineseCandidates.isEmpty {
            VStack(alignment: .leading,spacing: Theme.compact) {
                SectionLabel("英文对应词")
                ChineseWordRows(entries: model.chineseCandidates,identifierPrefix: "query.zh.candidate",open: model.openDetail)
            }.padding(Theme.padding)
        }
        if !model.cedictEntries.isEmpty {
            VStack(alignment: .leading,spacing: Theme.compact) {
                SectionLabel("汉英释义")
                CEDICTView(entries: model.cedictEntries,collected: model.cedictWords,identifier: "query.cedict",open: model.openDetail)
                #if !APP_STORE
                if !model.allDictionariesAvailable { OpenDictionaryHint(open: { model.openDictionarySettings?() }) }
                #endif
            }.padding(Theme.padding)
        }
        if !model.chineseCandidates.isEmpty || !model.cedictEntries.isEmpty {
            BrutalCellRow(count: 3) { index in
                if index == 0 { Button { model.favoriteCurrent() } label: { Text("☆ 收藏").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()) }
                else if index == 1 { Button { model.askAI?(TextRouter.normalize(model.text)) } label: { Text("问 AI").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()) }
                else { CopyEntryButton(identity: model.text,identifier: "query.copy",text: { model.copyText }) }
            }
        }
        if model.chineseCandidates.isEmpty && model.cedictEntries.isEmpty && !model.status.isEmpty {
            Text(model.status).foregroundStyle(Theme.muted).padding(Theme.padding)
                #if DEBUG
                .accessibilityIdentifier("query.status")
                #endif
        }
    }
}
