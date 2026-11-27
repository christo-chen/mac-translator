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
struct ChineseQueryResults: View {
    @ObservedObject var model: QueryModel
    var body: some View {
        if !model.chineseCandidates.isEmpty {
            VStack(alignment: .leading,spacing: Theme.compact) {
                SectionLabel("英文对应词")
                ChineseWordRows(entries: model.chineseCandidates,identifierPrefix: "query.zh.candidate",open: model.openDetail)
            }.padding(Theme.padding)
        }
        if let oxford = model.oxford {
            SectionLabel("牛津汉英").padding(Theme.padding)
            ChineseOxfordView(raw: oxford).resultFrame("query.oxford.content").padding(Theme.padding).resultFrame("query.oxford.section").accessibilityElement(children: .combine)
                .accessibilityLabel(ChineseOxfordFormatter.entry(oxford).accessibilityText)
                #if DEBUG
                .accessibilityIdentifier("query.oxford")
                #endif

        }
        if model.oxford == nil && !model.cedictEntries.isEmpty {
            VStack(alignment: .leading,spacing: Theme.compact) {
                SectionLabel("汉英释义")
                CEDICTView(entries: model.cedictEntries,collected: model.cedictWords,identifier: "query.cedict",open: model.openDetail)
                if !model.allDictionariesAvailable { OpenDictionaryHint(open: { model.openDictionarySettings?() }) }
            }.padding(Theme.padding)
        }
        if !model.chineseCandidates.isEmpty || model.oxford != nil || !model.cedictEntries.isEmpty {
            BrutalCellRow(count: 3) { index in
                if index == 0 { Button { model.favoriteCurrent() } label: { Text("☆ 收藏").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()) }
                else if index == 1 { Button { model.askAI?(TextRouter.normalize(model.text)) } label: { Text("问 AI").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()) }
                else { CopyEntryButton(identity: model.text,identifier: "query.copy",text: { model.copyText }) }
            }
        }
        if model.chineseCandidates.isEmpty && model.oxford == nil && model.cedictEntries.isEmpty && !model.status.isEmpty {
            Text(model.status).foregroundStyle(Theme.muted).padding(Theme.padding)
                #if DEBUG
                .accessibilityIdentifier("query.status")
                #endif
        }
    }
}
