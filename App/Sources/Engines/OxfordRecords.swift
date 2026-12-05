#if !APP_STORE
import Foundation
import CoreServices
import Darwin

/// Owned Swift values only; no borrowed DictionaryServices objects escape a call.
struct OxfordRecord: Equatable, Sendable {
    let headword: String
    let rawHeadword: String
    let definition: String

    var pronunciation: String {
        let pieces = definition.components(separatedBy: " | ")
        if pieces.count >= 3 { return pieces[1].trimmingCharacters(in: .whitespacesAndNewlines) }
        let base = OxfordHeadword.normalized(rawHeadword)
        guard headword.hasPrefix(base) else { return "" }
        return String(headword.dropFirst(base.count)).replacingOccurrences(of: "^[\\s0-9¹²³⁴⁵⁶⁷⁸⁹⁰]+",with: "",options: .regularExpression)
    }
}

struct OxfordLookup: Equatable, Sendable {
    let records: [OxfordRecord]
    var firstDefinition: String? { records.first?.definition }
    static func legacy(_ text: String) -> Self {
        Self(records: [OxfordRecord(headword: "",rawHeadword: "",definition: text)])
    }
}

enum OxfordRecordsResult: Sendable {
    case unavailable, invalid
    case records([OxfordRecord])
}

/// Tests inject owned, fictional records rather than calling the system library.
typealias OxfordRecordsProvider = @Sendable (String) -> OxfordRecordsResult

enum OxfordRecordSelection {
    private static let spaces = try! NSRegularExpression(pattern: "\\s+")
    static func whitespace(_ value: String) -> String {
        spaces.stringByReplacingMatches(in: value,range: NSRange(value.startIndex...,in: value),withTemplate: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
    static func matching(_ records: [OxfordRecord],query: String,lemmas: Set<String>) -> [OxfordRecord] {
        var seen: Set<[String]> = []
        return records.filter { record in
            guard OxfordHeadword.matches(record.rawHeadword,query: query,lemmas: lemmas),
                  !record.definition.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            // Keep pronunciation differences and homograph numbers. Only whitespace
            // is normalized, and the original display values remain untouched.
            return records.count == 1 || seen.insert([whitespace(record.headword),whitespace(record.definition)]).inserted
        }
    }
}

/// ABI evidence: spike/02-system-dict and the task 19 report. In the local arm64
/// implementation search forwards two `long`s; the public text API calls
/// DCSRecordCopyDefinition(record, 3). No HTML/XML conversion is used.
final class OxfordSystemRecords {
    private typealias Search = @convention(c) (UnsafeRawPointer, CFString, Int, Int) -> Unmanaged<CFTypeRef>?
    private typealias Get = @convention(c) (UnsafeRawPointer) -> Unmanaged<CFTypeRef>?
    private typealias Copy = @convention(c) (UnsafeRawPointer, Int) -> Unmanaged<CFTypeRef>?
    private typealias TypeID = @convention(c) () -> CFTypeID
    private let search: Search
    private let head: Get
    private let rawHead: Get
    private let copy: Copy
    private let recordType: CFTypeID

    init?(handle: UnsafeMutableRawPointer) {
        guard let search = dlsym(handle,"DCSCopyRecordsForSearchString"),
              let head = dlsym(handle,"DCSRecordGetHeadword"),
              let raw = dlsym(handle,"DCSRecordGetRawHeadword"),
              let copy = dlsym(handle,"DCSRecordCopyDefinition"),
              let type = dlsym(handle,"DCSRecordGetTypeID") else { return nil }
        self.search = unsafeBitCast(search,to: Search.self)
        self.head = unsafeBitCast(head,to: Get.self)
        rawHead = unsafeBitCast(raw,to: Get.self)
        self.copy = unsafeBitCast(copy,to: Copy.self)
        recordType = unsafeBitCast(type,to: TypeID.self)()
    }
    private func string(_ value: CFTypeRef?) -> String? {
        guard let value,CFGetTypeID(value) == CFStringGetTypeID() else { return nil }
        return unsafeBitCast(value,to: CFString.self) as String
    }
    func records(dictionary: UnsafeRawPointer,query: String,lemmas: Set<String>) -> OxfordRecordsResult {
        guard let result = search(dictionary,query as CFString,0,0)?.takeRetainedValue() else { return .records([]) }
        guard CFGetTypeID(result) == CFArrayGetTypeID() else { return .invalid }
        let array = unsafeBitCast(result,to: CFArray.self)
        return withExtendedLifetime(result) {
            var values: [OxfordRecord] = []
            for index in 0..<CFArrayGetCount(array) {
                guard let pointer = CFArrayGetValueAtIndex(array,index) else { return .invalid }
                let object = Unmanaged<CFTypeRef>.fromOpaque(pointer).takeUnretainedValue()
                guard CFGetTypeID(object) == recordType,
                      let head = string(head(pointer)?.takeUnretainedValue()),
                      let raw = string(rawHead(pointer)?.takeUnretainedValue()) else { return .invalid }
                // Reject pinyin matches before the more expensive definition copy.
                guard OxfordHeadword.matches(raw,query: query,lemmas: lemmas) else { continue }
                guard let definition = string(copy(pointer,3)?.takeRetainedValue()),
                      !definition.isEmpty,
                      (!definition.contains("<") || definition.range(of: "</?[A-Za-z][^>]*>",options: .regularExpression) == nil) else { return .invalid }
                values.append(OxfordRecord(headword: head,rawHeadword: raw,definition: definition))
            }
            return .records(values)
        }
    }
}
#endif
