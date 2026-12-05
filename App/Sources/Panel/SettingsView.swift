import SwiftUI
import AppKit
import ServiceManagement
import Combine

@MainActor final class SettingsModel: ObservableObject {
    @Published var key = ""
    @Published var notice = ""
    #if APP_STORE
    @Published var quotaConsentMessage = ""
    @Published private(set) var accessingKey = false
    private let keyProvider: @Sendable () throws -> String
    #else
    let accessingKey = false
    #endif
    @Published var historyEnabled = true
    @Published var launchAtLogin = false
    #if !APP_STORE
    @Published var dictionaries: [String:Bool] = [:]
    @Published var dictionaryStates: [SystemDictionaryKind:SystemDictionaryReadiness] = [:]
    #endif
    @Published private(set) var aiSource: String?
    @Published private(set) var aiQuota: AIProxyQuota?
    private let engine: DeepSeekEngine?
    private var keyLoaded = false,hasSavedKey = false
    private var quotaTask: Task<Void,Never>?
    private var quotaTicket = UUID()
    #if !APP_STORE
    var openDictionaryGuide: (() -> Void)?
    private let availability: DictionaryAvailability?
    private var dictionarySubscription: AnyCancellable?
    #endif
    @Published var dictionaryFocus = 0
    #if !APP_STORE
    let dictionaryStatus: SystemDictionaryStatus
    #endif
    let userStore: UserStore?
    var libraryChanged: (() -> Void)?
    let cache: TranslationCache?
    #if !APP_STORE
    init(cache: TranslationCache?, userStore: UserStore? = nil,dictionaryStatus: SystemDictionaryStatus = .shared,availability: DictionaryAvailability? = nil,engine: DeepSeekEngine? = nil) {
        self.engine = engine
        self.cache = cache; self.userStore = userStore; self.dictionaryStatus = dictionaryStatus; self.availability = availability
        dictionarySubscription = availability?.$states.sink { [weak self] states in
            guard !states.isEmpty else { return }
            self?.dictionaryStates = states
            self?.dictionaries = Dictionary(uniqueKeysWithValues: states.map { ($0.key.rawValue,$0.value != .disabled) })
        }
    }
    func refreshDictionaries() {
        if let availability { Task { await availability.refresh() }; return }
        dictionaryStatus.refresh()
        dictionaries = Dictionary(uniqueKeysWithValues: SystemDictionaryKind.allCases.map { ($0.rawValue,dictionaryStatus.enabled($0.identifier)) })
        dictionaryStates = Dictionary(uniqueKeysWithValues: SystemDictionaryKind.allCases.map { ($0,dictionaries[$0.rawValue] == true ? .available : .disabled) })
    }
    func openDictionary() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Dictionary") else { notice = "未找到系统词典 App"; return }
        NSWorkspace.shared.openApplication(at: url,configuration: NSWorkspace.OpenConfiguration()) { _,_ in }
    }
    #else
    init(cache: TranslationCache?, userStore: UserStore? = nil, engine: DeepSeekEngine? = nil,
         keyProvider: @escaping @Sendable () throws -> String = { try KeyStore.read() ?? "" }) {
        self.cache = cache
        self.userStore = userStore
        self.engine = engine
        self.keyProvider = keyProvider
    }

    func loadAISettings() {
        guard !accessingKey else { return }
        guard AIConsent.shared.accepted || engine?.proxy != nil else {
            quotaConsentMessage = AIConsentRequired.message
            return
        }
        accessingKey = true
        Task {
            defer { accessingKey = false }
            do {
                key = try await KeyStore.keyForAI(using: keyProvider)
                aiCredentialLoaded(hasOwnKey: !key.isEmpty)
            } catch {
                keyLoaded = false
                aiSource = nil
                aiQuota = nil
                if error is AIConsentRequired { quotaConsentMessage = error.localizedDescription }
                else { notice = error.localizedDescription }
            }
        }
    }
    #endif
    func load() {
        #if APP_STORE
        loadAISettings()
        #else
        refreshDictionaries()
        #if DEBUG
        if UITestEnvironment.current != nil {
            key = ""; launchAtLogin = false
            aiCredentialLoaded(hasOwnKey: false)
            Task { historyEnabled = (try? await userStore?.historyEnabled()) ?? true }
            return
        }
        #endif
        do { key = try KeyStore.read() ?? "";aiCredentialLoaded(hasOwnKey: !key.isEmpty) }
        catch { keyLoaded = false;aiSource = nil;aiQuota = nil;notice = error.localizedDescription }
        #endif
        #if APP_STORE && DEBUG
        if UITestEnvironment.current != nil {
            launchAtLogin = false
            Task { historyEnabled = (try? await userStore?.historyEnabled()) ?? true }
            return
        }
        #endif
        launchAtLogin = SMAppService.mainApp.status == .enabled || SMAppService.mainApp.status == .requiresApproval
        Task { do { historyEnabled = try await userStore?.historyEnabled() ?? true } catch { notice = error.localizedDescription } }
    }
    func aiCredentialLoaded(hasOwnKey: Bool) { keyLoaded = true;hasSavedKey = hasOwnKey;refreshAIStatus() }
    func refreshAIStatus() {
        #if APP_STORE
        quotaConsentMessage = ""
        #endif
        quotaTask?.cancel();quotaTicket = UUID();aiQuota = nil;aiSource = nil
        guard keyLoaded else { return }
        if hasSavedKey { aiSource = "您自己的 API Key";return }
        guard let proxy = engine?.proxy else { return }
        aiSource = "开发者提供的免费额度"
        let ticket = quotaTicket
        quotaTask = Task {
            do {
                let quota = try await proxy.quota()
                guard !Task.isCancelled, ticket == quotaTicket else { return }
                aiQuota = quota
            } catch {
                #if APP_STORE
                if error is AIConsentRequired && ticket == quotaTicket { quotaConsentMessage = error.localizedDescription }
                #endif
            }
        }
    }
    func setHistory(_ enabled: Bool) {
        historyEnabled = enabled
        Task { do { try await userStore?.setHistoryEnabled(enabled) } catch { notice = error.localizedDescription } }
    }
    func clearHistory() { Task { do { try await userStore?.clearHistory(); libraryChanged?(); notice = "历史已清空" } catch { notice = error.localizedDescription } } }
    func setLaunch(_ enabled: Bool) {
        #if DEBUG
        if UITestEnvironment.current != nil { launchAtLogin = false; notice = "UI 测试模式不修改开机自启"; return }
        #endif
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLogin = SMAppService.mainApp.status != .notRegistered
            notice = SMAppService.mainApp.status == .requiresApproval ? "请在系统设置 → 通用 → 登录项中批准开机自启" : "开机自启设置已更新"
        } catch { notice = "开机自启设置失败，请检查 App 位置与签名后重试"; launchAtLogin = SMAppService.mainApp.status == .enabled }
    }
    func save() {
        #if DEBUG
        if UITestEnvironment.current != nil { key = ""; notice = "UI 测试模式不读写钥匙串"; return }
        #endif
        #if APP_STORE
        guard !accessingKey else { return }
        accessingKey = true
        let input = key
        Task {
            defer { accessingKey = false }
            do {
                try await AIConsent.shared.withKeychainAccess { try KeyStore.save(input) }
                let hasKey = !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                KeyStore.hasPersonalKey.send(hasKey)
                aiCredentialLoaded(hasOwnKey: hasKey)
                notice = "已保存到系统钥匙串"
            } catch {
                if error is AIConsentRequired { quotaConsentMessage = error.localizedDescription }
                else { notice = error.localizedDescription }
            }
        }
        #else
        do { try KeyStore.save(key);aiCredentialLoaded(hasOwnKey: !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty);notice = "已保存到系统钥匙串" } catch { notice = error.localizedDescription }
        #endif
    }
    func clearCache() { Task { do { try await cache?.clear(); notice = "缓存已清空" } catch { notice = error.localizedDescription } } }
}
#if !APP_STORE
struct UpdateSettingsSection: View {
    @ObservedObject var updates: UpdateModel
    var body: some View {
        VStack(alignment: .leading,spacing: 0) {
            HStack {
                Text("自动检查更新").font(Theme.font(Theme.control,weight: .bold));Spacer()
                SegmentedSwitch(title: "自动检查更新",isOn: Binding(get: { updates.state.automatic },set: { updates.setAutomatic($0) })).accessibilityIdentifier("settings.updates.automatic")
            }.padding(.horizontal,Theme.padding)
            Text("当前版本 "+updates.configuration.currentVersion).font(Theme.mono(Theme.caption)).foregroundStyle(Theme.muted).padding(Theme.padding).accessibilityIdentifier("settings.updates.version")
            BrutalCellRow(count: 2) { index in
                if index == 0 {
                    Button { updates.manualCheck() } label: { Text("检查更新").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()).disabled(updates.result == .checking).accessibilityIdentifier("settings.updates.check")
                } else {
                    HStack(spacing: Theme.compact) {
                        Text(updates.message).font(Theme.font(Theme.caption)).accessibilityIdentifier("settings.updates.result")
                        if let release = updates.manualRelease {
                            Button("前往下载") { if updates.configuration.safeDownload(release.url) { NSWorkspace.shared.open(release.url) } }.font(Theme.font(Theme.caption)).buttonStyle(BrutalButtonStyle()).accessibilityIdentifier("settings.updates.download")
                        }
                    }.padding(Theme.compact).accessibilityElement(children: .contain)
                }
            }
        }
    }
}
#endif
struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var updates: UpdateModel = .disabled()
    var loadOnAppear = true // Offline previews never read KeyStore or login-item state.
    @FocusState private var keyFocused: Bool
    var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading,spacing: 0) {
                heading("翻译服务 · DeepSeek",first: true)
                if let source = model.aiSource { Text(source).font(Theme.font(Theme.caption)).padding(.horizontal,Theme.padding).padding(.bottom,Theme.compact).accessibilityIdentifier("settings.ai.source") }
                #if APP_STORE
                if !model.quotaConsentMessage.isEmpty {
                    MutedText(model.quotaConsentMessage).padding(.horizontal, Theme.padding)
                    ConsentReviewButton(message: model.quotaConsentMessage, onAgreement: model.loadAISettings)
                        .padding(.horizontal, Theme.padding)
                }
                #endif
                if let quota = model.aiQuota {
                    Text("今日同传精修剩余 \(max(0,Int(quota.caption_seconds/60))) 分钟 · 文档剩余 \(quota.document_count) 次").font(Theme.mono(Theme.caption)).padding(.horizontal,Theme.padding).padding(.bottom,Theme.compact).accessibilityIdentifier("settings.ai.quota")
                }
                SecureField("API Key",text: $model.key).textFieldStyle(.plain).font(Theme.mono(Theme.body)).foregroundStyle(Theme.ink).tint(Theme.ink).focused($keyFocused).brutalField(focused: keyFocused).padding(.horizontal,Theme.padding).padding(.bottom,Theme.padding)
                    .disabled(model.accessingKey)
                    #if DEBUG
                    .accessibilityIdentifier("settings.key")
                    #endif
                BrutalCellRow(count: 2) { index in
                    if index == 0 { Button { model.save() } label: { Text("保存到钥匙串").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()) }
                    else { Button { model.key = ""; model.save() } label: { Text("删除 Key").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()) }
                }.disabled(model.accessingKey)
                #if !APP_STORE
                if BuildCapabilities.dictionaryGuide {
                    VStack(alignment: .leading,spacing: Theme.compact) {
                        heading("系统词典")
                        ForEach(SystemDictionaryKind.allCases,id: \.self) { kind in
                            HStack { Text(kind.title); Spacer(); Text(model.dictionaryStates[kind]?.rawValue ?? "正在检查…").foregroundStyle(Theme.muted) }
                                .padding(.horizontal,Theme.padding).accessibilityElement(children: .combine)
                                #if DEBUG
                                .accessibilityIdentifier("settings.dictionary."+kind.rawValue)
                                #endif
                        }
                        MutedText("打开词典 App → 设置，勾选对应词典；如提示下载请联网下载一次").padding(.horizontal,Theme.padding)
                        BrutalCellRow(count: 2) { index in
                            if index == 0 { Button { model.openDictionaryGuide?() } label: { Text("启用引导").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()).accessibilityIdentifier("settings.dictionaryGuide") }
                            else { Button(action: model.openDictionary) { Text("打开词典 App").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()) }
                        }
                    }.id("system-dictionaries").accessibilityElement(children: .contain)
                        #if DEBUG
                        .accessibilityIdentifier("settings.dictionaries")
                        #endif
                }
                #endif
                heading("记录",first: true)
                HStack {
                    Text("记录历史").font(Theme.font(Theme.control,weight: .bold)); Spacer()
                    SegmentedSwitch(title: "记录历史",isOn: Binding(get: { model.historyEnabled },set: { model.setHistory($0) }))
                        #if DEBUG
                        .accessibilityIdentifier("settings.history")
                        #endif
                }.padding(Theme.padding)
                BrutalCellRow(count: 2) { index in
                    if index == 0 { Button { model.clearCache() } label: { Text("清空翻译缓存").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()) }
                    else { Button { model.clearHistory() } label: { Text("清空历史").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()) }
                }
                heading("启动",first: true)
                HStack {
                    Text("开机自启").font(Theme.font(Theme.control,weight: .bold)); Spacer()
                    SegmentedSwitch(title: "开机自启",isOn: Binding(get: { model.launchAtLogin },set: { model.setLaunch($0) }))
                }.padding(Theme.padding)
                #if !APP_STORE
                if BuildCapabilities.checksUpdates && updates.enabled { heading("更新");UpdateSettingsSection(updates: updates) }
                #endif
                #if APP_STORE
                if BuildCapabilities.requiresAIConsent { AIPrivacySettings(consent: .shared) }
                #endif
                heading("诊断")
                Button {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(Performance.shared.json(),forType: .string); model.notice = "性能数据已复制"
                } label: { Text("复制性能数据").font(Theme.font(Theme.control,weight: .bold)).brutalCellLabel() }.buttonStyle(BrutalButtonStyle(bordered: true)).padding(.horizontal,Theme.padding).padding(.bottom,Theme.padding)
                    #if DEBUG
                    .accessibilityIdentifier("settings.copyPerformance")
                    #endif
                heading("快捷键")
                Text(Shortcut.labels).font(Theme.mono(Theme.caption)).foregroundStyle(Theme.muted).lineSpacing(Theme.lineSpacing(Theme.caption)).padding(Theme.padding)
                if BuildCapabilities.selectionService {
                    MutedText("划词：选中文字后右键 → 服务 → 用 Mac Translator 翻译；可在 系统设置 → 键盘 → 键盘快捷键 → 服务 里设置快捷键").padding(.horizontal, Theme.padding)
                    Button("打开键盘设置") {
                        let keyboard = "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
                        if !NSWorkspace.shared.open(URL(string: keyboard + "?Shortcuts")!) {
                            NSWorkspace.shared.open(URL(string: keyboard)!)
                        }
                    }.buttonStyle(BrutalButtonStyle(bordered: true)).padding(Theme.padding)
                }
                heading("关于 / 致谢")
                DictionaryCreditsView(entries: DictionaryCredits.entries())
                ExpandRow("许可证原文") {
                    Text(Self.licenseText).font(Theme.mono(Theme.caption)).textSelection(.enabled)
                }.padding(Theme.padding)
                if !model.notice.isEmpty { MutedText(model.notice).padding(Theme.padding) }
            }
        }.onChange(of: model.dictionaryFocus,initial: true) { _,_ in if model.dictionaryFocus > 0 { proxy.scrollTo("system-dictionaries",anchor: .top) } }
        }.font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).background(Theme.paper).frame(width: Theme.settingsWidth,height: Theme.settingsHeight).onAppear { if loadOnAppear { model.load() } }
    }
    private static var licenseText: String {
        ["APP-MIT","NOTICE","ECDICT-MIT","OEWN-2025-LICENSE","Princeton-WordNet","CC-CEDICT-BY-SA-4.0"].compactMap {
            Bundle.main.url(forResource: $0,withExtension: "txt",subdirectory: "Licenses").flatMap { try? String(contentsOf: $0,encoding: .utf8) }
        }.joined(separator: "\n\n")
    }
    @ViewBuilder private func heading(_ text: String,first: Bool = false) -> some View {
        if !first { BrutalRule() }
        SectionLabel(text).padding(Theme.padding)
    }
}
@MainActor final class SettingsWindowController {
    private let window: NSWindow
    private let model: SettingsModel
    init(model: SettingsModel,updates: UpdateModel? = nil) {
        self.model = model
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: Theme.settingsWidth, height: Theme.settingsHeight), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        #if DEBUG
        window.setAccessibilityIdentifier("settings.window")
        window.standardWindowButton(.closeButton)?.setAccessibilityIdentifier("settings.close")
        #endif
        window.title = "设置"; window.isReleasedWhenClosed = false
        #if APP_STORE
        let loadOnAppear = AIConsent.shared.accepted
        #else
        let loadOnAppear = true
        #endif
        window.contentView = FirstMouseHostingView(rootView: SettingsView(model: model,updates: updates ?? .disabled(),loadOnAppear: loadOnAppear))
        window.center()
    }
    func show(dictionaries: Bool = false) {
        #if !APP_STORE
        model.refreshDictionaries()
        model.refreshAIStatus()
        #else
        model.load()
        #endif
         NSApplication.shared.activate(); window.makeKeyAndOrderFront(nil); if dictionaries { model.dictionaryFocus &+= 1 } }
}
