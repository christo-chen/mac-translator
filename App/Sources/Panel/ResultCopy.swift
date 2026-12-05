import SwiftUI
import AppKit

enum EntryCopyFormatter {
    static func english(_ entry: DictionaryEntry) -> String {
        var lines = [entry.word+(entry.phonetic.isEmpty ? "" : " ["+entry.phonetic.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))+"]")]
        lines += DictionaryPresentation.definitions(entry.displayDefinition).map { [$0.label,$0.text].filter { !$0.isEmpty }.joined(separator: " ") }
        if !entry.tags.isEmpty { lines.append("考试："+DictionaryPresentation.exams(entry.tags)) }
        return lines.joined(separator: "\n")
    }
    static func phrase(_ term: String,entries: [DictionaryEntry],examples: [String]) -> String {
        ([term]+entries.map(\.displayDefinition)+examples).filter { !$0.isEmpty }.joined(separator: "\n")
    }
    static func chinese(_ term: String,words: [DictionaryEntry],oxford: String?,cedict: [CEDICTEntry]) -> String {
        #if !APP_STORE
        let native = oxford.map { ChineseOxfordFormatter.entry($0,exampleLimit: 0) }
        let pinyin = native?.pinyin ?? cedict.map(\.pinyin).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: "／")
        #else
        let pinyin = cedict.map(\.pinyin).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.joined(separator: "／")
        #endif
        var lines = [term+(pinyin.isEmpty ? "" : " "+pinyin)]
        if !words.isEmpty { lines += ["英文对应词："]+words.map { $0.word+" "+DictionaryPresentation.reverseMeaning($0) } }
        #if !APP_STORE
        let senses = native?.blocks.compactMap { block -> String? in
            switch block { case .sense(_,let text),.text(let text): return text;default:return nil }
        } ?? cedict.flatMap(\.definitions)
        #else
        let senses = cedict.flatMap(\.definitions)
        #endif
        lines += senses.prefix(3)
        return lines.joined(separator: "\n")
    }
    static func wordnet(_ term: String,parts: [EnglishDictionaryFormatter.Part]) -> String {
        ([term]+parts.flatMap { part in part.senses.map { EnglishPartOfSpeech.display(part.name)+" "+$0.definition } }+["来源：Open English WordNet"]).joined(separator: "\n")
    }
}
@MainActor enum ResultClipboard {
    @discardableResult static func write(_ text: String) -> Bool { NSPasteboard.general.clearContents();return NSPasteboard.general.setString(text,forType: .string) }
}
enum ResultCopyAction: String,CaseIterable,Identifiable {
    case line = "复制这一行",entry = "复制整个词条"
    var id: String { rawValue }
    func text(line: String,whole: String) -> String { self == .line ? line : whole }
}
private struct WholeEntryCopyKey: EnvironmentKey { static let defaultValue = "" }
extension EnvironmentValues {
    var wholeEntryCopy: String { get { self[WholeEntryCopyKey.self] } set { self[WholeEntryCopyKey.self] = newValue } }
}
struct ResultCopyItem: Identifiable {
    let title: String,perform: @MainActor () -> Void
    var id: String { title }
}
struct ResultCopyMenu: ViewModifier {
    let line: String
    @Environment(\.wholeEntryCopy) private var whole
    @MainActor static func items(line: String,whole: String,write: @escaping @MainActor (String) -> Bool = ResultClipboard.write) -> [ResultCopyItem] {
        ResultCopyAction.allCases.map { item in
            let text = item.text(line: line,whole: whole)
            return ResultCopyItem(title: item.rawValue,perform: { _ = write(text) })
        }
    }
    func body(content: Content) -> some View {
        let items = Self.items(line: line,whole: whole)
        return content.contextMenu { ForEach(items) { item in Button(item.title,action: item.perform) } }
    }
}
extension View {
    func resultCopy(_ line: String) -> some View { modifier(ResultCopyMenu(line: line)) }
}
@MainActor final class CopyFeedback: ObservableObject {
    static let duration: TimeInterval = 1.5
    @Published private(set) var copied = false
    private var deadline: TimeInterval?,timer: Task<Void,Never>?
    private let clock: () -> TimeInterval
    private let write: @MainActor (String) -> Bool
    private let automatic: Bool
    init(clock: @escaping () -> TimeInterval = { Double(Performance.now()) / 1_000_000_000 },automatic: Bool = true,write: @escaping @MainActor (String) -> Bool = ResultClipboard.write) {
        self.clock = clock;self.automatic = automatic;self.write = write
    }
    func copy(_ text: String) {
        guard write(text) else { return }
        timer?.cancel();copied = true;deadline = clock()+Self.duration
        if automatic { timer = Task { do { try await Task.sleep(nanoseconds: 1_500_000_000) } catch { return };tick() } }
    }
    func tick() { if let deadline,clock() >= deadline { reset() } }
    func reset() { timer?.cancel();timer = nil;deadline = nil;copied = false }
}
struct CopyEntryButton: View {
    let identity: String,identifier: String,text: () -> String
    @StateObject private var feedback = CopyFeedback()
    var body: some View {
        Button { feedback.copy(text()) } label: { Text(feedback.copied ? "已复制" : "复制").brutalCellLabel() }
            .buttonStyle(BrutalButtonStyle()).accessibilityIdentifier(identifier)
            .onChange(of: identity) { _,_ in feedback.reset() }.onDisappear { feedback.reset() }
    }
}
