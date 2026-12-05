import AppKit
import SwiftUI
import Combine
import ApplicationServices
#if !APP_STORE

@MainActor final class DictionaryAvailability: ObservableObject {
    @Published private(set) var states: [SystemDictionaryKind:SystemDictionaryReadiness] = [:]
    private(set) var revision = 0
    private let status: SystemDictionaryStatus
    private let bilingual: OxfordDictionary,english: OxfordDictionary,thesaurus: OxfordDictionary
    private var pending: Task<[SystemDictionaryKind:SystemDictionaryReadiness],Never>?
    private var pendingTicket = UUID()
    var changed: (() -> Void)?
    init(status: SystemDictionaryStatus,bilingual: OxfordDictionary,english: OxfordDictionary,thesaurus: OxfordDictionary) {
        self.status = status; self.bilingual = bilingual; self.english = english; self.thesaurus = thesaurus
    }
    @discardableResult func refresh() async -> [SystemDictionaryKind:SystemDictionaryReadiness] {
        if pending == nil {
            pendingTicket = UUID()
            pending = Task<[SystemDictionaryKind:SystemDictionaryReadiness],Never> { [status,bilingual,english,thesaurus] in
                _ = await Task.detached(priority: .utility) { status.refresh() }.value
                async let a = bilingual.readiness(),b = english.readiness(),c = thesaurus.readiness()
                return await [.bilingual:a,.english:b,.thesaurus:c]
            }
        }
        let work = pending!,ticket = pendingTicket
        let next = await work.value
        guard ticket == pendingTicket else { return states }
        pending = nil
        if states != next { states = next; revision &+= 1; changed?() }
        return states
    }
}

enum DictionaryGuidePolicy {
    static let refreshInterval: TimeInterval = 1.5
    static let completionDelay: TimeInterval = 2
}
@MainActor final class DictionaryGuideModel: ObservableObject {
    @Published private(set) var states: [SystemDictionaryKind:SystemDictionaryReadiness] = [:]
    @Published private(set) var completed = false
    @Published var notice = ""
    @Published private(set) var hasAccessibility = false
    let settingsSession: DictionarySettingsSession
    private let permission: () -> Bool
    private(set) var showing = false
    private let refresh: () async -> [SystemDictionaryKind:SystemDictionaryReadiness]
    private let clock: () -> TimeInterval
    private let automatic: Bool
    private var poll: Task<Void,Never>?,timer: Task<Void,Never>?
    private var generation = UUID(),nextRefresh: TimeInterval = 0,completionDeadline: TimeInterval?
    var closed: (() -> Void)?
    init(clock: @escaping () -> TimeInterval = { Double(Performance.now())/1_000_000_000 },automatic: Bool = true,settingsSession: DictionarySettingsSession? = nil,permission: @escaping () -> Bool = { AXIsProcessTrusted() },refresh: @escaping () async -> [SystemDictionaryKind:SystemDictionaryReadiness]) {
        self.clock = clock; self.automatic = automatic; self.refresh = refresh
        self.settingsSession = settingsSession ?? DictionarySettingsSession(); self.permission = permission
    }
    func start() { stop(); showing = true; generation = UUID(); nextRefresh = clock(); tick() }
    func stop() { settingsSession.stop(); showing = false; generation = UUID(); poll?.cancel(); poll = nil; timer?.cancel(); timer = nil; completionDeadline = nil; completed = false }
    func dismiss() { stop(); closed?() }
    func tick() {
        guard showing else { return }
        hasAccessibility = permission()
        let now = clock()
        if let deadline = completionDeadline,now >= deadline,poll == nil { dismiss(); return }
        if poll == nil && now >= nextRefresh {
            let current = generation
            nextRefresh = now + DictionaryGuidePolicy.refreshInterval
            poll = Task {
                let next = await refresh()
                guard !Task.isCancelled,showing,current == generation else { return }
                states = next
                completed = next.count == 3 && next.values.allSatisfy { $0 == .available }
                if completed { if completionDeadline == nil { completionDeadline = clock()+DictionaryGuidePolicy.completionDelay } }
                else { completionDeadline = nil }
                poll = nil; schedule()
            }
        }
        schedule()
    }
    private func schedule() {
        guard automatic,showing else { return }
        timer?.cancel()
        guard poll == nil else { return } // The in-flight refresh schedules its successor.
        let due = min(nextRefresh,completionDeadline ?? .infinity)
        let wait = max(0.01,due-clock())
        timer = Task {
            do { try await Task.sleep(nanoseconds: UInt64(wait*1_000_000_000)) } catch { return }
            guard !Task.isCancelled else { return }; tick()
        }
    }
    func openSettings(search: String = "Oxford") {
        hasAccessibility = permission()
        if hasAccessibility { settingsSession.open(search: search) } else { openDictionary() }
    }
    func requestAccessibility() { NSWorkspace.shared.open(SelectionReader.privacyURL) }
    func openDictionary() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Dictionary") else { notice = "未找到系统词典 App"; return }
        NSWorkspace.shared.openApplication(at: url,configuration: NSWorkspace.OpenConfiguration()) { _,_ in }
    }
}

struct DictionaryGuideView: View {
    @ObservedObject var model: DictionaryGuideModel
    var body: some View { DictionaryGuideContents(model: model,session: model.settingsSession) }
}
struct DictionaryGuideContents: View {
    @ObservedObject var model: DictionaryGuideModel
    @ObservedObject var session: DictionarySettingsSession
    var body: some View {
        VStack(alignment: .leading,spacing: Theme.padding) {
            SectionLabel("系统牛津词典 · 启用引导")
            Text("牛津词典来自 macOS 自带的‘词典’App，免费，需要你勾选一次，首次使用会自动下载")
            BrutalRule()
            if let search = session.successQuery,model.hasAccessibility {
                Text("已打开词典设置并搜索 \(search)，请勾选下面对应的词典").textSelection(.enabled).accessibilityIdentifier("dictionary.guide.success")
            } else {
            Text("在屏幕左上角菜单栏点‘词典’→‘设置…’（或按 Command+逗号），在搜索框输入 Oxford，勾选两本英文牛津；再输入 牛津，勾选牛津英汉汉英词典").lineSpacing(6).textSelection(.enabled)
            DictionarySettingsDiagram()
            }
            ForEach(SystemDictionaryKind.allCases,id: \.self) { kind in
                HStack(alignment: .center,spacing: Theme.compact) {
                VStack(alignment: .leading,spacing: 3) {
                    Text(kind == .bilingual ? "牛津英汉汉英词典" : kind.title).font(Theme.font(Theme.body,weight: .bold))
                    Text("搜索："+(kind == .bilingual ? "牛津" : "Oxford")).font(Theme.mono(Theme.caption)).foregroundStyle(Theme.muted)
                    Text(model.states[kind]?.rawValue ?? "正在检查…").font(Theme.font(Theme.caption)).foregroundStyle(Theme.muted).accessibilityIdentifier("dictionary.guide."+kind.rawValue+".status")
                }.frame(maxWidth: .infinity,alignment: .leading)
                Button { model.openSettings(search: kind == .bilingual ? "牛津" : "Oxford") } label: {
                    Text(model.hasAccessibility ? "搜索 "+(kind == .bilingual ? "牛津" : "Oxford") : "打开词典 App").font(Theme.mono(Theme.caption)).padding(Theme.compact)
                }.buttonStyle(BrutalButtonStyle(bordered: true)).disabled(session.busy).accessibilityIdentifier("dictionary.guide.search."+kind.rawValue)
                }.accessibilityElement(children: .contain).accessibilityIdentifier("dictionary.guide."+kind.rawValue)
            }
            if model.completed { Text("已完成").accessibilityIdentifier("dictionary.guide.completed") }
            if !model.notice.isEmpty { MutedText(model.notice) }
            DictionaryGuideActions(model: model,session: model.settingsSession)
        }.padding(Theme.padding).font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).background(Theme.paper).frame(width: 440)
    }
}
struct DictionaryGuideActions: View {
    @ObservedObject var model: DictionaryGuideModel
    @ObservedObject var session: DictionarySettingsSession
    var body: some View {
        VStack(alignment: .leading,spacing: Theme.compact) {
            if session.manual { MutedText("请按上面的手动步骤打开词典设置并搜索").accessibilityIdentifier("dictionary.guide.manual") }
            BrutalCellRow(count: 2) { index in
                if index == 0 { Button { model.openSettings() } label: { Text(model.hasAccessibility ? "打开词典设置" : "打开词典 App").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()).disabled(session.busy).accessibilityIdentifier("dictionary.guide.open") }
                else { Button(action: model.dismiss) { Text("以后再说").brutalCellLabel() }.buttonStyle(BrutalButtonStyle()).accessibilityIdentifier("dictionary.guide.dismiss") }
            }
            if !model.hasAccessibility {
                Button(action: model.requestAccessibility) { Text("开启辅助功能以自动打开设置").font(Theme.font(Theme.caption)).padding(Theme.compact) }.buttonStyle(BrutalButtonStyle()).accessibilityIdentifier("dictionary.guide.permission")
            }
        }
    }
}
struct DictionarySettingsDiagram: View {
    var body: some View {
        VStack(alignment: .leading,spacing: Theme.compact) {
            HStack { Text("菜单栏"); Text("词典").bold(); Text("文件　编辑").foregroundStyle(Theme.muted) }.padding(Theme.compact).frame(maxWidth: .infinity,alignment: .leading).overlay { Rectangle().strokeBorder(Theme.ink,lineWidth: 1) }
            VStack(alignment: .leading,spacing: 6) {
                Text("词典菜单").bold()
                HStack { Text("设置…");Spacer();Text("⌘,") }
            }.font(Theme.mono(Theme.caption)).padding(Theme.compact).frame(width: 180).fixedSize(horizontal: false,vertical: true).overlay { Rectangle().strokeBorder(Theme.ink,lineWidth: 1) }
            HStack { Text("设置搜索框"); Text("Oxford / 牛津").font(Theme.mono(Theme.caption)) }.padding(Theme.compact).frame(maxWidth: .infinity,alignment: .leading).overlay { Rectangle().strokeBorder(Theme.ink,lineWidth: 1) }
        }.font(Theme.font(Theme.caption)).accessibilityLabel("示意：屏幕左上角词典菜单，设置，搜索框输入 Oxford 或牛津")
    }
}
@MainActor final class DictionaryGuideWindow: NSObject,NSWindowDelegate {
    let model: DictionaryGuideModel
    let window: NSWindow
    init(model: DictionaryGuideModel) {
        self.model = model
        window = NSWindow(contentRect: CGRect(x: 0,y: 0,width: 440,height: 680),styleMask: [.titled,.closable],backing: .buffered,defer: false)
        super.init()
        window.title = "启用系统牛津词典"; window.isReleasedWhenClosed = false; window.delegate = self
        window.contentView = FirstMouseHostingView(rootView: ScrollView { DictionaryGuideView(model: model) }); window.center()
        #if DEBUG
        window.setAccessibilityIdentifier("dictionary.guide.window")
        #endif
        model.closed = { [weak self] in self?.window.orderOut(nil) }
    }
    func show() { NSApplication.shared.activate(); window.makeKeyAndOrderFront(nil); model.start() }
    func windowShouldClose(_ sender: NSWindow) -> Bool { model.dismiss(); return false }
}
#endif

enum DictionaryCredits {
    struct Entry: Identifiable {
        let id: String,name: String,license: String,url: URL
        var version = "",sha256 = ""
    }
    static func entries(bundle: Bundle = .main) -> [Entry] {
        let url = bundle.url(forResource: "build-info",withExtension: "json",subdirectory: "Licenses")
        return entries(data: url.flatMap { try? Data(contentsOf: $0) })
    }
    static func entries(data: Data?) -> [Entry] {
        let info = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String:[String:Any]] } ?? [:]
        return [Entry(id: "ecdict",name: "ECDICT",license: "MIT",url: URL(string: "https://github.com/skywind3000/ECDICT")!),
                Entry(id: "wordnet",name: "Open English WordNet",license: "CC BY 4.0 · Princeton WordNet",url: URL(string: "https://github.com/globalwordnet/english-wordnet/releases/tag/2025-edition")!,version: info["wordnet"]?["version"] as? String ?? "2025",sha256: info["wordnet"]?["sha256"] as? String ?? ""),
                Entry(id: "cedict",name: "CC-CEDICT",license: "CC BY-SA 4.0",url: URL(string: "https://www.mdbg.net/chinese/dictionary?page=cc-cedict")!,version: info["cedict"]?["version"] as? String ?? "",sha256: info["cedict"]?["sha256"] as? String ?? "")]
    }
}
