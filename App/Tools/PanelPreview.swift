import AppKit
import SwiftUI

private struct PreviewTransport: NetworkTransport {
    func events(for request: URLRequest) -> AsyncThrowingStream<NetworkEvent,Error> { AsyncThrowingStream { $0.finish(throwing: AppFailure("离屏预览禁止联网")) } }
    func prewarm() {}
}
private struct PreviewQuotaTransport: NetworkTransport {
    func events(for request: URLRequest) -> AsyncThrowingStream<NetworkEvent,Error> {
        AsyncThrowingStream {
            $0.yield(.response(200,"application/json"));$0.yield(.data(Data("{\"caption_seconds\":3540,\"document_count\":9,\"global_paused\":false}".utf8)));$0.finish()
        }
    }
}
@MainActor private final class PreviewCaptionRecognizer: CaptionRecognizer {
    func start(source: CaptionSource,language: CaptionLanguage,update: @escaping (CaptionUpdate) -> Void,failure: @escaping (Error) -> Void) async throws {}
    func stop() async {}
    func download(language: CaptionLanguage) async throws {}
}
private actor PreviewCaptionRefiner {
    private var continuation: CheckedContinuation<[String],Error>?
    var waiting: Bool { continuation != nil }
    func request(_ texts: [String]) async throws -> [String] {
        try await withCheckedThrowingContinuation { continuation = $0 }
    }
    func finish(_ value: String) { continuation?.resume(returning: [value]); continuation = nil }
}
@MainActor private final class PreviewCaptionClock { var now: TimeInterval = 0 }
// Content snapshots only. Synthetic user data stays in a disposable temp directory;
// dictionary entries use the real read-only ECDICT. Never reads KeyStore or user databases.
private actor PreviewSearchAccess: DictionarySettingsAccess {
    var query = ""
    let filtered: Bool
    init(filtered: Bool) { self.filtered = filtered }
    func launch() -> Int32 { 42 }
    func windows(_ pid: Int32,deadline: Double) -> [Int] { [1] }
    func searchFields(_ pid: Int32,deadline: Double) -> [Int] { [2] }
    func settingsItems(_ pid: Int32,deadline: Double) -> [Int] { [3] }
    func pressSettings(_ item: Int,deadline: Double) {}
    func fillSearch(_ field: Int,text: String,deadline: Double) { query = text }
    func listSnapshot(_ field: Int,deadline: Double) -> DictionarySearchSnapshot {
        .init(query: query,rows: filtered && !query.isEmpty ? [query+" dictionary"] : ["Wikipedia","Oxford Dictionary of English","牛津英汉汉英词典"])
    }
}
private struct PreviewUpdateFetcher: UpdateFetching {
    let mode: Int
    func latest() async throws -> AppRelease? {
        if mode == 2 { throw UpdateFailure.response }
        if mode == 1 { return nil }
        return AppRelease(version: "0.3.0",url: URL(string: "https://github.com/christo-chen/mac-translator/releases/tag/v0.3.0")!)
    }
}
@main struct PanelPreview {
    @MainActor static func save<V: View>(_ view: V,name: String,scheme: String,root: URL,size: CGSize,measured: (() -> CGFloat)? = nil) async throws -> [String: Any] {
        let host = NSHostingView(rootView: view.environment(\.colorScheme,scheme == "dark" ? .dark : .light))
        host.sizingOptions = []; host.frame = CGRect(origin: .zero,size: size)
        let window = NSWindow(contentRect: host.frame,styleMask: .borderless,backing: .buffered,defer: false)
        window.appearance = NSAppearance(named: scheme == "dark" ? .darkAqua : .aqua)
        window.backgroundColor = Theme.paperNS; window.isOpaque = true; window.hasShadow = false; window.contentView = host
        for _ in 0..<4 {
            host.layoutSubtreeIfNeeded(); try await Task.sleep(nanoseconds: 70_000_000)
            if let measured { window.setContentSize(CGSize(width: PanelGeometry.width,height: min(PanelGeometry.maximumHeight,max(1,ceil(measured()))))) }
        }
        host.layoutSubtreeIfNeeded()
        if measured != nil { guard host.bounds.width == 360,host.bounds.height <= 600,host.bounds.height > 100 else { throw AppFailure("面板尺寸检查失败：\(name)") } }
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw AppFailure("无法生成布局快照") }
        host.cacheDisplay(in: host.bounds,to: bitmap)
        guard let data = bitmap.representation(using: .png,properties: [:]) else { throw AppFailure("无法编码布局快照") }
        let filename = "\(name)-\(scheme).png"
        try data.write(to: root.appendingPathComponent("build/"+filename))
        let record: [String: Any] = ["file": filename,"width_pt": host.bounds.width,"height_pt": host.bounds.height,"pixels_wide": bitmap.pixelsWide,"pixels_high": bitmap.pixelsHigh]
        print("\(filename): \(host.bounds.width)×\(host.bounds.height)pt")
        window.contentView = nil
        return record
    }
    @MainActor static func seededStore(_ directory: URL) async throws -> UserStore {
        let store = try UserStore(path: directory.appendingPathComponent("user.sqlite").path)
        for (index,pair) in [("apple","apple [æpl]\nn. 苹果, 家伙"),("Please close the window before you leave","离开前请关上窗户。"),("duplicate","duplicate [ˈdjuːplɪkət]\nn. 副本, 复本, 复制品")].enumerated() {
            try await store.record(text: pair.0,result: pair.1,kind: index == 1 ? "translation" : "lookup",elapsed: 0,submitted: true,now: Date(timeIntervalSince1970: 1_790_000_000+Double(index)))
        }
        for word in ["apple","duplicate","world"] { _ = try await store.toggleFavorite(text: word,result: "用于离屏布局的收藏词条") }
        return store
    }
    @MainActor static func task9(_ dictionary: LocalDictionary,scheme: String,root: URL) async throws -> [[String: Any]] {
        var result: [[String: Any]] = []
        let entries = try await dictionary.commonPhrases("commit")
        let rows = CommonPhraseRows(entries: entries,open: { _ in }).frame(width: 328).fixedSize(horizontal: false,vertical: true).foregroundStyle(Theme.ink).background(Theme.paper)
        let measuring = NSHostingView(rootView: rows); measuring.frame = CGRect(x: 0,y: 0,width: 328,height: 600); measuring.layoutSubtreeIfNeeded()
        let size = measuring.fittingSize
        var record = try await save(rows,name: "task9-phrase-rows",scheme: scheme,root: root,size: size)
        record["rows"] = entries.count; result.append(record)
        for stage in ["temporary","waiting","settled","request-timeout","total-timeout"] {
            let clock = PreviewCaptionClock(),refiner = PreviewCaptionRefiner()
            let model = CaptionModel(recognizer: PreviewCaptionRecognizer(),translate: { _,_,_ in
                [stage == "temporary" ? String(repeating: "这是一段用于检查长字幕尾部显示的临时译文。",count: 20)+"最后内容保留" : "苹果初译：时间不够让我感到压力。"]
            },refine: { texts,_,_ in try await refiner.request(texts) },clock: { clock.now },automaticallyTicks: false)
            model.engine = .deepSeek; model.start()
            if stage == "temporary" {
                model.receive(CaptionUpdate(key: "preview",text: String(repeating: "A long unfinished spoken sentence keeps being revised. ",count: 30)+"LATEST ORIGINAL WORDS",final: false))
                clock.now = 1.6; model.tick()
            } else {
                model.receive(CaptionUpdate(key: "preview",text: "The silver kite took longer to build than our small team expected.",final: true))
                if stage == "total-timeout" { clock.now = 4 } // Four seconds awaiting dispatch; the total deadline wins at 8.
            }
            for _ in 0..<200 {
                let waiting = await refiner.waiting
                if stage == "temporary" ? !model.temporaryTranslation.isEmpty : (model.lines.first?.translation != nil && waiting) { break }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            if stage == "settled" {
                await refiner.finish("DeepSeek 精修：来不及完成事情让我压力很大。")
                for _ in 0..<200 { if model.lines.first?.quality == .deepSeek { break }; try await Task.sleep(nanoseconds: 5_000_000) }
            } else if stage == "request-timeout" { clock.now = 5; model.tick() }
            else if stage == "total-timeout" { clock.now = 8; model.tick() }
            var record = try await save(CaptionView(model: model,end: {},fake: true),name: "task9-caption-"+stage,scheme: scheme,root: root,size: CGSize(width: 860,height: 220))
            record["state"] = model.refinementStatus; result.append(record)
            model.end(); await refiner.finish("丢弃的迟到结果")
        }
        return result
    }
    @MainActor static func task10(_ dictionary: LocalDictionary,scheme: String,root: URL,temporary: URL) async throws -> [[String: Any]] {
        let samples = UITestDictionaryFixtures.bilingual
        var records: [[String:Any]] = []
        for stage in ["panel","detail"] {
            let model = QueryModel(dictionary: dictionary,oxford: OxfordDictionary(fixtures: samples),deepSeek: DeepSeekEngine(transport: PreviewTransport()),keyProvider: { "" })
            model.text = "省略"; model.changed()
            for _ in 0..<200 { if !model.chineseCandidates.isEmpty { break }; try await Task.sleep(nanoseconds: 5_000_000) }
            guard model.chineseCandidates.first?.word == "omit" else { throw AppFailure("中文离屏反查／牛津未就绪") }
            if stage == "detail" {
                model.confirm()
                for _ in 0..<200 { if model.detail?.offlineRevision ?? 0 > 0,model.detail?.aiRetry == true { break }; try await Task.sleep(nanoseconds: 5_000_000) }
                guard let detail = model.detail,detail.isChinese,detail.offlineRevision > 0 else { throw AppFailure("中文详情离屏未就绪") }
                detail.aiText = "omit：省去内容，常用于正式表达。\nYou may omit this paragraph.\n你可以省略这一段。\nleave out：口语中常用。\nLeave out the details.\n省略细节。\nellipsis：指文字省略现象。\nEllipsis avoids repetition.\n省略可避免重复。"
                detail.aiStatus = "离屏示例"; detail.aiRetry = false; detail.needsKey = false
            }
            let preferences = PanelPreferences(store: PanelPreferenceFile(url: temporary.appendingPathComponent("task10-"+scheme+"-"+stage+".plist")))
            let presentation = PanelPresentation(); var measured: CGFloat = 600
            let view = QueryView(model: model,preferences: preferences,presentation: presentation,overview: PanelOverview(),kind: .menu,actions: PanelActions(),hide: {},resized: { measured = $0 })
            records.append(try await save(view,name: "task10-chinese-"+stage,scheme: scheme,root: root,size: CGSize(width: 360,height: 600),measured: { measured }))
            model.hide()
        }
        let oxford = ChineseOxfordView(raw: samples["省略"]!).padding(Theme.padding).frame(width: 360).fixedSize(horizontal: false,vertical: true).font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).background(Theme.paper)
        let host = NSHostingView(rootView: oxford); host.layoutSubtreeIfNeeded()
        records.append(try await save(oxford,name: "task10-chinese-oxford",scheme: scheme,root: root,size: host.fittingSize))
        return records
    }
    @MainActor static func task11(_ dictionary: LocalDictionary,scheme: String,root: URL,temporary: URL) async throws -> [[String:Any]] {
        var records: [[String:Any]] = []
        for stage in ["panel","markdown"] {
            let model = QueryModel(dictionary: dictionary,oxford: OxfordDictionary(fixtures: [:]),deepSeek: DeepSeekEngine(transport: PreviewTransport()),keyProvider: { "" })
            model.text = "方便"; model.changed()
            for _ in 0..<200 { if !model.chineseCandidates.isEmpty { break }; try await Task.sleep(nanoseconds: 5_000_000) }
            guard model.chineseCandidates.prefix(2).contains(where: { $0.word == "convenient" }) else { throw AppFailure("方便反查未就绪") }
            if stage == "markdown" {
                model.confirm()
                for _ in 0..<200 { if model.detail?.aiRetry == true { break }; try await Task.sleep(nanoseconds: 5_000_000) }
                model.detail?.aiText = "# 选词说明\n1. **convenient**：强调使用、时间或地点合适。\n   *It is convenient for me.*\n   这对我很方便。\n- **convenience**：名词，表示便利。\n用法：`at your convenience`。"
                model.detail?.aiStatus = "离屏示例"; model.detail?.aiRetry = false; model.detail?.needsKey = false
            }
            let preferences = PanelPreferences(store: PanelPreferenceFile(url: temporary.appendingPathComponent("task11-"+scheme+stage+".plist")))
            let presentation = PanelPresentation(); var measured: CGFloat = 600
            let view = QueryView(model: model,preferences: preferences,presentation: presentation,overview: PanelOverview(),kind: .menu,actions: PanelActions(),hide: {},resized: { measured = $0 })
            records.append(try await save(view,name: "task11-"+stage,scheme: scheme,root: root,size: CGSize(width: 360,height: 600),measured: { measured }))
            model.hide()
        }
        let settings = SettingsModel(cache: nil,dictionaryStatus: SystemDictionaryStatus { [] }); settings.refreshDictionaries()
        records.append(try await save(SettingsView(model: settings,loadOnAppear: false),name: "task11-dictionaries",scheme: scheme,root: root,size: CGSize(width: Theme.settingsWidth,height: Theme.settingsHeight)))
        let stream = VStack(alignment: .leading,spacing: 16) {
            Text(AttributedString(MarkdownPresentation.render("# 流式中途\n**apple")))
            Text(AttributedString(MarkdownPresentation.render("# 闭合后\n**apple**：苹果\n*an apple a day*\n`apple`")))
        }.padding(14).frame(width: 360,height: 230,alignment: .topLeading).foregroundStyle(Theme.ink).background(Theme.paper)
        records.append(try await save(stream,name: "task11-stream",scheme: scheme,root: root,size: CGSize(width: 360,height: 230)))
        return records
    }
    @MainActor static func task12(_ dictionary: LocalDictionary,scheme: String,root: URL,temporary: URL) async throws -> [[String:Any]] {
        var records: [[String:Any]] = []
        for stage in ["reverse","multi","single"] {
            let status = SystemDictionaryStatus { SystemDictionaryKind.allCases.map(\.identifier) }
            let model = QueryModel(dictionary: dictionary,oxford: OxfordDictionary(fixtures: [:],availability: status),deepSeek: DeepSeekEngine(transport: PreviewTransport()),dictionaryStatus: status,keyProvider: { "" })
            model.text = stage == "reverse" ? "省略" : stage == "multi" ? "方便" : "苹果"; model.changed()
            for _ in 0..<200 { if !model.chineseCandidates.isEmpty { break }; try await Task.sleep(nanoseconds: 5_000_000) }
            guard !model.chineseCandidates.isEmpty else { throw AppFailure("任务12反查未就绪") }
            if stage != "reverse" {
                model.confirm()
                for _ in 0..<200 { if model.detail?.aiRetry == true { break }; try await Task.sleep(nanoseconds: 5_000_000) }
                model.detail?.aiText = stage == "multi" ? "**convenient**（形容词；日常）：强调时间、地点或使用合适。\n例：The station is convenient. 车站位置便利。\n\n**convenience**（名词；中性）：指便利或方便的事物。\n例：We value convenience. 我们重视便利。\n\n**handy**（形容词；口语）：强调近在手边或好用。\n例：Keep a pen handy. 手边备支笔。\n\n**expedient**（形容词；正式）：强调权宜和实用。\n例：It seemed expedient. 这似乎是权宜之计。\n\n注意：先按词性和场合选择。" : "**apple** 是“苹果”最常用的对应词。作可数名词时可说 an apple，复数为 apples；这些是同一个词的用法。例：I eat an apple every day. 我每天吃一个苹果。"
                model.detail?.aiStatus = "离屏示例"; model.detail?.aiRetry = false; model.detail?.needsKey = false
            }
            let preferences = PanelPreferences(store: PanelPreferenceFile(url: temporary.appendingPathComponent("task12-"+scheme+stage+".plist")))
            let presentation = PanelPresentation(); var measured: CGFloat = 600
            let view = QueryView(model: model,preferences: preferences,presentation: presentation,overview: PanelOverview(),kind: .menu,actions: PanelActions(),hide: {},resized: { measured = $0 })
            records.append(try await save(view,name: "task12-"+stage,scheme: scheme,root: root,size: CGSize(width: 360,height: 600),measured: { measured }))
            model.hide()
        }
        return records
    }
    @MainActor static func task13(_ dictionary: LocalDictionary,scheme: String,root: URL,temporary: URL) async throws -> [[String:Any]] {
        let wn = WordNetDictionary(path: root.appendingPathComponent("Resources/wordnet.sqlite").path),cc = CEDICTDictionary(path: root.appendingPathComponent("Resources/cedict.sqlite").path)
        let disabled = Dictionary(uniqueKeysWithValues: SystemDictionaryKind.allCases.map { ($0,SystemDictionaryReadiness.disabled) })
        var records: [[String:Any]] = []
        for stage in ["wordnet","cedict","traditional","recommendation"] {
            let model = QueryModel(dictionary: dictionary,oxford: OxfordDictionary(disabled: true),deepSeek: DeepSeekEngine(transport: PreviewTransport()),english: OxfordDictionary(disabled: true),thesaurus: OxfordDictionary(disabled: true),wordnet: wn,cedict: cc,showDictionaryRecommendation: stage == "recommendation",keyProvider: { "" })
            if stage != "recommendation" {
                model.text = stage == "wordnet" ? "commit" : stage == "traditional" ? "蘋果" : "方便"; model.changed()
                for _ in 0..<300 { if (!model.result.isEmpty || !model.cedictEntries.isEmpty) && model.missingDictionaries.count == 3 { break }; try await Task.sleep(nanoseconds: 5_000_000) }
                if stage == "wordnet" {
                    model.confirm()
                    for _ in 0..<300 { if model.detail?.offlineRevision == 1 { break }; try await Task.sleep(nanoseconds: 5_000_000) }
                    guard model.detail?.englishUsesWordNet == true,model.detail?.synonymsUseWordNet == true else { throw AppFailure("WordNet preview did not load") }
                    model.detail?.phrases = []; model.detail?.notice = "离屏示例" // Focus this content snapshot on the new sections.
                }
            }
            model.dictionaryStates = disabled
            let preferences = PanelPreferences(store: PanelPreferenceFile(url: temporary.appendingPathComponent("task13-"+stage+scheme+".plist")))
            let presentation = PanelPresentation(); var measured: CGFloat = 600
            let view = QueryView(model: model,preferences: preferences,presentation: presentation,overview: PanelOverview(),kind: .menu,actions: PanelActions(),hide: {},resized: { measured = $0 })
            records.append(try await save(view,name: "task13-"+stage,scheme: scheme,root: root,size: CGSize(width: 360,height: 600),measured: { measured }))
            model.hide()
        }
        let parts = await wn.definitions("commit")
        let definition = EnglishDefinitionParts(parts: parts,wordnet: true).padding(Theme.padding).frame(width: 360).font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).background(Theme.paper)
        let host = NSHostingView(rootView: definition); host.layoutSubtreeIfNeeded()
        records.append(try await save(definition,name: "task13-wordnet-definitions",scheme: scheme,root: root,size: host.fittingSize))
        for completed in [false,true] {
            let states: [SystemDictionaryKind:SystemDictionaryReadiness] = completed ? Dictionary(uniqueKeysWithValues: SystemDictionaryKind.allCases.map { ($0,.available) }) : [.bilingual:.disabled,.english:.downloading,.thesaurus:.available]
            let model = DictionaryGuideModel(automatic: false) { states }; model.start()
            for _ in 0..<100 { if model.states.count == 3 { break }; try await Task.sleep(nanoseconds: 1_000_000) }
            let view = DictionaryGuideView(model: model),host = NSHostingView(rootView: DictionaryGuideView(model: model)); host.layoutSubtreeIfNeeded()
            records.append(try await save(view,name: completed ? "task13-guide-completed" : "task13-guide",scheme: scheme,root: root,size: host.fittingSize))
            model.stop()
        }
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/Licenses/build-info.json"))
        let credits = VStack(alignment: .leading,spacing: 0) { SectionLabel("关于 / 致谢").padding(Theme.padding); DictionaryCreditsView(entries: DictionaryCredits.entries(data: data)) }.frame(width: Theme.settingsWidth).font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).background(Theme.paper)
        let creditsHost = NSHostingView(rootView: credits); creditsHost.layoutSubtreeIfNeeded()
        records.append(try await save(credits,name: "task13-credits",scheme: scheme,root: root,size: creditsHost.fittingSize))
        return records
    }
    @MainActor static func task14(_ dictionary: LocalDictionary,scheme: String,root: URL,temporary: URL) async throws -> [[String:Any]] {
        var records: [[String:Any]] = []
        for stage in ["copy","cedict","name","spelling","acronym","wordnet-only"] {
            let model = QueryModel(dictionary: dictionary,oxford: OxfordDictionary(disabled: true),deepSeek: DeepSeekEngine(transport: PreviewTransport()),english: OxfordDictionary(disabled: true),thesaurus: OxfordDictionary(disabled: true),cedict: CEDICTDictionary(path: root.appendingPathComponent("Resources/cedict.sqlite").path),spelling: { _ in ["receive","receipt","receiver"] },keyProvider: { "" })
            model.text = stage == "copy" ? "commit" : stage == "cedict" ? "方便" : stage == "name" ? "McGroin" : stage == "spelling" ? "recieve" : stage == "acronym" ? "NASA" : "commit"
            model.changed()
            for _ in 0..<400 { if !model.result.isEmpty || !model.cedictEntries.isEmpty || model.status == "未收录" { break };try await Task.sleep(nanoseconds: 2_000_000) }
            if stage == "acronym" { model.candidates = [];model.result = .empty;model.status = "未收录";model.spellingSuggestions = [] }
            if stage == "wordnet-only" { model.candidates = [];model.result = .empty;model.wordnetParts = await WordNetDictionary(path: root.appendingPathComponent("Resources/wordnet.sqlite").path).definitions("commit");model.status = "" }
            let preferences = PanelPreferences(store: PanelPreferenceFile(url: temporary.appendingPathComponent("task14-"+stage+scheme+".plist")))
            let presentation = PanelPresentation();var measured: CGFloat = 600
            let view = QueryView(model: model,preferences: preferences,presentation: presentation,overview: PanelOverview(),kind: .menu,actions: PanelActions(),hide: {},resized: { measured = $0 })
            records.append(try await save(view,name: "task14-"+stage,scheme: scheme,root: root,size: CGSize(width: 360,height: 600),measured: { measured }));model.hide()
        }
        for granted in [false,true] {
            let model = DictionaryGuideModel(automatic: false,permission: { granted }) { Dictionary(uniqueKeysWithValues: SystemDictionaryKind.allCases.map { ($0,SystemDictionaryReadiness.disabled) }) };model.start()
            for _ in 0..<100 { if model.states.count == 3 { break };try await Task.sleep(nanoseconds: 1_000_000) }
            let view = DictionaryGuideView(model: model),host = NSHostingView(rootView: DictionaryGuideView(model: model));host.layoutSubtreeIfNeeded()
            records.append(try await save(view,name: granted ? "task14-guide-ax" : "task14-guide-manual",scheme: scheme,root: root,size: host.fittingSize));model.stop()
        }
        let raw = "elide | BrE ɪˈlaɪd | transitive verb 省略 shěnglüè ‹syllable, vowel›"
        let view = OxfordView(raw: raw).padding(Theme.padding).frame(width: 360).font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).background(Theme.paper),host = NSHostingView(rootView: OxfordView(raw: raw).padding(Theme.padding).frame(width: 360))
        host.layoutSubtreeIfNeeded();records.append(try await save(view,name: "task14-elide",scheme: scheme,root: root,size: host.fittingSize))
        return records
    }
    @MainActor static func task15(_ dictionary: LocalDictionary,scheme: String,root: URL,temporary: URL) async throws -> [[String:Any]] {
        var records: [[String:Any]] = []
        for stage in ["success-oxford","success-chinese","fallback","no-access"] {
            let clock = PreviewCaptionClock(),access = PreviewSearchAccess(filtered: stage != "fallback")
            let session = DictionarySettingsSession(access: access,clock: { clock.now },automatic: false,pause: { clock.now += 0.25;await Task.yield() })
            let model = DictionaryGuideModel(automatic: false,settingsSession: session,permission: { stage != "no-access" }) { Dictionary(uniqueKeysWithValues: SystemDictionaryKind.allCases.map { ($0,SystemDictionaryReadiness.disabled) }) };model.start()
            if stage != "no-access" { model.openSettings(search: stage == "success-chinese" ? "牛津" : "Oxford") }
            for _ in 0..<200 { if model.states.count == 3 && !session.busy { break };try await Task.sleep(nanoseconds: 1_000_000) }
            let view = DictionaryGuideView(model: model),host = NSHostingView(rootView: DictionaryGuideView(model: model));host.layoutSubtreeIfNeeded()
            records.append(try await save(view,name: "task15-guide-"+stage,scheme: scheme,root: root,size: host.fittingSize));model.stop()
        }
        for stage in ["cedict","recent","suitable","commit","appropriate","stress"] {
            let model = QueryModel(dictionary: dictionary,oxford: OxfordDictionary(disabled: true),deepSeek: DeepSeekEngine(transport: PreviewTransport()),english: OxfordDictionary(disabled: true),thesaurus: OxfordDictionary(disabled: true),wordnet: WordNetDictionary(path: root.appendingPathComponent("Resources/wordnet.sqlite").path),cedict: CEDICTDictionary(path: root.appendingPathComponent("Resources/cedict.sqlite").path),keyProvider: { "" })
            let overview = PanelOverview()
            if stage == "recent" {
                overview.recent = [HistoryRecord(id: 1,text: "recieve",result: "**recieve** 是英文单词 **receive** 的常见误拼。",created: Date(),kind: "translation"),HistoryRecord(id: 2,text: "McGroin",result: "**McGroin** 可能是一个*姓氏*。",created: Date(),kind: "translation")]
            } else {
                model.text = stage == "cedict" ? "方便" : stage == "stress" ? "suitable" : stage;model.changed()
                for _ in 0..<400 { if stage == "cedict" ? !model.cedictEntries.isEmpty : !model.result.isEmpty { break };try await Task.sleep(nanoseconds: 2_000_000) }
                if stage != "cedict" {
                    model.confirm();for _ in 0..<400 { if model.detail?.offlineRevision == 1 { break };try await Task.sleep(nanoseconds: 2_000_000) }
                    if stage == "stress" {
                        model.detail?.phrases = [DictionaryEntry(word: "a very long common phrase that must stay inside the panel width",phonetic: "",definition: "",translation: String(repeating: "很长的常用短语释义",count: 20),tags: "",exchange: "")]
                        model.detail?.english = [.init(name: "noun",senses: [.init(definition: String(repeating: "Long WordNet definition with several ordinary words. ",count: 12),example: nil)])]
                    }
                }
            }
            let preferences = PanelPreferences(store: PanelPreferenceFile(url: temporary.appendingPathComponent("task15-"+stage+scheme+".plist")))
            let presentation = PanelPresentation();var measured: CGFloat = 600
            let view = QueryView(model: model,preferences: preferences,presentation: presentation,overview: overview,kind: .menu,actions: PanelActions(),hide: {},resized: { measured = $0 }).environment(\.expandedDiagnosticSections,["英英释义"])
            records.append(try await save(view,name: "task15-"+stage,scheme: scheme,root: root,size: CGSize(width: 360,height: 600),measured: { measured }));model.hide()
        }
        let store = try UserStore(path: temporary.appendingPathComponent("task15-history-"+scheme+".sqlite").path),library = LibraryModel(store: store)
        let fixtureDB = try SQLiteDatabase(path: temporary.appendingPathComponent("task15-history-"+scheme+".sqlite").path)
        let insert = try fixtureDB.prepare("INSERT INTO history(text,result,created,kind) VALUES (?,?,0,'translation')")
        try insert.bind(1,"recieve");try insert.bind(2,"# 解释\n**receive** 是正确拼写。\n- `receive` 表示接收。");try insert.execute()
        library.history = try await store.history()
        let engine = DeepSeekEngine(transport: PreviewTransport())
        records.append(try await save(MainWindowView(library: library,chat: ChatModel(engine: engine,keyProvider: { "" }),translator: TextTranslationModel(engine: engine,cache: nil,users: nil,keyProvider: { "" }),openSaved: { _,_ in },export: {}),name: "task15-history",scheme: scheme,root: root,size: CGSize(width: 820,height: 650)))
        return records
    }
    @MainActor static func task17(_ dictionary: LocalDictionary,scheme: String,root: URL,temporary: URL) async throws -> [[String:Any]] {
        let engine = DeepSeekEngine(transport: PreviewQuotaTransport(),proxyURL: URL(string: "https://proxy.invalid"),deviceID: { "11111111-1111-4111-8111-111111111111" })
        let model = QueryModel(dictionary: dictionary,oxford: OxfordDictionary(disabled: true),deepSeek: engine,keyProvider: { "" })
        model.showFundingNotice = true
        let preferences = PanelPreferences(store: PanelPreferenceFile(url: temporary.appendingPathComponent("task17-"+scheme+".plist")))
        var measured: CGFloat = 0
        let view = QueryView(model: model,preferences: preferences,presentation: PanelPresentation(),overview: PanelOverview(),kind: .menu,actions: PanelActions(),hide: {},resized: { measured = $0 })
        let funding = try await save(view,name: "task17-funding",scheme: scheme,root: root,size: CGSize(width: 360,height: 600),measured: { measured })
        let settings = SettingsModel(cache: nil,dictionaryStatus: SystemDictionaryStatus { [] },engine: engine);settings.refreshDictionaries();settings.aiCredentialLoaded(hasOwnKey: false)
        for _ in 0..<100 { if settings.aiQuota != nil { break };try await Task.sleep(nanoseconds: 2_000_000) }
        guard settings.aiQuota != nil else { throw AppFailure("离屏免费额度夹具未就绪") }
        let quota = try await save(SettingsView(model: settings,loadOnAppear: false),name: "task17-quota",scheme: scheme,root: root,size: CGSize(width: Theme.settingsWidth,height: Theme.settingsHeight))
        return [funding,quota]
    }
    @MainActor static func task20(scheme: String,root: URL) async throws -> [[String:Any]] {
        let config = UpdateConfiguration(repository: "christo-chen/mac-translator",currentVersion: "0.2.0")
        let updates = UpdateModel(configuration: config,fetcher: PreviewUpdateFetcher(mode: 0))
        await updates.check(automatic: true)
        let dictionary = try LocalDictionary(path: root.appendingPathComponent("Resources/ecdict.sqlite").path)
        let model = QueryModel(dictionary: dictionary,oxford: OxfordDictionary(disabled: true),deepSeek: DeepSeekEngine(transport: PreviewTransport()),english: OxfordDictionary(disabled: true),thesaurus: OxfordDictionary(disabled: true),showDictionaryRecommendation: false,keyProvider: { "" })
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Task20-"+UUID().uuidString+".plist")
        defer { try? FileManager.default.removeItem(at: file) }
        var measured: CGFloat = 600
        let view = QueryView(model: model,preferences: PanelPreferences(store: PanelPreferenceFile(url: file)),presentation: PanelPresentation(),overview: PanelOverview(),updates: updates,kind: .menu,actions: PanelActions(),hide: {},resized: { measured = $0 })
        var records = [try await save(view,name: "task20-update-menu",scheme: scheme,root: root,size: CGSize(width: 360,height: 600),measured: { measured })]
        for (name,mode) in [("available",0),("current",1),("failed",2)] {
            let status = UpdateModel(configuration: config,fetcher: PreviewUpdateFetcher(mode: mode));await status.check(automatic: false)
            let settings = VStack(alignment: .leading,spacing: Theme.padding) {
                SectionLabel("更新")
                UpdateSettingsSection(updates: status)
            }.padding(Theme.padding).frame(width: 520,height: 220,alignment: .top).font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).background(Theme.paper)
            records.append(try await save(settings,name: "task20-update-"+name,scheme: scheme,root: root,size: CGSize(width: 520,height: 220)))
        }
        let sample = "plim | plɪm | noun ① 绒纸 róngzhǐ PHRASAL VERBS plim past verb = plim byplim round intransitive or transitive verb British = plim around A."
        let phrases = OxfordRecordsView(entries: OxfordRecordPresentation.entries(.legacy(sample),chinese: false),chinese: false,expandedInitially: true).padding(Theme.padding).frame(width: 360,height: 280,alignment: .top).font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).background(Theme.paper)
        records.append(try await save(phrases,name: "task20-phrases",scheme: scheme,root: root,size: CGSize(width: 360,height: 280)))
        return records
    }
    @MainActor static func task19Layers(scheme: String,root: URL,phrasesOnly: Bool = false) async throws -> [[String:Any]] {
        let raw = "plim | plɪm | A. noun ① uncountable (imaginary brightness) 绒光 róngguāng ▸ A paper lamp glows. 纸灯亮 liàng。 B. intransitive verb ① informal (fold away) 绒跑 róngpǎo C. transitive verb ① 绒折 róngzhé PHRASAL VERBS plim away verb ① 绒跑 róngpǎo ② 绒折 róngzhé ③ 绒入 róngrù plim into verb ① 绒入 róngrù plim aside verb ① unknown-label 绒纸 róngzhǐ"
        let sample = phrasesOnly ? "plim | plɪm | A. noun ① 绒纸 róngzhǐ B. intransitive verb ① 绒跑 róngpǎo C. transitive verb ① 绒折 róngzhé PHRASAL VERBS plim about verb British informal = plim around withplim across verb ① Motor Vehicles 绒入 róngrù ② 绒折 róngzhé plim round verb = plim acrossplim in verb [plim something in, plim in something] ① Printing 绒入 róngrù ② 绒跑 róngpǎo plim by verb ▸ We plim by. 我们路过。" : raw
        let entries = OxfordRecordPresentation.entries(.legacy(sample),chinese: false)
        var snapshots: [[String:Any]] = []
        for expanded in [false,true] {
            let view = ScrollView {
                VStack(alignment: .leading,spacing: Theme.padding) {
                    SectionLabel("牛津词典详解")
                    OxfordRecordsView(entries: entries,chinese: false,expandedInitially: expanded)
                    BrutalRule()
                    SectionLabel("常用短语")
                    Text("plim the paper　绒折纸片").font(Theme.font(Theme.body))
                }.padding(Theme.padding)
            }.frame(width: 360,height: 600).font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).background(Theme.paper)
            var saved = try await save(view,name: (phrasesOnly ? "task19-phrases-" : "task19-layers-")+(expanded ? "expanded" : "collapsed"),scheme: scheme,root: root,size: CGSize(width: 360,height: 600))
            saved["main_parts"] = entries.flatMap(\.parts).count
            saved["phrase_rows"] = entries.flatMap(\.supplements).count
            saved["fallback_rows"] = entries.flatMap(\.supplements).filter(\.isFallback).count
            snapshots.append(saved)
        }
        return snapshots
    }
    @MainActor static func task19(scheme: String,root: URL) async throws -> [[String:Any]] {
        var snapshots: [[String:Any]] = []
        func circle(_ n: Int) -> String { String(UnicodeScalar(n <= 20 ? 0x245F+n : n <= 35 ? 0x3251+n-21 : 0x32B1+n-36)!) }
        for stage in ["english-collapsed","english-expanded","readings-collapsed","readings-expanded"] {
            let chinese = stage.hasPrefix("readings"),expanded = stage.hasSuffix("expanded")
            let records: [OxfordRecord]
            if chinese {
                records = ["rá","rǎ"].enumerated().map { index,reading in
                    let body = (1...6).map { n in "\(circle(n)) an imaginary paper boat \(index+1)-\(n)"+(n == 1 ? " ▸ We folded a boat. 我们折了纸船。 ▸ A paper star turns. 纸星转动。" : "") }.joined(separator: " ")
                    return OxfordRecord(headword: "绒略 "+reading,rawHeadword: "绒略",definition: "绒略 "+reading+" noun "+body)
                }
            } else {
                let body = [1,2,3,20,21,35,36,50].map { n in "\(circle(n)) (imaginary folding) 绒跑 rǒnɡ pǎo «paper boat» ‹lantern› ▸ The moon boat glides. 月亮船漂着 piāozhe。 ▸ A paper star turns. 纸星转动。" }.joined(separator: " ")
                let forms = "present participle plimming past tense plam past participle plum"
                records = [OxfordRecord(headword: "plim",rawHeadword: "plim",definition: "plim | plɪm | A. verb "+forms+" "+body+" B. transitive verb "+forms+" ① 绒折 rónɡ zhé ▸ We fold a star. 我们折星星。")]
            }
            let entries = OxfordRecordPresentation.entries(.init(records: records),chinese: chinese)
            let view = ScrollView {
                VStack(alignment: .leading,spacing: Theme.padding) {
                    SectionLabel(chinese ? "牛津汉英" : "牛津词典详解")
                    OxfordRecordsView(entries: entries,chinese: chinese,expandedInitially: expanded)
                }.padding(Theme.padding)
            }.frame(width: PanelGeometry.width,height: PanelGeometry.maximumHeight)
                .font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).background(Theme.paper)
            var saved = try await save(view,name: "task19-layout-"+stage,scheme: scheme,root: root,size: CGSize(width: 360,height: 600))
            saved["visible_senses"] = entries.flatMap { $0.parts.map { $0.visibleSenses(expanded: expanded).count } }
            saved["button_titles"] = entries.flatMap { $0.parts.compactMap { $0.buttonTitle(expanded: expanded) } }
            snapshots.append(saved)
        }
        let dictionary = try LocalDictionary(path: root.appendingPathComponent("Resources/ecdict.sqlite").path)
        for (stage,term) in [("panel-english","commit"),("panel-chinese","苹果")] {
            let model = QueryModel(dictionary: dictionary,oxford: OxfordDictionary(fixtures: [:],recordsProvider: { _ in preconditionFailure("Panel preview must never query OCD") }),deepSeek: DeepSeekEngine(transport: PreviewTransport()),english: OxfordDictionary(disabled: true),thesaurus: OxfordDictionary(disabled: true),keyProvider: { "" })
            model.text = term;model.changed()
            for _ in 0..<200 { if !model.result.isEmpty || !model.chineseCandidates.isEmpty { break };try await Task.sleep(nanoseconds: 5_000_000) }
            let preferenceFile = FileManager.default.temporaryDirectory.appendingPathComponent("Task19Preview-"+UUID().uuidString+".plist")
            defer { try? FileManager.default.removeItem(at: preferenceFile) }
            let preferences = PanelPreferences(store: PanelPreferenceFile(url: preferenceFile))
            var height: CGFloat = 600
            let view = QueryView(model: model,preferences: preferences,presentation: PanelPresentation(),overview: PanelOverview(),kind: .menu,actions: PanelActions(),hide: {},resized: { height = $0 })
            snapshots.append(try await save(view,name: "task19-layout-"+stage,scheme: scheme,root: root,size: CGSize(width: 360,height: 600),measured: { height }))
            model.hide()
        }
        return snapshots
    }
    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("MacTranslatorPreview-"+UUID().uuidString,isDirectory: true)
        try FileManager.default.createDirectory(at: temporary,withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        NSApplication.shared.setActivationPolicy(.prohibited)
        if CommandLine.arguments.contains("--task20-only") {
            var records: [[String:Any]] = []
            for scheme in ["light","dark"] { records += try await task20(scheme: scheme,root: root) }
            try JSONSerialization.data(withJSONObject: ["method":"synthetic offscreen views; no real dictionary screenshots or network","snapshots":records],options: [.prettyPrinted,.sortedKeys]).write(to: root.appendingPathComponent("build/task20-preview.json"))
            return
        }
        if CommandLine.arguments.contains("--task19-layers-only") || CommandLine.arguments.contains("--task19-phrases-only") {
            let phrasesOnly = CommandLine.arguments.contains("--task19-phrases-only")
            var records: [[String:Any]] = []
            for scheme in ["light","dark"] { records += try await task19Layers(scheme: scheme,root: root,phrasesOnly: phrasesOnly) }
            try JSONSerialization.data(withJSONObject: ["method":"offscreen synthetic records; not desktop UI verification","snapshots":records],options: [.prettyPrinted,.sortedKeys]).write(to: root.appendingPathComponent(phrasesOnly ? "build/task19-phrases-preview.json" : "build/task19-layers-preview.json"))
            return
        }
        if CommandLine.arguments.contains("--task19-only") {
            var records: [[String:Any]] = []
            for scheme in ["light","dark"] {
                NSApplication.shared.appearance = NSAppearance(named: scheme == "dark" ? .darkAqua : .aqua)
                records += try await task19(scheme: scheme,root: root)
            }
            try JSONSerialization.data(withJSONObject: ["method":"offscreen synthetic records; not desktop UI verification","snapshots":records],options: [.prettyPrinted,.sortedKeys]).write(to: root.appendingPathComponent("build/task19-layout-preview.json"))
            return
        }
        let dictionary = try LocalDictionary(path: root.appendingPathComponent("Resources/ecdict.sqlite").path)
        let engine = DeepSeekEngine(transport: PreviewTransport())
        var records: [[String: Any]] = []
        for scheme in ["light","dark"] {
            NSApplication.shared.appearance = NSAppearance(named: scheme == "dark" ? .darkAqua : .aqua)
            for fixture in ["empty","word","long","ocr","translation","screenshot","history","settings"] {
                let directory = temporary.appendingPathComponent(scheme+"-"+fixture,isDirectory: true)
                try FileManager.default.createDirectory(at: directory,withIntermediateDirectories: true)
                let store = try await seededStore(directory)
                if fixture == "history" {
                    let library = LibraryModel(store: store); library.history = try await store.history()
                    let chat = ChatModel(engine: engine,keyProvider: { "" })
                    let translator = TextTranslationModel(engine: engine,cache: nil,users: nil,keyProvider: { "" })
                    records.append(try await save(MainWindowView(library: library,chat: chat,translator: translator,openSaved: { _,_ in },export: {}),name: "main-history",scheme: scheme,root: root,size: CGSize(width: 820,height: 650)))
                    continue
                }
                if fixture == "settings" {
                    let settings = SettingsModel(cache: nil,userStore: nil)
                    records.append(try await save(SettingsView(model: settings,loadOnAppear: false),name: "settings",scheme: scheme,root: root,size: CGSize(width: Theme.settingsWidth,height: Theme.settingsHeight)))
                    continue
                }
                let model = QueryModel(dictionary: dictionary,oxford: OxfordDictionary(disabled: true),deepSeek: engine,keyProvider: { "" })
                let preferences = PanelPreferences(store: PanelPreferenceFile(url: directory.appendingPathComponent("preferences.plist")))
                preferences.setSelection(true,permissionGranted: true) // fixed preview state; no observer/permission change.
                let overview = PanelOverview(); overview.recent = try await store.history(); overview.favoriteCount = 3
                model.favoriteWords = Set(try await store.favorites().map(\.text))
                if fixture == "word" {
                    model.text = "duplicates"; model.changed()
                    for _ in 0..<100 { if !model.result.isEmpty { break }; try await Task.sleep(nanoseconds: 5_000_000) }
                } else if fixture != "empty" {
                    model.text = "Please close the window before you leave."; model.changed()
                    model.translation = "离开前，请记得关上窗户。"
                    model.status = "来自缓存"; model.sourceLabel = "DeepSeek 翻译"
                    if fixture == "long" { model.translation = Array(repeating: "这是一段用于检查滚动与换行的示例译文。This text checks wrapping and scrolling.",count: 30).joined(separator: "\n") }
                    if fixture == "ocr" { model.text = "Hello 世界 Swift 翻译"; model.ocrOriginal = model.text; model.translation = "你好，世界，Swift 翻译。" }
                    if fixture == "screenshot" { model.ocrOriginal = model.text }
                }
                if fixture == "ocr" || fixture == "screenshot" { guard model.searchFieldText.isEmpty else { throw AppFailure("OCR 顶部输入框不应重复原文") } }
                let presentation = PanelPresentation(); var measured: CGFloat = 260
                let panel = QueryView(model: model,preferences: preferences,presentation: presentation,overview: overview,kind: fixture == "ocr" || fixture == "screenshot" ? .result : .menu,actions: PanelActions(),hide: {},resized: { measured = $0 })
                let name = fixture == "screenshot" ? "floating-screenshot" : "panel-"+fixture
                var record = try await save(panel,name: name,scheme: scheme,root: root,size: CGSize(width: 360,height: 600),measured: { measured })
                record["natural_body_height_pt"] = presentation.bodyHeight; records.append(record)
                model.hide()
            }
            records += try await task9(dictionary,scheme: scheme,root: root)
            records += try await task10(dictionary,scheme: scheme,root: root,temporary: temporary)
            records += try await task11(dictionary,scheme: scheme,root: root,temporary: temporary)
            records += try await task12(dictionary,scheme: scheme,root: root,temporary: temporary)
            records += try await task13(dictionary,scheme: scheme,root: root,temporary: temporary)
            records += try await task14(dictionary,scheme: scheme,root: root,temporary: temporary)
            records += try await task15(dictionary,scheme: scheme,root: root,temporary: temporary)
            records += try await task17(dictionary,scheme: scheme,root: root,temporary: temporary)
        }
        let icon = Theme.statusItemImage()
        for rep in icon.representations.compactMap({ $0 as? NSBitmapImageRep }) {
            if let data = rep.representation(using: .png,properties: [:]) { try data.write(to: root.appendingPathComponent("build/menu-icon-\(rep.pixelsWide == 18 ? "1x" : "2x").png")) }
        }
        let report: [String: Any] = ["method": "offscreen NSHostingView content snapshots; actual ECDICT/OEWN/CC-CEDICT; synthetic history/favorites/translation/OCR result, guide states and onboarding; network forbidden; no KeyStore or real user data; not UI automation or OCR validation","snapshots": records]
        try JSONSerialization.data(withJSONObject: report,options: [.prettyPrinted,.sortedKeys]).write(to: root.appendingPathComponent("build/panel-preview.json"))
    }
}
