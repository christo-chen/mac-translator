import Foundation
import CoreServices
import Darwin

// Optional private ABI verified against the local SDK exports and the phase-0 probe.
// Retain the collection/object for as long as its raw dictionary pointer is used.
actor OxfordDictionary: TranslationEngine {
    static let identifier = "com.apple.dictionary.zh_CN-en.OCD"
    // Verified from installed bundles and DCSDictionaryGetIdentifier on 2026-11-20.
    static let englishIdentifier = "com.apple.dictionary.ODE"
    static let thesaurusIdentifier = "com.apple.dictionary.OTE"
    private let dictionaryIdentifier: String
    private let metric: Metric
    private let fixtures: [String: String]?
    private let disabled: Bool
    private let availability: SystemDictionaryStatus
    private let fixtureUsesAvailability: Bool
    private var availabilityRevision = -1
    private var attempted = false
    private var retained: CFTypeRef?
    private var pointer: UnsafeRawPointer?
    private var library: UnsafeMutableRawPointer?
    private var lastReadiness: SystemDictionaryReadiness?
    private let readinessProbe: (@Sendable () -> Bool)?
    /// Resource load attempts, including injected resources, for cache regression checks.
    private(set) var loadCount = 0
    init(disabled: Bool = false, identifier: String = OxfordDictionary.identifier, fixtures: [String: String]? = nil,availability: SystemDictionaryStatus? = nil,readinessProbe: (@Sendable () -> Bool)? = nil) {
        self.availability = availability ?? .shared
        fixtureUsesAvailability = availability != nil
        self.readinessProbe = readinessProbe
        self.disabled = disabled; self.dictionaryIdentifier = identifier; self.fixtures = fixtures
        metric = identifier == Self.englishIdentifier ? .detailEnglish : identifier == Self.thesaurusIdentifier ? .detailSynonyms : .oxford
    }
    func isEnabled() -> Bool { !disabled && ((fixtures != nil && !fixtureUsesAvailability) || availability.enabled(dictionaryIdentifier)) }
    /// Probe the resource independently of the user's current word. A missing entry
    /// is not evidence that the entire dictionary is waiting for a download.
    func readiness(retryUnavailable: Bool = true) -> SystemDictionaryReadiness {
        guard isEnabled() else { lastReadiness = .disabled; return .disabled }
        if let readinessProbe { lastReadiness = readinessProbe() ? .available : .downloading; return lastReadiness! }
        if retryUnavailable && lastReadiness == .downloading {
            attempted = false; retained = nil; pointer = nil
        }
        let ready = read("commit") != nil || read("apple") != nil
        lastReadiness = ready ? .available : .downloading
        return lastReadiness!
    }
    private func load() {
        let revision = availability.revision
        if availabilityRevision != revision { availabilityRevision = revision; attempted = false; retained = nil; pointer = nil }
        guard !attempted,isEnabled() else { return }; attempted = true; loadCount += 1
        if fixtures != nil { return }
        typealias CopyAvailable = @convention(c) () -> Unmanaged<CFTypeRef>?
        typealias GetID = @convention(c) (UnsafeRawPointer) -> Unmanaged<CFString>?
        typealias Create = @convention(c) (CFURL) -> Unmanaged<CFTypeRef>?
        guard availability.enabled(dictionaryIdentifier),
              let handle = library ?? dlopen("/System/Library/Frameworks/CoreServices.framework/Frameworks/DictionaryServices.framework/DictionaryServices", RTLD_LAZY | RTLD_LOCAL),
              let copySymbol = dlsym(handle, "DCSCopyAvailableDictionaries"), let idSymbol = dlsym(handle, "DCSDictionaryGetIdentifier") else { return }
        library = handle // Keep loaded: dictionary objects are owned by this framework.
        let copy = unsafeBitCast(copySymbol, to: CopyAvailable.self), getID = unsafeBitCast(idSymbol, to: GetID.self)
        if let objects = copy()?.takeRetainedValue() {
            var pointers: [UnsafeRawPointer] = []
            if CFGetTypeID(objects) == CFSetGetTypeID() {
                let set = unsafeBitCast(objects, to: CFSet.self)
                var values = [UnsafeRawPointer?](repeating: nil, count: CFSetGetCount(set))
                CFSetGetValues(set, &values); pointers = values.compactMap { $0 }
            } else if CFGetTypeID(objects) == CFArrayGetTypeID() {
                let array = unsafeBitCast(objects, to: CFArray.self)
                pointers = (0..<CFArrayGetCount(array)).compactMap { CFArrayGetValueAtIndex(array, $0) }
            }
            if let match = pointers.first(where: { (getID($0)?.takeUnretainedValue() as String?) == dictionaryIdentifier }) {
                retained = objects; pointer = match; return
            }
        }
        guard let symbol = dlsym(handle, "DCSDictionaryCreate") else { return }
        let create = unsafeBitCast(symbol, to: Create.self)
        // Discover installed bundles by identifier; never embed an asset hash or dictionary filename.
        let libraries = FileManager.default.urls(for: .libraryDirectory, in: [.systemDomainMask, .localDomainMask, .userDomainMask])
        let roots = libraries.flatMap { [$0.appendingPathComponent("Dictionaries"), $0.appendingPathComponent("AssetsV2")] }
        for root in roots {
            guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for case let url as URL in files where url.pathExtension == "dictionary" {
                files.skipDescendants()
                guard let bundle = Bundle(url: url), bundle.bundleIdentifier == dictionaryIdentifier,
                      let object = create(url as CFURL)?.takeRetainedValue() else { continue }
                let raw = UnsafeRawPointer(Unmanaged.passUnretained(object).toOpaque())
                if (getID(raw)?.takeUnretainedValue() as String?) == dictionaryIdentifier {
                    retained = object; pointer = raw; return
                }
            }
        }
    }
    func definition(_ text: String, lemmas: Set<String> = []) -> String? {
        let start = Performance.now(); defer { Performance.shared.record(metric, since: start) }
        guard isEnabled(),let raw = read(text) else { return nil }
        return dictionaryIdentifier == Self.identifier ? OxfordHeadword.accept(raw,query: text,lemmas: lemmas) : raw
    }
    /// Not a user query: do not record lookup or first-query metrics during startup warm-up.
    func prewarm() { _ = read("commit") }
    private func read(_ text: String) -> String? {
        load()
        guard isEnabled() else { return nil }
        if let fixtures { return fixtures[TextRouter.normalize(text).lowercased()] }
        guard let pointer else { return nil }
        let dictionary = unsafeBitCast(pointer, to: DCSDictionary.self)
        let value = DCSCopyTextDefinition(dictionary, text as CFString, CFRange(location: 0, length: text.utf16.count))?.takeRetainedValue() as String?
        return value.flatMap { $0.isEmpty ? nil : $0 }
    }
    func events(for request: EngineRequest) -> AsyncThrowingStream<EngineEvent, Error> {
        let value = definition(request.text)
        return AsyncThrowingStream { stream in
            if let value { stream.yield(.text(value)) }
            stream.yield(.finished); stream.finish()
        }
    }
}

/// DictionaryServices can interpret ASCII words as pinyin. Never show a different headword.
enum OxfordHeadword {
    static func accept(_ raw: String,query: String,lemmas: Set<String> = []) -> String? {
        guard TextRouter.route(query) == .local else { return raw }
        let head = raw.components(separatedBy: " | ")[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = head.first,!TextRouter.hasChinese(String(first)) else { return nil }
        // Homograph numbers appear as either "light 1" or superscripts. Do not strip other words.
        let normalized = head.replacingOccurrences(of: "[\\s0-9¹²³⁴⁵⁶⁷⁸⁹⁰]+$",with: "",options: .regularExpression).lowercased()
        let allowed = Set(([query] + Array(lemmas)).map { TextRouter.normalize($0).lowercased() })
        return allowed.contains(normalized) ? raw : nil
    }
}
