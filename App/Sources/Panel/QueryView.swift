import SwiftUI
import AppKit

enum QueryPanelKind { case menu, result }
struct PanelActions {
    var selection: (Bool) -> Void = { _ in }
    var screenshot: () -> Void = {}
    var textTranslation: () -> Void = {}
    var document: () -> Void = {}
    var liveCaption: () -> Void = {}
    var wordbook: () -> Void = {}
    var mainWindow: () -> Void = {}
    var settings: () -> Void = {}
    var quit: () -> Void = {}
}
@MainActor final class PanelPresentation: ObservableObject { @Published var maxHeight: CGFloat = PanelGeometry.maximumHeight; @Published var bodyHeight: CGFloat = 80 }
private struct NaturalHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat,nextValue: () -> CGFloat) { value = max(value,nextValue()) }
}
private struct SurfaceHeight: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat,nextValue: () -> CGFloat) { value = max(value,nextValue()) }
}
struct QueryView: View {
    @ObservedObject var model: QueryModel
    @ObservedObject var preferences: PanelPreferences
    @ObservedObject var presentation: PanelPresentation
    @ObservedObject var overview: PanelOverview
    #if APP_STORE
    @ObservedObject private var consent = AIConsent.shared
    private var fundingReady: Bool { !consent.presenting && (consent.accepted || consent.declined) }
    #else
    private var fundingReady: Bool { true }
    #endif
    @ObservedObject var updates: UpdateModel = .disabled()
    let kind: QueryPanelKind
    var actions: PanelActions
    var hide: () -> Void
    var resized: (CGFloat) -> Void
    @StateObject private var visual = BrutalInteraction()
    private var features: Bool { kind == .menu && PanelContentState.resolve(input: model.text) == .features }
    var body: some View {
        VStack(spacing: 0) {
            searchRow
            ScrollView {
                VStack(spacing: 0) {
                    #if !APP_STORE
                    if BuildCapabilities.checksUpdates,features,model.detail == nil,let release = updates.banner {
                        HStack(spacing: 4) {
                            Text("发现新版本 "+release.version).accessibilityIdentifier("updates.banner")
                            Text("·")
                            Button("前往下载") { if updates.configuration.safeDownload(release.url) { NSWorkspace.shared.open(release.url) } }.accessibilityIdentifier("updates.download")
                            Text("·")
                            Button("忽略此版本") { updates.ignore() }.accessibilityIdentifier("updates.ignore")
                        }.font(Theme.font(Theme.caption)).buttonStyle(BrutalButtonStyle()).padding(Theme.compact).frame(maxWidth: .infinity,alignment: .leading)
                    }
                    #endif
                    if features && fundingReady && model.showFundingNotice && !preferences.values.aiFundingHandled {
                        FundingNotice(acknowledge: { preferences.acknowledgeFunding() },settings: { preferences.acknowledgeFunding();actions.settings() })
                    }
                    #if !APP_STORE
                    if BuildCapabilities.dictionaryGuide,DictionaryRecommendationPolicy.shouldShow(kind: kind,allowed: model.showDictionaryRecommendation,states: model.dictionaryStates,handled: preferences.values.oxfordGuideHandled,empty: features && model.detail == nil) {
                        DictionaryRecommendation(preferences: preferences,open: { model.openDictionarySettings?() })
                    }
                    #endif
                    if features { featureArea } else { QueryResultsView(model: model) }
                }.frame(maxWidth: .infinity).fixedSize(horizontal: false,vertical: true)
                    .background(GeometryReader { geometry in Color.clear.preference(key: NaturalHeight.self,value: geometry.size.height) })
            }.frame(height: min(max(32,presentation.bodyHeight),max(32,presentation.maxHeight-Theme.searchHeight-Theme.border*2)))
                .onPreferenceChange(NaturalHeight.self) { if abs(presentation.bodyHeight-$0)>0.5 { presentation.bodyHeight = $0 } }
        }.padding(Theme.border).frame(width: PanelGeometry.width).fixedSize(horizontal: false,vertical: true)
            .font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).background(Theme.paper)
            .overlay { Rectangle().strokeBorder(Theme.ink,lineWidth: Theme.border).allowsHitTesting(false) }
            .background(GeometryReader { geometry in Color.clear.preference(key: SurfaceHeight.self,value: geometry.size.height) })
            .onPreferenceChange(SurfaceHeight.self,perform: resized)
            .onChange(of: model.text) { _,text in if TextRouter.normalize(text).isEmpty { overview.refresh() } }
            .onChange(of: model.localRevision) { _,revision in DispatchQueue.main.async { model.localDidRender(revision: revision) } }
            .onChange(of: model.cacheRevision) { _,revision in DispatchQueue.main.async { model.cacheDidRender(revision: revision) } }
    }
    private var searchRow: some View {
        HStack(spacing: 6) {
            Text("译").font(Theme.mono(Theme.mark,weight: .bold)).foregroundStyle(Theme.paper).frame(width: 34,height: 34).background(Theme.ink).accessibilityHidden(true)
            SearchField(model: model,placeholder: "输入单词，或粘贴一句话",focusChanged: { visual.focused = $0 },hide: hide)
                .frame(height: 32).padding(.horizontal,3)
                .overlay { if visual.focused { Rectangle().strokeBorder(Theme.accent,lineWidth: Theme.border).allowsHitTesting(false) } }
            if !model.text.isEmpty {
                Button { model.text = ""; model.ocrOriginal = nil; model.changed() } label: { Text("清空 ✕").font(Theme.mono(Theme.caption)).padding(.horizontal,4).frame(height: 34) }
                    .buttonStyle(BrutalButtonStyle())
                    #if DEBUG
                    .accessibilityIdentifier("query.clear")
                    #endif
            } else { Text("⌥Z").font(Theme.mono(Theme.caption)).foregroundStyle(Theme.muted) }
        }.padding(.horizontal,6).frame(height: Theme.searchHeight).overlay(alignment: .bottom) { BrutalRule() }
    }
    private var featureArea: some View {
        VStack(spacing: 0) {
            BrutalCellRow(count: 2) { index in
                if index == 0 { Button(action: actions.screenshot) { featureCell("截图翻译","框选屏幕上的字","⌥S") }.buttonStyle(BrutalButtonStyle()).accessibilityIdentifier("panel.screenshot") }
                else { Button(action: actions.textTranslation) { featureCell("长文翻译","整段粘贴进去","") }.buttonStyle(BrutalButtonStyle()).accessibilityIdentifier("panel.textTranslation") }
            }
            BrutalCellRow(count: 2) { index in
                if index == 0 { Button(action: actions.document) { featureCell("文档翻译","逐段对照与导出","") }.buttonStyle(BrutalButtonStyle()).accessibilityIdentifier("panel.document") }
                else { Button(action: actions.liveCaption) { featureCell("同传字幕","电脑声音或麦克风","⌥T") }.buttonStyle(BrutalButtonStyle()).accessibilityIdentifier("panel.liveCaption") }
            }.padding(.top,-Theme.border)
            SectionLabel("最近查过 · 点一下重新看").padding(.horizontal,Theme.padding).padding(.vertical,Theme.compact).frame(maxWidth: .infinity,alignment: .leading)
            if overview.recent.isEmpty {
                MutedText("查过的词会出现在这里").padding(Theme.padding).frame(maxWidth: .infinity,alignment: .leading)
            } else {
                ForEach(Array(overview.recent.enumerated()),id: \.element.id) { index,record in
                    if index > 0 { BrutalRule(thin: true) }
                    Button { model.receive(record.text) } label: {
                        HStack(spacing: Theme.compact) {
                            Text(record.text).font(Theme.font(Theme.body)).lineLimit(1).frame(width: 118,alignment: .leading)
                            MutedText(DictionaryPresentation.recentSummary(record)).lineLimit(1).frame(maxWidth: .infinity,alignment: .trailing)
                        }.padding(.horizontal,Theme.padding).frame(minHeight: Theme.recentHeight)
                    }.buttonStyle(BrutalButtonStyle()).resultCopy(record.text+" "+record.result).environment(\.wholeEntryCopy,record.text+"\n"+record.result)
                        #if DEBUG
                        .accessibilityIdentifier("panel.recent.\(index)")
                        #endif
                }
            }
            BrutalRule()
            if BuildCapabilities.automaticSelection {
                switchRow("划词","选中文字后旁边出现翻译按钮",isOn: Binding(get: { preferences.values.selectionEnabled },set: actions.selection),identifier: "panel.selection")
                BrutalRule(thin: true)
            }
            switchRow("置顶","点别处时面板不收起",isOn: Binding(get: { preferences.values.pinned },set: { preferences.setPinned($0) }),identifier: "panel.pin")
            BrutalCellRow(count: 4) { index in
                if index == 0 { footer("历史",identifier: "panel.action.macwindow",action: actions.mainWindow) }
                else if index == 1 { footer("单词本",identifier: "panel.wordbook",action: actions.wordbook) }
                else if index == 2 { footer("设置",identifier: "panel.action.gearshape",action: actions.settings) }
                else { footer("退出",identifier: "panel.action.power",action: actions.quit) }
            }
            if !preferences.notice.isEmpty { MutedText(preferences.notice).padding(Theme.padding) }
        }
    }
    private func featureCell(_ title: String,_ description: String,_ shortcut: String) -> some View {
        VStack(alignment: .leading,spacing: 5) {
            Text(title).font(Theme.font(Theme.body,weight: .bold))
            MutedText(description).lineLimit(1)
            Text(shortcut.isEmpty ? " " : shortcut).font(Theme.mono(Theme.caption))
        }.padding(.horizontal,Theme.compact).frame(maxWidth: .infinity,minHeight: Theme.featureHeight,alignment: .leading)
    }
    private func switchRow(_ title: String,_ description: String,isOn: Binding<Bool>,identifier: String) -> some View {
        HStack(spacing: 8) {
            Text(title).font(Theme.font(Theme.control,weight: .bold)).frame(width: 32,alignment: .leading)
            MutedText(description).frame(maxWidth: .infinity,alignment: .leading)
            SegmentedSwitch(title: title,isOn: isOn)
                #if DEBUG
                .accessibilityIdentifier(identifier)
                #endif
        }.padding(.horizontal,Theme.padding).padding(.vertical,Theme.compact)
    }
    private func footer(_ title: String,identifier: String,action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(title).font(Theme.mono(Theme.shortcut)).brutalCellLabel() }.buttonStyle(BrutalButtonStyle())
            #if DEBUG
            .accessibilityIdentifier(identifier)
            #endif
    }
}

struct FundingNotice: View {
    var acknowledge: () -> Void
    var settings: () -> Void
    var body: some View {
        VStack(alignment: .leading,spacing: Theme.compact) {
            Text(AIFundingText.chinese).font(Theme.font(Theme.caption)).fixedSize(horizontal: false,vertical: true).accessibilityIdentifier("ai.funding.chinese")
            Text(AIFundingText.english).font(Theme.font(Theme.caption)).foregroundStyle(Theme.muted).fixedSize(horizontal: false,vertical: true).accessibilityIdentifier("ai.funding.english")
            BrutalCellRow(count: 2) { index in
                if index == 0 { Button(action: acknowledge) { Text("知道了").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()).accessibilityIdentifier("ai.funding.acknowledge") }
                else { Button(action: settings) { Text("去设置").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()).accessibilityIdentifier("ai.funding.settings") }
            }.font(Theme.font(Theme.caption))
        }.padding(Theme.padding).frame(maxWidth: .infinity,alignment: .leading).accessibilityElement(children: .contain).accessibilityIdentifier("ai.funding")
        BrutalRule()
    }
}
struct QueryResultsView: View {
    @ObservedObject var model: QueryModel
    @FocusState private var ocrFocused: Bool
    private var translating: Bool { TextRouter.route(model.text) == .translation || !model.sourceLabel.isEmpty || !model.translation.isEmpty || model.isLoading || model.canRetry }
    var body: some View {
        VStack(alignment: .leading,spacing: 0) {
            if let detail = model.detail {
                WordDetailView(model: model,detail: detail,head: VStack(spacing: 0) {
                    ForEach(model.result.lemmas + model.result.entries) { entry in entryView(entry,headOnly: true) }
                    if model.result.isEmpty && !detail.isChinese { WordNetOnlyResult(model: model,headOnly: true) }
                }).id(detail.id)
            } else {
                if model.ocrOriginal != nil { ocrSource }
                if !model.candidates.isEmpty { candidates }
                if let snapshot = model.savedSnapshot {
                    SectionLabel("保存的结果").padding(Theme.padding)
                    Text(snapshot).resultCopy(snapshot).textSelection(.enabled).padding(Theme.padding)
                    BrutalRule()
                }
                if !translating && !model.result.isEmpty && !model.status.isEmpty {
                    Text(model.status).font(Theme.font(Theme.caption)).foregroundStyle(Theme.muted).padding(Theme.padding)
                        #if DEBUG
                        .accessibilityIdentifier("query.status")
                        #endif
                }
                if translating { translationResult }
                else if !model.result.isEmpty {
                    ForEach(model.result.lemmas) { entry in
                        Text(DictionaryPresentation.relation(input: model.text,lemma: entry.word,relations: model.result.relations))
                            .font(Theme.font(Theme.shortcut)).foregroundStyle(Theme.accentText).padding(Theme.compact).frame(maxWidth: .infinity,alignment: .leading).background(Theme.accent)
                            #if DEBUG
                            .accessibilityIdentifier("query.relation.\(entry.word)")
                            #endif
                        BrutalRule(); entryView(entry)
                    }
                    ForEach(model.result.entries) { entry in entryView(entry) }
                } else if TextRouter.route(model.text) == .oxford {
                    ChineseQueryResults(model: model)
                } else if !model.wordnetParts.isEmpty {
                    WordNetOnlyResult(model: model)
                } else if model.status.hasPrefix("未收录") {
                    VStack(alignment: .leading,spacing: Theme.compact) {
                        Text("未收录").font(Theme.font(Theme.word,weight: .bold)).tracking(Theme.wordTracking).accessibilityLabel(model.status)
                            #if DEBUG
                            .accessibilityIdentifier("query.status")
                            #endif
                        if WordMissPolicy.isSingle(model.text) {
                            MutedText(WordMissPolicy.explanation(TextRouter.normalize(model.text)))
                            if !model.spellingSuggestions.isEmpty {
                                SynonymFlow(spacing: 3) {
                                    Text("你是不是要找：")
                                    ForEach(Array(model.spellingSuggestions.enumerated()),id: \.offset) { index,word in
                                        if index > 0 { Text("·") }
                                        Button { model.text = word;model.changed() } label: { Text(word).underline() }.buttonStyle(BrutalButtonStyle()).resultCopy(word).accessibilityIdentifier("query.spelling.\(index)")
                                    }
                                }
                            }
                        }
                        MutedText("按回车用 AI 解释").accessibilityIdentifier("query.miss.explain")
                    }.padding(Theme.padding)
                } else if !model.status.isEmpty {
                    Text(model.status).foregroundStyle(Theme.muted).padding(Theme.padding)
                        #if DEBUG
                        .accessibilityIdentifier("query.status")
                        #endif
                }
            }

        }.font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).frame(maxWidth: .infinity,alignment: .leading)
            .textSelection(.enabled).resultCopy(model.copyText).environment(\.wholeEntryCopy,model.copyText)
            .coordinateSpace(name: "query.result.layout")
            #if DEBUG
            .onPreferenceChange(ResultFramesKey.self) { model.layoutMeasured?($0) }
            #endif
    }
    private var candidates: some View {
        VStack(spacing: 0) {
            ForEach(Array(model.candidates.enumerated()),id: \.offset) { index,word in
                if index > 0 { BrutalRule(thin: true) }
                Button { model.selectedCandidate = index; _ = model.chooseCandidate() } label: {
                    HStack(spacing: Theme.padding) { Text("\(index+1)").font(Theme.mono(Theme.caption)).frame(width: 16,alignment: .leading); Text(word); Spacer() }.padding(.horizontal,Theme.padding).frame(minHeight: 32)
                }.buttonStyle(BrutalButtonStyle(selected: index == model.selectedCandidate)).accessibilityLabel(word).resultCopy(word)
                    #if DEBUG
                    .accessibilityIdentifier("query.candidate.\(index)")
                    #endif
            }
        }.overlay(alignment: .bottom) { BrutalRule() }
    }
    @ViewBuilder private var ocrSource: some View {
        VStack(alignment: .leading,spacing: Theme.compact) {
            SectionLabel("识别出的原文")
            TextEditor(text: Binding(get: { model.ocrOriginal ?? "" },set: { model.editOCR($0) }))
                .font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).tint(Theme.ink).scrollContentBackground(.hidden).focused($ocrFocused).frame(height: Theme.editorHeight).brutalField(focused: ocrFocused)
                #if DEBUG
                .accessibilityIdentifier("query.ocrSource").resultCopy(model.ocrOriginal ?? "")
                #endif
        }.padding(Theme.padding)
        BrutalCellRow(count: 1) { _ in
            Button { model.retranslateOCR() } label: { Text("重新翻译").font(Theme.font(Theme.control,weight: .bold)).brutalCellLabel() }.buttonStyle(BrutalButtonStyle())
                #if DEBUG
                .accessibilityIdentifier("query.retranslateOCR")
                #endif
        }
    }
    private var translationResult: some View {
        VStack(spacing: 0) {
            HStack {
                SectionLabel(model.sourceLabel == "AI 释义" ? "AI 释义 · DeepSeek" : "整句翻译 · DeepSeek"); Spacer(minLength: 4)
                if model.isLoading {
                    Text("翻译中…").font(Theme.mono(Theme.caption))
                        #if DEBUG
                        .accessibilityIdentifier("query.loading")
                        #endif
                } else if model.status == "来自缓存" {
                    Text(model.status).font(Theme.mono(Theme.caption))
                        #if DEBUG
                        .accessibilityIdentifier("query.status")
                        #endif
                }
            }.padding(Theme.padding).overlay(alignment: .bottom) { BrutalRule() }
            if model.canRetry {
                Text(model.status).font(Theme.font(Theme.translation)).textSelection(.enabled).padding(Theme.padding).frame(maxWidth: .infinity,alignment: .leading)
                    #if DEBUG
                    .accessibilityIdentifier("query.status")
                    #endif
                HStack {
                    #if APP_STORE
                    ConsentReviewButton(message: model.status, onAgreement: model.translate)
                    #endif
                    if model.needsKey { Button { model.openSettings?() } label: { Text("打开设置").padding(Theme.compact) }.buttonStyle(BrutalButtonStyle(bordered: true)) }
                    Spacer()
                    Button { model.translate() } label: { Text("重试").padding(Theme.compact) }.buttonStyle(BrutalButtonStyle(bordered: true))
                        #if DEBUG
                        .accessibilityIdentifier("query.retry")
                        #endif
                }.padding(Theme.padding)
            } else {
                if !model.translation.isEmpty {
                    Text(model.sourceLabel == "AI 释义" ? AttributedString(MarkdownPresentation.render(model.translation)) : AttributedString(model.translation)).resultCopy(model.translation).font(Theme.font(Theme.translation)).lineSpacing(Theme.lineSpacing(Theme.translation)).textSelection(.enabled).padding(Theme.padding).frame(maxWidth: .infinity,alignment: .leading)
                        #if DEBUG
                        .accessibilityIdentifier("query.translation")
                        #endif
                } else if !model.isLoading {
                    MutedText(model.status == "按回车翻译" ? "按回车翻译整句" : model.status).accessibilityLabel(model.status).padding(Theme.padding).frame(maxWidth: .infinity,alignment: .leading)
                        #if DEBUG
                        .accessibilityIdentifier("query.status")
                        #endif
                }
                if !model.status.isEmpty && model.status != "按回车翻译" && model.status != "来自缓存" && !model.isLoading && !model.translation.isEmpty {
                    Text(model.status).font(Theme.font(Theme.caption)).padding(Theme.padding)
                        #if DEBUG
                        .accessibilityIdentifier("query.status")
                        #endif
                }
                BrutalCellRow(count: 2) { index in
                    if index == 0 {
                        Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(model.translation,forType: .string) } label: { Text("复制译文").brutalCellLabel() }.disabled(model.translation.isEmpty).buttonStyle(BrutalButtonStyle())
                    } else { Button { model.askAI?(TextRouter.normalize(model.text)) } label: { Text("问 AI").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()) }
                }.font(Theme.font(Theme.control,weight: .bold))
            }
        }
    }
    private func entryView(_ entry: DictionaryEntry,headOnly: Bool = false) -> some View {
        VStack(alignment: .leading,spacing: 0) {
            VStack(alignment: .leading,spacing: Theme.tagInset) {
                Text(entry.word).resultCopy(entry.word).font(Theme.font(Theme.word,weight: .bold)).tracking(Theme.wordTracking)
                    #if DEBUG
                    .accessibilityIdentifier("query.word.\(entry.word)")
                    #endif
                if !entry.phonetic.isEmpty { Text(entry.phonetic).resultCopy(entry.phonetic).font(Theme.mono(Theme.phonetic)).padding(Theme.tagInset).overlay { Rectangle().strokeBorder(Theme.ink,lineWidth: Theme.border) } }
                VStack(alignment: .leading,spacing: Theme.tagInset) {
                    ForEach(DictionaryPresentation.definitions(entry.displayDefinition)) { line in
                        HStack(alignment: .top,spacing: Theme.compact) {
                            if !line.label.isEmpty { InverseTag(line.label) }
                            Text(line.text).resultCopy([line.label,line.text].filter { !$0.isEmpty }.joined(separator: " ")).textSelection(.enabled).lineSpacing(Theme.lineSpacing(Theme.body)).frame(maxWidth: .infinity,alignment: .leading)
                        }
                    }
                }.accessibilityElement(children: .combine).accessibilityLabel(entry.displayDefinition)
                    #if DEBUG
                    .accessibilityIdentifier("query.definition.\(entry.word)")
                    #endif
                if !entry.tags.isEmpty { MutedText("考试："+DictionaryPresentation.exams(entry.tags)).resultCopy("考试："+DictionaryPresentation.exams(entry.tags)) }
            }.padding(Theme.padding)
            BrutalCellRow(count: 4) { index in
                if index == 0 {
                    Button { model.speak() } label: { Text("▶ 发音").brutalCellLabel() }.keyboardShortcut("p",modifiers: [.command,.shift]).buttonStyle(BrutalButtonStyle())
                } else if index == 1 {
                    Button { model.favorite(entry) } label: { Text(model.favoriteWords.contains(entry.word) ? "★ 已收藏" : "☆ 收藏").brutalCellLabel() }.buttonStyle(BrutalButtonStyle())
                        #if DEBUG
                        .accessibilityIdentifier("query.favorite.\(entry.word)")
                        #endif
                } else if index == 3 {
                    CopyEntryButton(identity: entry.word,identifier: headOnly ? "query.detail.copy" : "query.copy",text: { model.copyText })
                } else {
                    Button { model.askAI?(entry.word) } label: { Text("问 AI").brutalCellLabel() }.buttonStyle(BrutalButtonStyle())
                        #if DEBUG
                        .accessibilityIdentifier("query.ask.\(entry.word)")
                        #endif
                }
            }.font(Theme.font(Theme.control,weight: .bold)).resultFrame("actions."+entry.word)
            if !headOnly,!entry.formsDescription.isEmpty { ExpandRow("词形变化") { Text(entry.formsDescription).resultCopy(entry.formsDescription).textSelection(.enabled).frame(maxWidth: .infinity,alignment: .leading) }.id(model.text+entry.word) }
        }.resultFrame("entry."+entry.word)
    }
}
@MainActor enum PanelInputRouting {
    static func shouldHandleEscape(keyCode: UInt16,in window: NSWindow) -> Bool {
        keyCode == 53 && (window.firstResponder as? NSTextView)?.hasMarkedText() != true
    }
}
struct SearchField: NSViewRepresentable {
    @ObservedObject var model: QueryModel
    var placeholder = "输入单词，或粘贴一句话"
    var focusChanged: (Bool) -> Void = { _ in }
    var hide: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: model.searchFieldText)
        #if DEBUG
        field.setAccessibilityIdentifier("query.input")
        #endif
        field.placeholderAttributedString = NSAttributedString(string: placeholder,attributes: [.foregroundColor: Theme.mutedNS,.font: NSFont.systemFont(ofSize: Theme.search)])
        field.font = .systemFont(ofSize: Theme.search); field.textColor = Theme.inkNS; field.delegate = context.coordinator
        field.focusRingType = .none; field.isBordered = false; field.drawsBackground = false
        field.lineBreakMode = .byTruncatingTail
        field.setContentCompressionResistancePriority(.defaultLow,for: .horizontal)
        return field
    }
    func updateNSView(_ field: NSTextField,context: Context) {
        context.coordinator.parent = self
        context.coordinator.applyExternal(to: field)
        if context.coordinator.focus != model.focusRequest {
            context.coordinator.focus = model.focusRequest
            DispatchQueue.main.async { if field.window?.isVisible == true,(field.currentEditor() as? NSTextView)?.hasMarkedText() != true { field.window?.makeFirstResponder(field); field.selectText(nil); (field.currentEditor() as? NSTextView)?.selectedTextAttributes = Theme.selectionAttributes() } }
        }
    }
    @MainActor final class Coordinator: NSObject,NSTextFieldDelegate {
        var parent: SearchField; var focus = -1
        private var appliedRevision: Int
        private var applyingExternal = false
        func applyExternal(to field: NSTextField) {
            guard appliedRevision != parent.model.externalTextRevision else { return }
            appliedRevision = parent.model.externalTextRevision; applyingExternal = true
            let editor = field.currentEditor() as? NSTextView
            editor?.unmarkText(); parent.model.finishExternalInput()
            field.stringValue = parent.model.searchFieldText
            if let editor { editor.string = field.stringValue; editor.setSelectedRange(NSRange(location: editor.string.utf16.count,length: 0)) }
            applyingExternal = false
        }
        init(_ parent: SearchField) { self.parent = parent; appliedRevision = parent.model.externalTextRevision }
        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.focusChanged(true)
            if let field = notification.object as? NSTextField { (field.currentEditor() as? NSTextView)?.selectedTextAttributes = Theme.selectionAttributes() }
        }
        func controlTextDidEndEditing(_ notification: Notification) { parent.focusChanged(false) }
        func controlTextDidChange(_ notification: Notification) {
            guard !applyingExternal,let field = notification.object as? NSTextField else { return }
            let editor = field.currentEditor() as? NSTextView
            if editor?.hasMarkedText() == true { parent.model.beginComposition(); return }
            parent.model.acceptUserText(editor?.string ?? field.stringValue)
        }
        func control(_ control: NSControl,textView: NSTextView,doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            switch NSStringFromSelector(selector) {
            case "cancelOperation:": if !parent.model.back() { parent.hide() }; return true
            case "moveDown:": parent.model.moveCandidate(1); return true
            case "moveUp:": parent.model.moveCandidate(-1); return true
            case "insertNewline:": parent.model.confirm(); return true
            default: return false
            }
        }
    }
}

struct WordNetOnlyResult: View {
    @ObservedObject var model: QueryModel
    var headOnly = false
    var body: some View {
        VStack(alignment: .leading,spacing: 0) {
            Text(model.text).font(Theme.font(Theme.word,weight: .bold)).tracking(Theme.wordTracking).padding(Theme.padding).resultCopy(model.text).accessibilityIdentifier(headOnly ? "query.detail.head" : "query.word."+model.text)
            if !headOnly { EnglishDefinitionParts(parts: model.wordnetParts,wordnet: true).padding(Theme.padding) }
            BrutalCellRow(count: 4) { index in
                if index == 0 { Button { model.speak() } label: { Text("▶ 发音").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()) }
                else if index == 1 { Button { model.favoriteCurrent() } label: { Text("☆ 收藏").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()) }
                else if index == 2 { Button { model.askAI?(model.text) } label: { Text("问 AI").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()) }
                else { CopyEntryButton(identity: model.text,identifier: headOnly ? "query.detail.copy" : "query.copy",text: { model.copyText }) }
            }
        }
    }
}
