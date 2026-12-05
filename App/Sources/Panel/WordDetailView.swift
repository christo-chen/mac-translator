import SwiftUI

struct WordDetailView<Head: View>: View {
    @ObservedObject var model: QueryModel
    @ObservedObject var detail: WordDetailModel
    let head: Head
    var body: some View {
        VStack(alignment: .leading,spacing: 0) {
            HStack {
                Button { model.back() } label: { Text("← 返回").padding(Theme.compact) }.buttonStyle(BrutalButtonStyle())
                    .detailID("back")
                Spacer(minLength: 4)
                Text(detail.term).font(Theme.mono(Theme.caption)).lineLimit(1).padding(.trailing,Theme.padding)
            }
            BrutalRule()
            head
            if !detail.notice.isEmpty { MutedText(detail.notice).padding(Theme.padding) }
            #if !APP_STORE
            if detail.missingDictionaries.count == 3 && !detail.hasOpenContent { hints(SystemDictionaryKind.allCases) }
            #endif
            if detail.isChinese {
                VStack(alignment: .leading,spacing: 0) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(detail.term).resultCopy(detail.term).font(Theme.font(Theme.word,weight: .bold)).detailID("head")
                        #if !APP_STORE
                        if BuildCapabilities.systemDictionary, let raw = detail.oxford { Text(ChineseOxfordFormatter.entry(raw).pinyin).font(Theme.mono(Theme.shortcut)).foregroundStyle(Theme.muted) }
                        #endif
                    }.padding(Theme.padding)
                    BrutalCellRow(count: 3) { index in
                        if index == 0 { Button { model.favoriteCurrent() } label: { Text("☆ 收藏").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()) }
                        else if index == 1 { Button { model.askAI?(detail.term) } label: { Text("问 AI").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()) }
                        else { CopyEntryButton(identity: detail.term,identifier: "query.detail.copy",text: { model.copyText }) }
                    }
                    ai
                    if !detail.chineseWords.isEmpty {
                        section("英文对应词") { ChineseWordRows(entries: detail.chineseWords,identifierPrefix: "query.detail.zh.candidate",open: model.openDetail) }
                    }
                    #if !APP_STORE
                    if BuildCapabilities.systemDictionary, detail.oxfordLookup != nil { section("牛津汉英") { OxfordRecordsView(entries: detail.oxfordPresentation,chinese: true).id(detail.presentationRevision) }.detailContainer("oxford") }
                    else if detail.usesCEDICT { section("汉英释义") { CEDICTView(entries: detail.cedictEntries,collected: detail.cedictWords,identifier: "query.detail.cedict",open: model.openDetail) } }
                    else { hints([.bilingual]) }
                    #else
                    if detail.usesCEDICT { section("汉英释义") { CEDICTView(entries: detail.cedictEntries,collected: detail.cedictWords,identifier: "query.detail.cedict",open: model.openDetail) } }
                    #endif
                }.detailContainer("zh")
            } else if detail.isPhrase {
                if !detail.examples.isEmpty {
                    section("离线例句") {
                        ForEach(Array(detail.examples.enumerated()),id: \.offset) { _,example in Text(example).resultCopy(example).textSelection(.enabled) }
                    }.detailContainer("examples")
                }
                #if !APP_STORE
                hints([.bilingual])
                #endif
                ai
                if !detail.coreWords.isEmpty {
                    HStack(alignment: .firstTextBaseline,spacing: 4) {
                        Text("核心词：").font(Theme.mono(Theme.caption))
                        ForEach(Array(detail.coreWords.enumerated()),id: \.offset) { index,word in
                            if index > 0 { Text("·") }
                            Button { model.openDetail(word) } label: { Text(word).underline() }
                                 .buttonStyle(BrutalButtonStyle()).resultCopy(word).detailID("core.\(word)")
                        }
                    }.padding(Theme.padding).frame(maxWidth: .infinity,alignment: .leading)
                }
            } else {
                #if !APP_STORE
                if BuildCapabilities.systemDictionary, detail.oxfordLookup != nil {
                    section("牛津词典详解") { OxfordRecordsView(entries: detail.oxfordPresentation,chinese: false).id(detail.presentationRevision) }.detailContainer("oxford")
                }
                else { hints([.bilingual]) }
                #endif
                let forms = (model.result.lemmas + model.result.entries).map(\.formsDescription).filter { !$0.isEmpty }
                if !forms.isEmpty { section("词形变化") { Text(forms.joined(separator: "\n")).resultCopy(forms.joined(separator: "\n")).textSelection(.enabled) }.detailContainer("forms") }
                if !detail.phrases.isEmpty {
                    section("常用短语") {
                        CommonPhraseRows(entries: detail.phrases,open: model.openDetail)
                    }
                }
                if !detail.english.isEmpty {
                    ExpandRow("英英释义") {
                        EnglishDefinitionParts(parts: detail.english,wordnet: detail.englishUsesWordNet)
                    }.detailContainer("english")
                }
                #if !APP_STORE
                if detail.english.isEmpty { hints([.english]) }
                #endif
                if !detail.synonyms.isEmpty {
                    section("同义词") {
                        ForEach(Array(detail.synonyms.enumerated()),id: \.offset) { index,group in
                            if index > 0 { BrutalRule(thin: true) }
                            Text(group.sense).resultCopy(group.sense).font(Theme.font(Theme.caption)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.tail)
                            SynonymFlow(spacing: 3) {
                                ForEach(Array(group.words.enumerated()),id: \.offset) { wordIndex,word in
                                    HStack(spacing: 0) {
                                        if wordIndex > 0 { Text("· ").foregroundStyle(Theme.muted).accessibilityHidden(true) }
                                        Button { model.openDetail(word) } label: { Text(word).underline() }
                                             .buttonStyle(BrutalButtonStyle()).resultCopy(word).detailID("synonym.\(word)")
                                    }
                                }
                            }.detailContainer("synonyms.group.\(index)")
                        }
                        if detail.synonymsUseWordNet { DictionarySource(name: "Open English WordNet",identifier: "query.detail.synonyms.source") }
                    }.detailContainer("synonyms")
                }
                #if !APP_STORE
                if detail.synonyms.isEmpty { hints([.thesaurus]) }
                #endif
                ai
            }
            #if !APP_STORE
            if detail.hasOpenContent && !detail.allDictionariesAvailable { OpenDictionaryHint(open: { model.openDictionarySettings?() }).padding(.horizontal,Theme.padding) }
            #endif
        }.detailContainer("").environment(\.wholeEntryCopy,model.copyText)
            .onAppear { rendered() }
            .onChange(of: detail.offlineRevision) { _,_ in rendered() }
            .onChange(of: detail.aiRevision) { _,_ in rendered() }
    }
    #if !APP_STORE
    private func hints(_ kinds: [SystemDictionaryKind]) -> some View {
        DictionaryHints(missing: detail.hasOpenContent ? [] : kinds.count == 3 ? kinds : detail.missingDictionaries.count == 3 ? [] : kinds.filter { detail.missingDictionaries.contains($0) },open: { model.openDictionarySettings?() })
    }
    #endif
    private func rendered() {
        let offlineRevision = detail.offlineRevision,aiRevision = detail.aiRevision
        DispatchQueue.main.async {
            detail.offlineDidRender(revision: offlineRevision,flush: model.rendered)
            detail.aiDidRender(revision: aiRevision,flush: model.rendered)
        }
    }
    private var ai: some View {
        section(detail.isChinese ? "AI 选词辨析" : detail.isPhrase ? "AI 补充" : "AI 讲解") {
            if !detail.aiText.isEmpty { Text(AttributedString(MarkdownPresentation.render(detail.aiText))).resultCopy(detail.aiText).textSelection(.enabled).lineSpacing(Theme.lineSpacing(Theme.body)).detailID("ai.text") }
            if !detail.aiStatus.isEmpty { MutedText(detail.aiStatus).resultCopy(detail.aiStatus).textSelection(.enabled) }
            #if APP_STORE
            ConsentReviewButton(message: detail.aiStatus, onAgreement: detail.explain)
            #endif
            if detail.needsKey {
                Button { model.openSettings?() } label: { Text("打开设置").padding(Theme.compact) }.buttonStyle(BrutalButtonStyle(bordered: true))
            }
            if detail.aiRetry || detail.aiText.isEmpty {
                Button { detail.explain() } label: { Text(detail.aiRetry ? "重试" : "AI 讲解").padding(Theme.compact) }
                    .buttonStyle(BrutalButtonStyle(bordered: true)).disabled(detail.aiLoading).detailID("aiButton")
            }
        }.detailContainer("ai")
    }
    private func section<Content: View>(_ title: String,@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading,spacing: Theme.compact) {
            BrutalRule()
            SectionLabel(title)
            content()
        }.padding(Theme.padding).frame(maxWidth: .infinity,alignment: .leading)
    }
}
/// Keep a usable meaning column even when a phrase itself is unusually long.
struct CommonPhraseColumns: Layout {
    private func widths(_ views: Subviews,_ width: CGFloat) -> (CGFloat,CGFloat) {
        guard views.count == 2 else { return (width,0) }
        let meaning = min(90,min(width*0.35,views[1].sizeThatFits(.unspecified).width))
        let left = min(views[0].sizeThatFits(.unspecified).width,max(0,width-Theme.compact-meaning))
        return (left,max(0,width-Theme.compact-left))
    }
    func sizeThatFits(proposal: ProposedViewSize,subviews: Subviews,cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? PanelGeometry.width-Theme.padding*2,height: 30)
    }
    func placeSubviews(in bounds: CGRect,proposal: ProposedViewSize,subviews: Subviews,cache: inout ()) {
        guard subviews.count == 2 else { return }
        let (left,right) = widths(subviews,bounds.width)
        subviews[0].place(at: CGPoint(x: bounds.minX,y: bounds.midY),anchor: .leading,proposal: ProposedViewSize(width: left,height: bounds.height))
        subviews[1].place(at: CGPoint(x: bounds.minX+left+Theme.compact,y: bounds.midY),anchor: .leading,proposal: ProposedViewSize(width: right,height: bounds.height))
    }
}
struct CommonPhraseRows: View {
    let entries: [DictionaryEntry]
    var open: (String) -> Void
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(entries.enumerated()),id: \.offset) { index,entry in
                if index > 0 { BrutalRule(thin: true) }
                Button { open(entry.word) } label: {
                    CommonPhraseColumns() {
                        Text(entry.word).font(Theme.font(Theme.body,weight: .bold)).lineLimit(1).truncationMode(.tail).resultFrame("phrase.title."+entry.word)
                        Text(DictionaryPresentation.firstMeaning(entry.displayDefinition)).font(Theme.font(Theme.caption)).foregroundStyle(Theme.muted).lineLimit(1).truncationMode(.tail).frame(maxWidth: .infinity,alignment: .trailing).resultFrame("phrase.meaning."+entry.word)
                    }.resultFrame("phrase."+entry.word).frame(maxWidth: .infinity,minHeight: 30,maxHeight: 30,alignment: .leading)
                }.buttonStyle(BrutalButtonStyle()).resultCopy(entry.word+" "+entry.displayDefinition).detailID("phrase.\(index)")
            }
        }
    }
}

private extension View {
    @ViewBuilder func detailContainer(_ suffix: String) -> some View {
        #if DEBUG
        self.resultFrame("detail."+suffix).accessibilityElement(children: .contain).accessibilityIdentifier("query.detail" + (suffix.isEmpty ? "" : "." + suffix))
        #else
        self.accessibilityElement(children: .contain)
        #endif
    }
    @ViewBuilder func detailID(_ suffix: String) -> some View {
        #if DEBUG
        self.accessibilityIdentifier("query.detail" + (suffix.isEmpty ? "" : "." + suffix))
        #else
        self
        #endif
    }
}

/// Each synonym is an indivisible clickable item; wrap at the panel's available width.
struct SynonymFlow: Layout {
    var spacing: CGFloat = 3
    private func positions(_ subviews: Subviews,width: CGFloat) -> ([CGPoint],CGSize) {
        var points: [CGPoint] = [], x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, used: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width,height: nil))
            if x > 0 && x+size.width > width { x = 0; y += rowHeight+spacing; rowHeight = 0 }
            points.append(CGPoint(x: x,y: y)); used = max(used,x+size.width)
            x += size.width+spacing; rowHeight = max(rowHeight,size.height)
        }
        return (points,CGSize(width: used,height: y+rowHeight))
    }
    func sizeThatFits(proposal: ProposedViewSize,subviews: Subviews,cache: inout ()) -> CGSize {
        positions(subviews,width: proposal.width ?? PanelGeometry.width).1
    }
    func placeSubviews(in bounds: CGRect,proposal: ProposedViewSize,subviews: Subviews,cache: inout ()) {
        let points = positions(subviews,width: bounds.width).0
        for (index,view) in subviews.enumerated() {
            let size = view.sizeThatFits(ProposedViewSize(width: bounds.width,height: nil))
            view.place(at: CGPoint(x: bounds.minX+points[index].x,y: bounds.minY+points[index].y),proposal: ProposedViewSize(size))
        }
    }
}
