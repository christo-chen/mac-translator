import AppKit
import SwiftUI
import Translation
import UniformTypeIdentifiers

@MainActor private final class CaptionViewState: ObservableObject {
    @Published var configuration: TranslationSession.Configuration?
}
private struct CaptionRenderPart: Equatable {
    let revision: Int
    let range: NSRange
    let temporary: Bool
}
private struct CaptionRenderPreference: PreferenceKey {
    static var defaultValue: [CaptionRenderPart] = []
    static func reduce(value: inout [CaptionRenderPart],nextValue: () -> [CaptionRenderPart]) { value += nextValue() }
}
struct CaptionView: View {
    @ObservedObject var model: CaptionModel
    #if APP_STORE
    @ObservedObject private var consent = AIConsent.shared
    #endif
    var end: () -> Void
    var fake: Bool
    @StateObject private var state = CaptionViewState()
    var body: some View {
        VStack(alignment: .leading,spacing: Theme.compact) {
            ScrollView(.horizontal) {
                HStack(spacing: Theme.compact) {
                    choice("音源",values: CaptionSource.allCases,selected: model.source,prefix: "caption.source") { model.changeSource($0) }
                    choice("翻译",values: CaptionEngine.allCases,selected: model.engine,prefix: "caption.engine") { model.engine = $0 }
                    choice("识别语言",values: CaptionLanguage.allCases,selected: model.language,prefix: "caption.language") { model.changeLanguage($0) }
                    Button(action: model.togglePause) { Text(model.paused ? "继续" : "暂停").padding(.horizontal,6).frame(height: 24) }.accessibilityIdentifier("caption.pause")
                    Button(action: end) { Text("结束").padding(.horizontal,6).frame(height: 24) }.accessibilityIdentifier("caption.end")
                }.font(Theme.mono(Theme.caption)).buttonStyle(BrutalButtonStyle(bordered: true))
            }.scrollIndicators(.hidden).frame(height: 28)
            HStack(spacing: 5) {
                Rectangle().fill(model.listening ? Theme.accent : Theme.muted).frame(width: 8,height: 8)
                Text(model.ending ? "结束中" : model.paused ? "已暂停" : model.listening ? "● 收听中" : "准备中").font(Theme.mono(Theme.caption)).foregroundStyle(Theme.muted).accessibilityIdentifier("caption.status")
                if model.temporaryNeedsDownload {
                    Text("临时译文需要苹果翻译语言包").font(Theme.mono(Theme.caption)).foregroundStyle(Theme.muted).accessibilityIdentifier("caption.temporaryNotice")
                    Button(action: downloadTranslation) { Text("下载翻译语言包").font(Theme.mono(Theme.caption)).padding(.horizontal,6).frame(height: 20) }.buttonStyle(BrutalButtonStyle(bordered: true)).accessibilityIdentifier("caption.downloadTranslation")
                }
                if model.refinementFailed { Text("精修失败").font(Theme.mono(Theme.caption)).foregroundStyle(Theme.muted).accessibilityIdentifier("caption.refinementNotice") }
            }.frame(maxWidth: .infinity,minHeight: 20,alignment: .leading)
            recentText(model.originalDisplay.isEmpty ? "等待语音…" : model.originalDisplay,size: Theme.captionOriginal,color: Theme.mutedNS,identifier: "caption.original",lines: model.notice.isEmpty ? 2 : 1)
            VStack(spacing: 0) {
                if model.temporaryTranslation.isEmpty || (!model.lines.isEmpty && model.notice.isEmpty) {
                    recentText(model.translatedDisplay.isEmpty ? "等待译文…" : model.translatedDisplay,size: Theme.captionTranslation,color: Theme.inkNS,identifier: "caption.translation",lines: model.temporaryTranslation.isEmpty ? 2 : 1,spans: model.translationSpans,state: model.refinementStatus)
                }
                if !model.temporaryTranslation.isEmpty {
                    recentText(model.temporaryTranslation.trimmingCharacters(in: .whitespacesAndNewlines)+"…",size: Theme.captionTranslation,color: Theme.mutedNS,identifier: "caption.temporary",lines: 2)
                }
            }
            if !model.notice.isEmpty {
                HStack {
                    Text(model.notice).lineLimit(2).font(Theme.font(Theme.caption)).foregroundStyle(Theme.muted).accessibilityIdentifier("caption.notice")
                    if let url = model.serviceError?.privacyURL { Button("打开系统设置") { NSWorkspace.shared.open(url) } }
                    #if APP_STORE
                    ConsentReviewButton(message: model.notice) { model.notice = "" }
                    #endif
                    if model.serviceError == .speechDownload { Button("下载语音模型") { if fake { model.notice = "测试模型已就绪" } else { model.downloadSpeech() } } }
                    if model.serviceError == .translationDownload && !model.temporaryNeedsDownload {
                        Button("下载翻译语言包",action: downloadTranslation)
                    }
                }.buttonStyle(BrutalButtonStyle(bordered: true))
            }
        }.padding(Theme.compact).frame(maxWidth: .infinity,maxHeight: .infinity,alignment: .topLeading).foregroundStyle(Theme.ink).background(Theme.paper).padding(Theme.border).background(Theme.paper)
            .overlay { Rectangle().strokeBorder(Theme.ink,lineWidth: Theme.border).allowsHitTesting(false) }
            #if APP_STORE
            .onChange(of: consent.declined) { _, declined in
                // A subtitle's refinement deadline may expire while the disclosure is open.
                if declined && model.engine == .deepSeek { model.notice = AIConsentRequired.message }
            }
            #endif
            .onPreferenceChange(CaptionRenderPreference.self) { parts in
                let revision = model.displayRevision
                guard !parts.isEmpty,parts.allSatisfy({ $0.revision == revision }) else { return }
                let range = parts.first(where: { !$0.temporary })?.range, temporary = parts.contains(where: \.temporary)
                DispatchQueue.main.async { model.didRender(revision: revision,formalRange: range,temporaryVisible: temporary) }
            }
            .translationTask(state.configuration) { session in
                do { try await session.prepareTranslation(); await MainActor.run { model.translationPrepared(); state.configuration = nil } }
                catch { await MainActor.run { model.notice = error.localizedDescription; state.configuration = nil } }
            }
    }
    private func downloadTranslation() {
        if fake { model.translationPrepared() }
        else { state.configuration = CaptionAppleSession.configuration(source: Locale.Language(identifier: model.language.sourceCode),target: Locale.Language(identifier: model.language.targetCode)) }
    }
    private func recentText(_ text: String,size: CGFloat,color: NSColor,identifier: String,lines: Int = 2,spans: [(range: NSRange,mutable: Bool)] = [],state: String? = nil) -> some View {
        GeometryReader { geometry in
            let slice = CaptionTextLayout.slice(text,width: geometry.size.width,size: size,lines: lines)
            let styled = CaptionTextLayout.styled(range: slice.range,displayed: slice.text,size: size,color: color,spans: spans)
            captionText(styled,text: slice.text,state: state,identifier: identifier).lineLimit(lines)
                .frame(maxWidth: .infinity,maxHeight: .infinity,alignment: .topLeading)
                .preference(key: CaptionRenderPreference.self,value: identifier == "caption.original" || slice.range.length == 0 ? [] : [CaptionRenderPart(revision: model.displayRevision,range: slice.range,temporary: identifier == "caption.temporary")])
        }.frame(height: ceil(size*1.3*CGFloat(lines)))
    }
    @ViewBuilder private func captionText(_ styled: NSAttributedString,text: String,state: String?,identifier: String) -> some View {
        if let state {
            Text(AttributedString(styled)).accessibilityIdentifier(identifier).accessibilityLabel(text).accessibilityValue(state)
        } else { Text(AttributedString(styled)).accessibilityIdentifier(identifier) }
    }
    private func choice<T: RawRepresentable & Hashable>(_ label: String,values: [T],selected: T,prefix: String,action: @escaping (T) -> Void) -> some View where T.RawValue == String {
        HStack(spacing: 0) {
            Text(label).padding(.horizontal,4)
            ForEach(Array(values.enumerated()),id: \.element) { index,value in
                if index > 0 { Rectangle().fill(Theme.ink).frame(width: Theme.border,height: 22) }
                Button { action(value) } label: { Text(value.rawValue).padding(.horizontal,5).frame(height: 24) }
                    .buttonStyle(BrutalButtonStyle(selected: value == selected)).accessibilityIdentifier(prefix+".\(index)")
                    .accessibilityAddTraits(value == selected ? .isSelected : [])
            }
        }.overlay { Rectangle().strokeBorder(Theme.ink,lineWidth: Theme.border).allowsHitTesting(false) }
    }
}
private final class CaptionPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
@MainActor final class CaptionWindowController: NSObject, NSWindowDelegate {
    let window: NSPanel
    let model: CaptionModel
    private var ending = false
    init(model: CaptionModel,fake: Bool = false) {
        self.model = model
        window = CaptionPanel(contentRect: NSRect(x: 0,y: 0,width: 860,height: 220),styleMask: [.borderless,.resizable,.nonactivatingPanel],backing: .buffered,defer: false)
        super.init()
        window.title = "同传字幕"; window.setAccessibilityIdentifier("caption.window")
        window.level = .screenSaver; window.collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        window.isFloatingPanel = true; window.hidesOnDeactivate = false; window.isReleasedWhenClosed = false
        window.becomesKeyOnlyIfNeeded = true
        window.isOpaque = true; window.backgroundColor = Theme.paperNS; window.hasShadow = false
        window.isMovableByWindowBackground = true; window.contentMinSize = NSSize(width: 400,height: 220)
        window.contentMaxSize = NSSize(width: 20000,height: 220); window.delegate = self
        window.contentView = FirstMouseHostingView(rootView: CaptionView(model: model,end: { [weak self] in self?.end() },fake: fake))
        model.rendered = { [weak panel = window] in panel?.contentView?.layoutSubtreeIfNeeded(); panel?.contentView?.displayIfNeeded() }
    }
    func toggle() { if model.active { end() } else if !ending { show() } }
    func show() {
        let point = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) ?? NSScreen.main {
            let frame = screen.visibleFrame, width = frame.width*0.6
            window.setFrame(NSRect(x: frame.midX-width/2,y: frame.minY+32,width: width,height: 220),display: false)
        }
        window.orderFrontRegardless(); model.start()
    }
    func end() {
        guard !ending else { return }; ending = true
        model.end { [weak self] in self?.offerSave() }
    }
    private func offerSave() {
        guard !model.lines.isEmpty else { ending = false; window.orderOut(nil); return }
        let alert = NSAlert(); alert.messageText = "保存同传记录？"; alert.addButton(withTitle: "保存记录"); alert.addButton(withTitle: "不保存")
        alert.beginSheetModal(for: window) { [weak self] result in
            guard let self else { return }
            if result == .alertFirstButtonReturn { self.save() }
            else { self.ending = false; self.window.orderOut(nil) }
        }
    }
    private func save() {
        let text = model.export()
        func write(_ url: URL) {
            do { try text.write(to: url,atomically: true,encoding: .utf8); ending = false; window.orderOut(nil) }
            catch { model.notice = "保存失败：\(error.localizedDescription)"; ending = false }
        }
        #if DEBUG
        if let testing = UITestEnvironment.current { write(testing.root.appendingPathComponent("captions.md")); return }
        #endif
        let panel = NSSavePanel(); panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = "同传记录-"+Date().formatted(.iso8601.year().month().day())+".md"
        panel.beginSheetModal(for: window) { response in
            if response == .OK,let url = panel.url { write(url) }
            else { self.ending = false; self.window.orderOut(nil) }
        }
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { end(); return false }
}

#if DEBUG
@MainActor final class ScriptedCaptionRecognizer: CaptionRecognizer {
    private var task: Task<Void,Never>?
    private var sequence = 0
    func start(source: CaptionSource,language: CaptionLanguage,update: @escaping (CaptionUpdate) -> Void,failure: @escaping (Error) -> Void) async throws {
        task?.cancel(); sequence += 1; let key = "script-\(sequence)"
        task = Task {
            if UITestEnvironment.current?.scenario.hasPrefix("caption-") == true {
                let text = language == .english ? "When night comes, I cannot sleep" : "到了晚上，我总是难以入睡"
                update(CaptionUpdate(key: key,text: text,final: false))
                try? await Task.sleep(nanoseconds: 3_500_000_000); guard !Task.isCancelled else { return }
                update(CaptionUpdate(key: key,text: text+(language == .english ? "." : "。"),final: true)); return
            }
            let text = language == .english ? "This is a scripted caption." : "这是一条测试字幕。"
            update(CaptionUpdate(key: key,text: String(text.prefix(8)),final: false))
            try? await Task.sleep(nanoseconds: 300_000_000); guard !Task.isCancelled else { return }
            update(CaptionUpdate(key: key,text: text,final: true))
        }
    }
    func stop() async { task?.cancel(); task = nil }
    func download(language: CaptionLanguage) async throws {}
}
#endif
