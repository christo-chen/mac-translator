import SwiftUI
import AppKit
import UniformTypeIdentifiers

@MainActor private final class MainSelection: ObservableObject {
    @Published var history: Int?
    @Published var word: String?
}

struct MainWindowView: View {
    @ObservedObject var library: LibraryModel
    @ObservedObject var chat: ChatModel
    @ObservedObject var translator: TextTranslationModel
    @ObservedObject var documents = DocumentTranslationModel(cache: nil,request: { _ in throw AppFailure("未配置文档翻译") })
    var chooseDocument: () -> Void = {}
    var exportDocument: () -> Void = {}
    var openSaved: (String,String) -> Void
    var export: () -> Void
    @StateObject private var selection = MainSelection()
    @FocusState private var searchFocused: Bool
    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                navigation("翻译",tab: 3,identifier: "tab.translation")
                navigation("文档",tab: 4,identifier: "tab.document")
                navigation("历史",tab: 0,identifier: "tab.history")
                navigation("单词本",tab: 1,identifier: "tab.wordbook")
                navigation("问 AI",tab: 2,identifier: "tab.chat")
                Spacer(minLength: 0)
            }.frame(width: 130).overlay(alignment: .trailing) { Rectangle().fill(Theme.ink).frame(width: Theme.border) }
            Group {
                switch library.tab {
                case 0: history
                case 1: wordbook
                case 2: ChatView(model: chat)
                case 4: DocumentView(model: documents,choose: chooseDocument,export: exportDocument)
                default: TextTranslationView(model: translator)
                }
            }.padding(Theme.padding).frame(maxWidth: .infinity,maxHeight: .infinity,alignment: .topLeading)
        }.font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).background(Theme.paper).frame(minWidth: 720,minHeight: 540)
            .onAppear { library.refresh() }.onChange(of: library.search) { _,_ in library.refresh() }
            .overlay(alignment: .bottom) {
                if !library.notice.isEmpty { Text(library.notice).font(Theme.font(Theme.caption)).padding(Theme.padding).background(Theme.paper).overlay { Rectangle().strokeBorder(Theme.ink,lineWidth: Theme.border) }.padding(Theme.padding) }
            }
    }
    private func navigation(_ title: String,tab: Int,identifier: String) -> some View {
        Button { library.tab = tab } label: { Text(title).font(Theme.mono(Theme.shortcut)).frame(maxWidth: .infinity,minHeight: 52,alignment: .leading).padding(.horizontal,Theme.padding) }
            .buttonStyle(BrutalButtonStyle(selected: library.tab == tab)).accessibilityAddTraits(library.tab == tab ? .isSelected : [])
            .overlay(alignment: .bottom) { BrutalRule() }
            #if DEBUG
            .accessibilityIdentifier(identifier)
            #endif
    }
    private var search: some View {
        TextField("搜索原文或释义",text: $library.search).textFieldStyle(.plain).font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).tint(Theme.ink).focused($searchFocused).brutalField(focused: searchFocused)
            #if DEBUG
            .accessibilityIdentifier("library.search")
            #endif
    }
    private var history: some View {
        VStack(alignment: .leading,spacing: Theme.padding) {
            SectionLabel("历史")
            search
            HStack {
                SectionLabel("历史记录"); Spacer()
                Button { library.clearHistory() } label: { Text("清空历史").font(Theme.mono(Theme.caption)).padding(Theme.compact) }.buttonStyle(BrutalButtonStyle(bordered: true))
                    #if DEBUG
                    .accessibilityIdentifier("history.clear")
                    #endif
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(library.history) { record in
                        HStack(spacing: 0) {
                            Button { selection.history = record.id; openSaved(record.text,record.plainResult) } label: {
                                VStack(alignment: .leading,spacing: 6) {
                                    Text(record.text).font(Theme.font(Theme.body,weight: .bold)).lineLimit(2)
                                    MutedText(record.plainResult).lineLimit(2)
                                    MutedText(record.created.formatted(),monospaced: true)
                                }.padding(Theme.padding).frame(maxWidth: .infinity,alignment: .leading)
                            }.buttonStyle(BrutalButtonStyle(selected: selection.history == record.id))
                                #if DEBUG
                                .accessibilityIdentifier("history.source.\(record.id)")
                                #endif
                            Button { library.deleteHistory(record.id) } label: { Text("删除").font(Theme.mono(Theme.caption)).padding(Theme.compact) }.buttonStyle(BrutalButtonStyle(selected: selection.history == record.id))
                                #if DEBUG
                                .accessibilityIdentifier("history.delete.\(record.id)")
                                #endif
                        }.background(selection.history == record.id ? Theme.ink : Theme.paper).accessibilityElement(children: .contain)
                            #if DEBUG
                            .accessibilityIdentifier("history.row.\(record.id)")
                            #endif
                        BrutalRule(thin: true)
                    }
                }
            }
            #if DEBUG
            .accessibilityIdentifier("history.list")
            #endif
        }
    }
    private var wordbook: some View {
        VStack(alignment: .leading,spacing: Theme.padding) {
            SectionLabel("单词本")
            search
            HStack {
                SectionLabel("收藏的词"); Spacer()
                Button(action: export) { Text("导出 CSV…").font(Theme.mono(Theme.caption)).padding(Theme.compact) }.buttonStyle(BrutalButtonStyle(bordered: true))
                    #if DEBUG
                    .accessibilityIdentifier("wordbook.export")
                    #endif
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(library.words) { word in
                        HStack(spacing: 0) {
                            Button { selection.word = word.text; openSaved(word.text,word.plainResult) } label: {
                                VStack(alignment: .leading,spacing: 6) {
                                    Text(word.text).font(Theme.font(Theme.body,weight: .bold))
                                    MutedText(word.plainResult).lineLimit(3)
                                }.padding(Theme.padding).frame(maxWidth: .infinity,alignment: .leading)
                            }.buttonStyle(BrutalButtonStyle(selected: selection.word == word.text))
                                #if DEBUG
                                .accessibilityIdentifier("wordbook.source.\(word.text)")
                                #endif
                            Button { library.deleteWord(word.text) } label: { Text("删除").font(Theme.mono(Theme.caption)).padding(Theme.compact) }.buttonStyle(BrutalButtonStyle(selected: selection.word == word.text))
                                #if DEBUG
                                .accessibilityIdentifier("wordbook.delete.\(word.text)")
                                #endif
                        }.background(selection.word == word.text ? Theme.ink : Theme.paper).accessibilityElement(children: .contain)
                            #if DEBUG
                            .accessibilityIdentifier("wordbook.row.\(word.text)")
                            #endif
                        BrutalRule(thin: true)
                    }
                }
            }
            #if DEBUG
            .accessibilityIdentifier("wordbook.list")
            #endif
        }
    }
}
struct ChatView: View {
    @ObservedObject var model: ChatModel
    @FocusState private var inputFocused: Bool
    var body: some View {
        VStack(alignment: .leading,spacing: Theme.padding) {
            SectionLabel("问 AI")
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: Theme.padding) {
                        if model.turns.isEmpty { MutedText("询问词义、用法或翻译问题。对话仅保留在本次运行期间。").frame(maxWidth: .infinity,alignment: .leading) }
                        ForEach(model.turns) { turn in
                            VStack(spacing: Theme.padding) {
                                HStack {
                                    Spacer(minLength: 60)
                                    Text(turn.user).textSelection(.enabled).lineSpacing(Theme.lineSpacing(Theme.body)).padding(Theme.padding).overlay { Rectangle().strokeBorder(Theme.ink,lineWidth: Theme.border) }
                                        #if DEBUG
                                        .accessibilityIdentifier("chat.user.\(turn.id)")
                                        #endif
                                }
                                HStack {
                                    VStack(alignment: .leading,spacing: Theme.compact) {
                                        SectionLabel("DeepSeek")
                                        Text(turn.assistant.isEmpty ? "…" : turn.assistant).textSelection(.enabled).lineSpacing(Theme.lineSpacing(Theme.body))
                                            #if DEBUG
                                            .accessibilityIdentifier("chat.assistant.\(turn.id)")
                                            #endif
                                        if !turn.complete && !model.isLoading { MutedText("未完成的回答") }
                                    }.padding(Theme.padding).overlay(alignment: .leading) { Rectangle().fill(Theme.ink).frame(width: Theme.border) }
                                    Spacer(minLength: 50)
                                }
                            }.id(turn.id)
                        }
                    }
                }.onChange(of: model.turns) { _,_ in if let id = model.turns.last?.id { proxy.scrollTo(id,anchor: .bottom) } }
            }
            if !model.errorMessage.isEmpty {
                HStack {
                    #if APP_STORE
                    ConsentReviewButton(message: model.errorMessage, onAgreement: model.continueAfterConsent)
                    #endif
                    MutedText(model.errorMessage); Spacer()
                    Button { model.openSettings?() } label: { Text("打开设置").padding(Theme.compact) }.buttonStyle(BrutalButtonStyle(bordered: true))
                }
            }
            HStack(alignment: .bottom,spacing: 0) {
                TextField("输入问题",text: $model.draft,axis: .vertical).lineLimit(2...5).textFieldStyle(.plain).font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).tint(Theme.ink).focused($inputFocused).brutalField(focused: inputFocused).onSubmit { model.send() }
                    #if DEBUG
                    .accessibilityIdentifier("chat.input")
                    #endif
                if model.isLoading {
                    Button { model.stop() } label: { Text("停止").font(Theme.font(Theme.control,weight: .bold)).padding(Theme.padding) }.buttonStyle(BrutalButtonStyle(bordered: true))
                        #if DEBUG
                        .accessibilityIdentifier("chat.stop")
                        #endif
                } else {
                    Button { model.send() } label: { Text("发送").font(Theme.font(Theme.control,weight: .bold)).padding(Theme.padding) }.disabled(model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty).buttonStyle(BrutalButtonStyle(bordered: true))
                        #if DEBUG
                        .accessibilityIdentifier("chat.send")
                        #endif
                }
            }
        }.font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).background(Theme.paper)
    }
}
@MainActor final class MainWindowController {
    let window: NSWindow
    let library: LibraryModel
    let chat: ChatModel
    let translator: TextTranslationModel
    let documents: DocumentTranslationModel
    init(library: LibraryModel, chat: ChatModel, translator: TextTranslationModel, documents: DocumentTranslationModel? = nil, openSaved: @escaping (String,String) -> Void) {
        self.library = library; self.chat = chat; self.translator = translator
        self.documents = documents ?? DocumentTranslationModel(cache: nil,request: { _ in throw AppFailure("未配置文档翻译") })
        window = NSWindow(contentRect: NSRect(x: 0,y: 0,width: 820,height: 650), styleMask: [.titled,.closable,.miniaturizable,.resizable], backing: .buffered, defer: false)
        #if DEBUG
        window.setAccessibilityIdentifier("main.window")
        window.standardWindowButton(.closeButton)?.setAccessibilityIdentifier("main.close")
        #endif
        window.title = "Mac Translator"; window.isReleasedWhenClosed = false; window.center()
        window.contentView = FirstMouseHostingView(rootView: MainWindowView(library: library, chat: chat, translator: translator, documents: self.documents, chooseDocument: { [weak self] in self?.chooseDocument() }, exportDocument: { [weak self] in self?.exportDocument() }, openSaved: openSaved, export: { [weak self] in self?.export() }))
    }
    func show() {
        library.refresh(); NSApplication.shared.activate(); window.makeKeyAndOrderFront(nil)
        #if DEBUG
        if UITestEnvironment.current != nil {
            DispatchQueue.main.async { [weak self] in
                guard let content = self?.window.contentView else { return }
                content.layoutSubtreeIfNeeded(); UITestTabIdentifiers.apply(to: content)
            }
        }
        #endif
    }
    func showDocument() { library.tab = 4; show() }
    func showTranslation() { library.tab = 3; show() }
    func showHistory() { library.tab = 0; show() }
    func showWordbook() { library.tab = 1; show() }
    func ask(_ word: String) { library.tab = 2; chat.about(word); show() }
    private func chooseDocument() {
        #if DEBUG
        if let testing = UITestEnvironment.current {
            let url = testing.root.appendingPathComponent("sample.md")
            do { try "# Sample\n\nThis is a short document.\n\nSecond paragraph with `code`.".write(to: url,atomically: true,encoding: .utf8); documents.read(url) }
            catch { documents.notice = error.localizedDescription }
            return
        }
        #endif
        let panel = NSOpenPanel(); panel.allowsMultipleSelection = false; panel.canChooseDirectories = false
        panel.allowedContentTypes = ["pdf","png","jpg","jpeg","heic","tiff","docx","txt","md"].compactMap { UTType(filenameExtension: $0) }
        panel.beginSheetModal(for: window) { [weak self] response in if response == .OK,let url = panel.url { self?.documents.read(url) } }
    }
    private func exportDocument() {
        guard let document = documents.document else { return }
        if documents.incomplete {
            let alert = NSAlert(); alert.messageText = "有未完成或失败的段落"; alert.informativeText = "导出时这些段落将标为（未翻译）。"
            alert.addButton(withTitle: "仍然导出"); alert.addButton(withTitle: "取消")
            alert.beginSheetModal(for: window) { [weak self] result in if result == .alertFirstButtonReturn { self?.saveDocument(document) } }; return
        }
        saveDocument(document)
    }
    private func saveDocument(_ document: DocumentContent) {
        func write(_ url: URL) { do { try DocumentText.export(document).write(to: url,atomically: true,encoding: .utf8); documents.notice = "已导出 Markdown" } catch { documents.notice = "导出失败：\(error.localizedDescription)" } }
        #if DEBUG
        if let testing = UITestEnvironment.current { write(testing.root.appendingPathComponent("document-bilingual.md")); return }
        #endif
        let panel = NSSavePanel(); panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = (document.name as NSString).deletingPathExtension+"-双语.md"
        panel.beginSheetModal(for: window) { response in if response == .OK,let url = panel.url { write(url) } }
    }
    private func export() {
        #if DEBUG
        if let testing = UITestEnvironment.current {
            Task { @MainActor in
                do {
                    let csv = try await library.store.exportCSV()
                    try csv.write(to: testing.root.appendingPathComponent("wordbook.csv"),atomically: true,encoding: .utf8)
                    library.notice = "已导出单词本"
                } catch { library.notice = "导出失败：\(error.localizedDescription)" }
            }
            return
        }
        #endif
        let panel = NSSavePanel(); panel.allowedContentTypes = [.commaSeparatedText]; panel.nameFieldStringValue = "单词本.csv"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do { let csv = try await self.library.store.exportCSV(); try csv.write(to: url, atomically: true, encoding: .utf8); self.library.notice = "已导出单词本" }
                catch { self.library.notice = "导出失败：\(error.localizedDescription)" }
            }
        }
    }
}
