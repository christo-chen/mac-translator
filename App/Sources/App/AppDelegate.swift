import AppKit
import ApplicationServices
import Combine

@main enum TranslatorApplication {
    static func main() {
        let started = Performance.now(), app = NSApplication.shared
        let delegate = AppDelegate(started: started)
        app.delegate = delegate
        #if DEBUG
        app.setActivationPolicy(UITestEnvironment.enabled ? .regular : .accessory)
        #else
        app.setActivationPolicy(.accessory)
        #endif
        app.mainMenu = StandardEditMenu.makeMainMenu()
        Theme.installInputAppearance()
        withExtendedLifetime(delegate) { app.run() }
    }
}
@MainActor final class AppDelegate: NSObject,NSApplicationDelegate {
    private let launch: UInt64
    init(started: UInt64) { launch = started; super.init() }
    private var statusItem: NSStatusItem?
    private var statusInteraction: StatusItemInteraction?
    private let hotKeys = GlobalHotKeys()
    private var menuPanel: QueryPanelController?
    private var resultPanel: QueryPanelController?
    private var preferences: PanelPreferences?
    private var updates: UpdateModel?
    private var settingsWindow: SettingsWindowController?
    private var dictionaryAvailability: DictionaryAvailability?
    private var dictionaryGuide: DictionaryGuideWindow?
    private var mainController: MainWindowController?
    private var captions: CaptionWindowController?
    private var automaticSelection: AutomaticSelection?
    private let selectionReader = SelectionReader()
    private let screenshotSelector = ScreenshotSelection()
    private let ocr = OCREngine()
    #if DEBUG
    private var engine: DeepSeekEngine!
    private var testControls: UITestControls?
    #else
    private let engine = DeepSeekEngine()
    #endif
    private var lastExternalPID: pid_t?
    private var activationObserver: NSObjectProtocol?
    private var preferenceSubscription: AnyCancellable?
    private var overviewSubscriptions = Set<AnyCancellable>()
    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            guard let path = Bundle.main.path(forResource: "ecdict",ofType: "sqlite") else { throw AppFailure("App 内缺少词库，请重新运行构建脚本") }
            let dictionary = try LocalDictionary(path: path)
            #if DEBUG
            let testing = try UITestEnvironment.fromArguments()
            UITestEnvironment.current = testing
            let directory: URL, cacheDirectory: URL
            let keyProvider: @Sendable () throws -> String
            if let testing {
                try testing.verifyActivationPolicy()
                UITestInputGuard.install()
                directory = testing.root; cacheDirectory = testing.root
                let free = testing.scenario.hasPrefix("proxy-")
                engine = DeepSeekEngine(transport: UITestTransport(environment: testing),firstTimeout: testing.scenario == "timeout" ? 0.6 : 10,proxyURL: free ? URL(string: "https://proxy.invalid") : nil,deviceID: { "11111111-1111-4111-8111-111111111111" })
                keyProvider = { free || testing.realDictionaries ? "" : "ui-test-placeholder" }
                if !testing.realDictionaries { NSApplication.shared.appearance = NSAppearance(named: testing.appearance == "dark" ? .darkAqua : .aqua) }
            } else {
                directory = try StoragePaths.directory(.applicationSupportDirectory); cacheDirectory = try StoragePaths.directory(.cachesDirectory)
                engine = DeepSeekEngine(); keyProvider = { try KeyStore.read() ?? "" }
            }
            let cache = try TranslationCache(path: cacheDirectory.appendingPathComponent("translations.sqlite").path)
            #else
            let keyProvider: @Sendable () throws -> String = { try KeyStore.read() ?? "" }
            let cache = try TranslationCache(path: StoragePaths.directory(.cachesDirectory).appendingPathComponent("translations.sqlite").path)
            let directory = try StoragePaths.directory(.applicationSupportDirectory)
            #endif
            let dictionaryStatus: SystemDictionaryStatus
            #if DEBUG
            dictionaryStatus = testing == nil || testing?.realDictionaries == true ? .shared : SystemDictionaryStatus { ["dictionary-disabled","dictionary-recommendation"].contains(testing?.scenario ?? "") ? [] : SystemDictionaryKind.allCases.map(\.identifier) }
            #else
            dictionaryStatus = .shared
            #endif
            let users = try UserStore(path: directory.appendingPathComponent("user.sqlite").path)
            let preferences = PanelPreferences(store: PanelPreferenceFile(url: directory.appendingPathComponent("panel-preferences.plist")))
            self.preferences = preferences
            let updates: UpdateModel
            #if DEBUG
            if let testing {
                updates = testing.scenario == "updates" ? UpdateModel(configuration: .init(repository: "christo-chen/mac-translator",currentVersion: "0.2.0"),store: UpdateStateFile(url: directory.appendingPathComponent("updates.plist")),fetcher: UITestUpdateFetcher(),clock: UpdateClock(sleep: { seconds in try await Task.sleep(nanoseconds: UInt64((seconds == UpdateModel.launchDelay ? 0.05 : seconds)*1_000_000_000)) })) : .disabled()
            } else { updates = UpdateModel(configuration: .bundled,store: UpdateStateFile(url: directory.appendingPathComponent("updates.plist"))) }
            #else
            updates = UpdateModel(configuration: .bundled,store: UpdateStateFile(url: directory.appendingPathComponent("updates.plist")))
            #endif
            self.updates = updates
            #if DEBUG
            let dictionaryDisabled = ["dictionary-disabled","dictionary-recommendation"].contains(testing?.scenario ?? "")
            let waiting = testing?.scenario == "dictionary-downloading"
            let oxford = OxfordDictionary(disabled: dictionaryDisabled,fixtures: testing == nil || testing?.realDictionaries == true ? nil : waiting ? [:] : UITestDictionaryFixtures.bilingual,availability: dictionaryStatus)
            let english = OxfordDictionary(disabled: dictionaryDisabled,identifier: OxfordDictionary.englishIdentifier,fixtures: testing == nil || testing?.realDictionaries == true ? nil : waiting ? [:] : UITestDictionaryFixtures.english,availability: dictionaryStatus)
            let thesaurus = OxfordDictionary(disabled: dictionaryDisabled,identifier: OxfordDictionary.thesaurusIdentifier,fixtures: testing == nil || testing?.realDictionaries == true ? nil : waiting ? [:] : UITestDictionaryFixtures.thesaurus,availability: dictionaryStatus)
            let openDictionaries = try testing.flatMap { $0.realDictionaries ? nil : try UITestOpenDictionaries.make(root: $0.root) }
            let wordnet = openDictionaries?.0 ?? WordNetDictionary.bundled,cedict = openDictionaries?.1 ?? CEDICTDictionary.bundled
            let recommendation = testing == nil || ProcessInfo.processInfo.arguments.contains("-UITestDictionaryRecommendation")
            #else
            let oxford = OxfordDictionary(),english = OxfordDictionary(identifier: OxfordDictionary.englishIdentifier),thesaurus = OxfordDictionary(identifier: OxfordDictionary.thesaurusIdentifier)
            let wordnet = WordNetDictionary.bundled,cedict = CEDICTDictionary.bundled
            #endif
            let availability = DictionaryAvailability(status: dictionaryStatus,bilingual: oxford,english: english,thesaurus: thesaurus)
            dictionaryAvailability = availability
            #if DEBUG
            let menuModel = QueryModel(dictionary: dictionary,oxford: oxford,deepSeek: engine,cache: cache,userStore: users,english: english,thesaurus: thesaurus,dictionaryStatus: dictionaryStatus,availability: availability,wordnet: wordnet,cedict: cedict,showDictionaryRecommendation: recommendation,keyProvider: keyProvider)
            let resultModel = QueryModel(dictionary: dictionary,oxford: oxford,deepSeek: engine,cache: cache,userStore: users,english: english,thesaurus: thesaurus,dictionaryStatus: dictionaryStatus,availability: availability,wordnet: wordnet,cedict: cedict,showDictionaryRecommendation: false,keyProvider: keyProvider)
            #else
            let menuModel = QueryModel(dictionary: dictionary,oxford: oxford,deepSeek: engine,cache: cache,userStore: users,english: english,thesaurus: thesaurus,dictionaryStatus: dictionaryStatus,availability: availability,wordnet: wordnet,cedict: cedict)
            let resultModel = QueryModel(dictionary: dictionary,oxford: oxford,deepSeek: engine,cache: cache,userStore: users,english: english,thesaurus: thesaurus,dictionaryStatus: dictionaryStatus,availability: availability,wordnet: wordnet,cedict: cedict,showDictionaryRecommendation: false)
            #endif
            #if DEBUG
            let fundingAllowed = testing == nil || ProcessInfo.processInfo.arguments.contains("-UITestFundingNotice")
            #else
            let fundingAllowed = true
            #endif
            let fundingKey = engine.proxy == nil ? nil : try? keyProvider()
            menuModel.showFundingNotice = AIFundingPolicy.shouldShow(configured: engine.proxy != nil,ownKey: fundingKey,handled: preferences.values.aiFundingHandled,allowed: fundingAllowed)
            if fundingKey?.isEmpty == true {
                do { try engine.proxy?.prepareIdentity() } catch { preferences.notice = error.localizedDescription }
            }
            availability.changed = { [weak menuModel,weak resultModel] in
                menuModel?.dictionaryAvailabilityChanged();resultModel?.dictionaryAvailabilityChanged()
            }
            Task { await english.prewarm() }
            Task { await thesaurus.prewarm() }
            let overview = PanelOverview(store: users)
            let actions = PanelActions(selection: { [weak self] in self?.setAutomaticSelection($0) },screenshot: { [weak self] in self?.screenshot() },textTranslation: { [weak self] in self?.openTranslation() },document: { [weak self] in self?.openDocument() },liveCaption: { [weak self] in self?.toggleCaptions() },wordbook: { [weak self] in self?.openWordbook() },mainWindow: { [weak self] in self?.mainWindow() },settings: { [weak self] in self?.settings() },quit: { NSApplication.shared.terminate(nil) })
            menuPanel = QueryPanelController(model: menuModel,preferences: preferences,kind: .menu,actions: actions,overview: overview,updates: updates)
            resultPanel = QueryPanelController(model: resultModel,preferences: preferences,kind: .result,overview: overview)
            menuPanel?.anchor = { [weak self] in self?.statusAnchor() }
            menuPanel?.ignoredOutsideWindow = { [weak self] in self?.statusItem?.button?.window }
            menuPanel?.ignoresOutsideClick = { [weak self] point in self?.statusInteraction?.ignoresOutsideClick(at: point) ?? false }
            menuPanel?.onHide = { [weak self] in self?.statusInteraction?.cancelExpandedSession() }
            #if DEBUG
            let library = LibraryModel(store: users), chat = ChatModel(engine: engine,keyProvider: keyProvider)
            let translator = TextTranslationModel(engine: engine,cache: cache,users: users,keyProvider: keyProvider)
            #else
            let library = LibraryModel(store: users), chat = ChatModel(engine: engine)
            let translator = TextTranslationModel(engine: engine,cache: cache,users: users)
            #endif
            let documentRequest: DocumentRequest
            let documentReader: DocumentReader
            let captionRecognizer: any CaptionRecognizer
            var captionNamedRefine: CaptionNamedRefine? = nil
            var captionMeteredRefine: CaptionMeteredRefine? = nil
            var captionTemporary: CaptionTranslate? = nil
            var captionReset: @Sendable (CaptionLanguage) async -> Void = { _ in }
            let captionPrepare: CaptionPrepare
            let captionTranslate: CaptionTranslate
            let captionRefine: CaptionRefine
            #if DEBUG
            if testing != nil {
                documentRequest = { try await FeatureTranslation.fakeDocument($0) }
                documentReader = DocumentReader(allowedRoot: testing?.root,ocr: { _ in "测试扫描文档" })
                captionRecognizer = ScriptedCaptionRecognizer()
                let upgraded = testing?.scenario.hasPrefix("caption-") == true
                let missingApple = testing?.scenario == "caption-missing-apple"
                captionPrepare = { _ in }
                captionTranslate = { texts,_,_ in
                    if upgraded { try await Task.sleep(nanoseconds: 80_000_000); if missingApple { throw CaptionServiceError.translationDownload } }
                    return texts.map { (upgraded ? "测试字幕译文（苹果）：" : "测试字幕译文：")+$0 }
                }
                captionRefine = { texts,_,_ in
                    if upgraded { try await Task.sleep(nanoseconds: 2_000_000_000) }
                    return texts.map { (upgraded ? "测试字幕译文（DeepSeek 精修）：" : "测试字幕译文：")+$0 }
                }
            } else {
                documentRequest = FeatureTranslation.request(engine: engine)
                documentReader = DocumentReader(); captionRecognizer = SystemCaptionRecognizer()
                let captionEngine = engine!
                let service = CaptionTranslation(cache: cache,request: FeatureTranslation.request(engine: captionEngine,purpose: .caption,keyProvider: keyProvider),meteredRequest: { messages,segments in
                    try await FeatureTranslation.collect(engine: captionEngine,messages: messages,key: keyProvider(),purpose: .caption,context: AIRequestContext(captionSegments: segments))
                })
                captionReset = { await service.reset($0) }
                captionTemporary = { texts,_,language in try await service.temporary(texts,language: language) }
                captionPrepare = { try await service.prepare($0) }
                captionTranslate = { try await service.translate($0,engine: $1,language: $2) }
                captionNamedRefine = { try await service.refine($0,contexts: $1,language: $3,names: $2) }
                captionMeteredRefine = { try await service.refine($0,contexts: $1,language: $3,names: $2,segments: $4) }
                captionRefine = { try await service.refine($0,contexts: $1,language: $2) }
            }
            #else
            documentRequest = FeatureTranslation.request(engine: engine)
            documentReader = DocumentReader(); captionRecognizer = SystemCaptionRecognizer()
            let captionEngine = engine
            let service = CaptionTranslation(cache: cache,request: FeatureTranslation.request(engine: captionEngine,purpose: .caption,keyProvider: keyProvider),meteredRequest: { messages,segments in
                try await FeatureTranslation.collect(engine: captionEngine,messages: messages,key: keyProvider(),purpose: .caption,context: AIRequestContext(captionSegments: segments))
            })
            captionReset = { await service.reset($0) }
                captionTemporary = { texts,_,language in try await service.temporary(texts,language: language) }
                captionPrepare = { try await service.prepare($0) }
            captionNamedRefine = { try await service.refine($0,contexts: $1,language: $3,names: $2) }
                captionMeteredRefine = { try await service.refine($0,contexts: $1,language: $3,names: $2,segments: $4) }
            captionTranslate = { try await service.translate($0,engine: $1,language: $2) }
            captionRefine = { try await service.refine($0,contexts: $1,language: $2) }
            #endif
            let documentRouting = FeatureTranslation.document(engine: engine,keyProvider: keyProvider)
            let documents = DocumentTranslationModel(reader: documentReader,cache: cache,request: documentRequest,admission: engine.proxy == nil ? nil : documentRouting.0,routedRequest: engine.proxy == nil ? nil : documentRouting.1)
            let captionProxy = engine.proxy
            let refinementAvailable: () -> Bool = {
                guard let key = try? keyProvider() else { return true }
                return !key.isEmpty || captionProxy?.captionAvailable != false
            }
            #if DEBUG
            let captionModel = CaptionModel(recognizer: captionRecognizer,translate: captionTranslate,refine: captionRefine,temporaryTranslate: captionTemporary,namedRefine: captionNamedRefine,meteredRefine: captionMeteredRefine,refinementAvailable: refinementAvailable,prepare: captionPrepare,resetApple: captionReset)
            if testing?.scenario.hasPrefix("caption-") == true { captionModel.engine = .deepSeek }
            captions = CaptionWindowController(model: captionModel,fake: testing != nil)
            #else
            captions = CaptionWindowController(model: CaptionModel(recognizer: captionRecognizer,translate: captionTranslate,refine: captionRefine,temporaryTranslate: captionTemporary,namedRefine: captionNamedRefine,meteredRefine: captionMeteredRefine,refinementAvailable: refinementAvailable,prepare: captionPrepare,resetApple: captionReset))
            #endif
            library.wordsChanged = { [weak menuModel,weak resultModel] in menuModel?.refreshFavorites(); resultModel?.refreshFavorites(); overview.refresh() }
            mainController = MainWindowController(library: library,chat: chat,translator: translator,documents: documents,openSaved: { [weak self] text,result in
                self?.resultPanel?.model.restore(text: text,snapshot: result); self?.resultPanel?.show(nearMouse: true)
            })
            let settingsModel = SettingsModel(cache: cache,userStore: users,dictionaryStatus: dictionaryStatus,availability: availability,engine: engine)
            settingsModel.openDictionaryGuide = { [weak self] in self?.showDictionaryGuide() }
            settingsModel.libraryChanged = { library.refresh(); overview.refresh() }; settingsWindow = SettingsWindowController(model: settingsModel,updates: updates)
            // Keep a pinned empty panel current while settings/history are edited elsewhere.
            // The setting value is published before its existing async persistence finishes.
            settingsModel.$historyEnabled.dropFirst().sink { overview.refresh(historyEnabled: $0) }.store(in: &overviewSubscriptions)
            library.$history.dropFirst().sink { _ in overview.refresh() }.store(in: &overviewSubscriptions)
            for model in [menuModel,resultModel] {
                model.libraryChanged = { library.refresh(); overview.refresh() }
                model.askAI = { [weak self] in self?.mainController?.ask($0) }
                model.openDictionarySettings = { [weak self] in self?.showDictionaryGuide() }; model.openSettings = { [weak self] in self?.settings() }
            }
            translator.libraryChanged = { library.refresh(); overview.refresh() }
            translator.openSettings = { [weak self] in self?.settings() }
            chat.openSettings = { [weak self] in self?.settings() }
            var observesSelections = true
            #if DEBUG
            observesSelections = testing == nil
            #endif
            if observesSelections {
            automaticSelection = AutomaticSelection(preferences: preferences,reader: selectionReader,deliver: { [weak self] text,point in
                self?.resultPanel?.model.receive(text); self?.resultPanel?.show(nearMouse: true,point: point)
            },permissionLost: { [weak self] in self?.showPrivacyError("划词需要辅助功能权限，开关已关闭。",url: SelectionReader.privacyURL) })
            }
            activationObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,object: nil,queue: .main) { [weak self] note in
                if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,app.processIdentifier != ProcessInfo.processInfo.processIdentifier { Task { @MainActor in self?.lastExternalPID = app.processIdentifier } }
            }
            preferenceSubscription = preferences.$values.map(\.pinned).removeDuplicates().sink { [weak self] pinned in
                // A pinned panel becomes an independent floating surface instead of a tracked menu session.
                if pinned { Task { @MainActor in self?.statusInteraction?.cancelExpandedSession() } }
            }
            updates.start()
            createStatusItem()
            hotKeys.action = { [weak self] id in
                let start = Performance.now()
                #if DEBUG
                if id == 1 { UITestEnvironment.current?.entry("optionZ") }
                #endif
                switch id { case 1: self?.menuPanel?.toggle(started: start); case 2: self?.selection(); case 3: self?.screenshot(); case 4: self?.toggleCaptions(); default: break }
            }
            try hotKeys.register(); Performance.shared.record(.startup,since: launch)
            if menuModel.showFundingNotice && !preferences.values.aiFundingHandled { menuPanel?.show() }
            #if DEBUG
            if let testing {
                testControls = UITestControls(openPanel: { [weak self] in
                    testing.entry("fallback"); self?.menuPanel?.show()
                },screenshot: { [weak self] in self?.testScreenshot() },performance: { try? testing.writePerformance() })
            }
            #endif
        } catch { createStatusItem(); showError(error.localizedDescription) }
    }
    private func createStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = Theme.statusItemImage()
        #if DEBUG
        item.button?.setAccessibilityIdentifier("status.menu")
        #endif
        item.button?.toolTip = "Mac Translator · Option + Z"
        let interaction = StatusItemInteraction(isVisible: { [weak self] in self?.menuPanel?.window.isVisible == true },toggle: { [weak self] in
            #if DEBUG
            UITestEnvironment.current?.entry("statusItem")
            #endif
            self?.menuPanel?.toggle()
        },ended: { [weak self] in
            if self?.preferences?.values.pinned != true { self?.menuPanel?.hide() }
        })
        statusInteraction = interaction;statusItem = item;interaction.install(on: item)
    }
    private func statusAnchor() -> MenuPanelAnchor? {
        guard let item = statusItem,item.isVisible,let button = item.button,!button.isHidden,let window = button.window,
              window.isVisible,window.occlusionState.contains(.visible) else { return nil }
        let rect = window.convertToScreen(button.convert(button.bounds,to: nil))
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(rect) }) else { return nil }
        let geometry = PanelScreen(frame: screen.frame,visibleFrame: screen.visibleFrame)
        var notch: CGRect?
        if screen.safeAreaInsets.top > 0,let left = screen.auxiliaryTopLeftArea,let right = screen.auxiliaryTopRightArea,!left.isEmpty,!right.isEmpty {
            notch = CGRect(x: left.maxX,y: screen.frame.maxY-screen.safeAreaInsets.top,width: max(0,right.minX-left.maxX),height: screen.safeAreaInsets.top)
        }
        guard PanelGeometry.validAnchor(rect,on: geometry,excluded: notch) else { return nil }
        return MenuPanelAnchor(rect: rect,screen: geometry)
    }
    private func setAutomaticSelection(_ enabled: Bool) {
        #if DEBUG
        if UITestEnvironment.current != nil { preferences?.setSelection(enabled,permissionGranted: true); return }
        #endif
        let granted = AXIsProcessTrusted()
        preferences?.setSelection(enabled,permissionGranted: granted)
        if enabled && !granted { showPrivacyError("请在系统设置中允许 Mac Translator 使用辅助功能，然后重新打开划词开关。",url: SelectionReader.privacyURL) }
    }
    private func selection() {
        engine.prewarm()
        automaticSelection?.dismiss()
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let pid = front == ProcessInfo.processInfo.processIdentifier ? lastExternalPID : front
        Task {
            do { let text = try await selectionReader.read(pid: pid); resultPanel?.model.receive(text); resultPanel?.show(nearMouse: true) }
            catch {
                if !AXIsProcessTrusted() { showPrivacyError(error.localizedDescription,url: SelectionReader.privacyURL) }
                else { showError(error.localizedDescription) }
            }
        }
    }
    private func screenshot() {
        #if DEBUG
        if UITestEnvironment.current != nil { testScreenshot(); return }
        #endif
        automaticSelection?.dismiss()
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            showPrivacyError("请允许 Mac Translator 录制屏幕，以识别框选区域中的文字。",url: ScreenshotSelection.privacyURL); return
        }
        engine.prewarm() // Overlap connection setup with selection, capture and OCR.
        menuPanel?.hide(); resultPanel?.hide()
        screenshotSelector.select { [weak self] rect in
            guard let self,let rect else { return }
            let started = Performance.now()
            Task {
                do {
                    let image = try await self.screenshotSelector.capture(rect),text = try await self.ocr.recognize(image)
                    Performance.shared.record(.screenshotOCR,since: started)
                    self.resultPanel?.model.receiveOCR(text); self.resultPanel?.show(nearMouse: true)
                } catch { self.showError("截图或文字识别失败，请检查屏幕录制权限后重试。") }
            }
        }
    }
    #if DEBUG
    private func testScreenshot() {
        guard let testing = UITestEnvironment.current else { return }
        menuPanel?.hide(); resultPanel?.hide()
        Task {
            do {
                let image = try UITestEnvironment.screenshotImage()
                let started = Performance.now()
                let text = try await ocr.recognize(image)
                Performance.shared.record(.screenshotOCR,since: started)
                try testing.write(["recognized_text": text,"source": UITestEnvironment.screenshotSource,"used_real_vision": true],name: "ocr.json")
                resultPanel?.model.receiveOCR(text); resultPanel?.show(nearMouse: true)
            } catch {
                try? testing.write(["used_real_vision": true,"domain": (error as NSError).domain,"code": (error as NSError).code],name: "ocr.json")
                resultPanel?.model.receiveOCR(""); resultPanel?.model.status = "真实 Vision 识别失败：\((error as NSError).domain) / \((error as NSError).code)"
                resultPanel?.show(nearMouse: true)
            }
        }
    }
    #endif
    private func openDocument() { if preferences?.values.pinned != true { menuPanel?.hide() }; mainController?.showDocument() }
    private func toggleCaptions() { if preferences?.values.pinned != true { menuPanel?.hide() }; captions?.toggle() }
    private func openTranslation() { if preferences?.values.pinned != true { menuPanel?.hide() }; mainController?.showTranslation() }
    private func mainWindow() { if preferences?.values.pinned != true { menuPanel?.hide() }; mainController?.showHistory() }
    private func openWordbook() { if preferences?.values.pinned != true { menuPanel?.hide() }; mainController?.showWordbook() }
    private func settings(dictionaries: Bool = false) { if preferences?.values.pinned != true { menuPanel?.hide() }; settingsWindow?.show(dictionaries: dictionaries) }
    private func showDictionaryGuide() {
        guard let dictionaryAvailability else { return }
        if dictionaryGuide == nil { dictionaryGuide = DictionaryGuideWindow(model: DictionaryGuideModel { await dictionaryAvailability.refresh() }) }
        dictionaryGuide?.show()
    }
    private func showPrivacyError(_ message: String,url: URL) {
        let alert = NSAlert(); alert.messageText = "需要系统权限"; alert.informativeText = message
        alert.addButton(withTitle: "打开系统设置"); alert.addButton(withTitle: "稍后")
        if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(url) }
    }
    private func showError(_ message: String) { let alert = NSAlert(); alert.messageText = "Mac Translator"; alert.informativeText = message; alert.runModal() }
}
