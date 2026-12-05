#if !APP_STORE
import Foundation

enum SystemDictionaryReadiness: String,Equatable,Sendable {
    case disabled = "未启用"
    case downloading = "已启用，等待下载"
    case available = "可用"
}

enum SystemDictionaryKind: String,CaseIterable,Sendable {
    case bilingual,english,thesaurus
    var identifier: String {
        switch self { case .bilingual: return OxfordDictionary.identifier; case .english: return OxfordDictionary.englishIdentifier; case .thesaurus: return OxfordDictionary.thesaurusIdentifier }
    }
    var title: String {
        switch self { case .bilingual: return "牛津英汉汉英"; case .english: return "Oxford Dictionary of English"; case .thesaurus: return "Oxford Thesaurus of English" }
    }
}
extension Array where Element == SystemDictionaryKind {
    func asyncMissing(bilingual: OxfordDictionary,english: OxfordDictionary,thesaurus: OxfordDictionary) async -> [SystemDictionaryKind] {
        let states = [await bilingual.isEnabled(),await english.isEnabled(),await thesaurus.isEnabled()]
        return SystemDictionaryKind.allCases.enumerated().compactMap { states[$0.offset] ? nil : $0.element }
    }
}
final class SystemDictionaryStatus: @unchecked Sendable {
    static let shared = SystemDictionaryStatus()
    private let lock = NSLock()
    private let provider: @Sendable () -> [String]
    private var cached: Set<String>?
    private var version = 0
    var revision: Int { lock.lock(); defer { lock.unlock() }; return version }
    init(provider: @escaping @Sendable () -> [String] = {
        CFPreferencesAppSynchronize("com.apple.DictionaryServices" as CFString)
        return CFPreferencesCopyAppValue("DCSActiveDictionaries" as CFString,"com.apple.DictionaryServices" as CFString) as? [String] ?? []
    }) { self.provider = provider }
    func enabled(_ identifier: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if cached == nil { cached = Set(provider()) }; return cached!.contains(identifier)
    }
    @discardableResult func refresh() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let next = Set(provider())
        guard next != cached else { return false }
        cached = next; version &+= 1
        return true
    }
    static func hint(for missing: [SystemDictionaryKind]) -> String? {
        guard !missing.isEmpty else { return nil }
        if missing.count == 3 || missing.contains(.bilingual) { return "启用系统牛津词典可查看详解" }
        return "启用系统词典可查看"+missing.map { $0 == .english ? "英英释义" : "同义词" }.joined(separator: "和")
    }
}
#endif
