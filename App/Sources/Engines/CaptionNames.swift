import Foundation

struct CaptionNames {
    static let limit = 20
    static let excluded: Set<String> = ["I","The","This","That","These","Those","What","When","Where","Why","How","Yes","No","Hi","Hello","Welcome","Today","Tomorrow","Yesterday","Monday","Tuesday","Wednesday","Thursday","Friday","Saturday","Sunday","January","February","March","April","May","June","July","August","September","October","November","December","English","Learning","Six","Minute","BBC","British","American","Okay","Please","Oh","Mm"]
    private(set) var values: [String] = []
    mutating func observe(_ source: String) {
        let source = source.replacingOccurrences(of: "’",with: "'")
        let text = source as NSString
        let name = "[A-Z][a-z]+(?:[ -][A-Z][a-z]+){0,2}"
        let introductions = try! NSRegularExpression(pattern: "(?i:I'm|I am|this is|here's|my name is)\\s+("+name+")")
        let capitals = try! NSRegularExpression(pattern: name)
        func candidate(_ range: NSRange) -> (Int,String)? {
            let raw = text.substring(with: range)
            let parts = raw.split(separator: " ")
            let valid = parts.drop(while: { Self.excluded.contains(String($0)) }).prefix(while: { !Self.excluded.contains(String($0)) })
            let value = valid.joined(separator: " ")
            guard !value.isEmpty else { return nil }
            return (range.location+(raw as NSString).range(of: value).location,value)
        }
        var found: [(Int,String)] = []
        for match in introductions.matches(in: source,range: NSRange(location: 0,length: text.length)) { if let value = candidate(match.range(at: 1)) { found.append(value) } }
        for match in capitals.matches(in: source,range: NSRange(location: 0,length: text.length)) {
            guard let value = candidate(match.range) else { continue }
            let prefix = text.substring(to: value.0).trimmingCharacters(in: .whitespaces)
            guard let last = prefix.last,!".!?\n".contains(last) else { continue }
            found.append(value)
        }
        var seen = Set<String>()
        for (_,value) in found.sorted(by: { $0.0 < $1.0 }) {
            guard !value.split(whereSeparator: { $0 == " " || $0 == "-" }).contains(where: { Self.excluded.contains(String($0)) }),seen.insert(value.lowercased()).inserted else { continue }
            values.removeAll { $0.caseInsensitiveCompare(value) == .orderedSame }; values.append(value)
        }
        values = Array(values.suffix(Self.limit))
    }
}
