import Foundation

/// The history/export boundary is plain text. This does not change cached AI
/// responses or the attributed renderer used for the live answer.
enum MarkdownPlainText {
    static func clean(_ source: String) -> String {
        source.components(separatedBy: "\n").map { line in
            var body = line.replacingOccurrences(of: "^\\s{0,3}#{1,6}[ \\t]+",with: "",options: .regularExpression)
            body = body.replacingOccurrences(of: "^\\s*(?:[-*+•]|[0-9]+[.)])[ \\t]+",with: "",options: .regularExpression)
            return inline(body)
        }.joined(separator: "\n")
    }
    private static func inline(_ value: String) -> String {
        var output = "",cursor = value.startIndex
        func word(_ c: Character) -> Bool { c.isLetter || c.isNumber }
        while cursor < value.endIndex {
            if value[cursor] == "\\" {
                let next = value.index(after: cursor)
                if next < value.endIndex,"*_`#\\".contains(value[next]) { output.append(value[next]);cursor = value.index(after: next);continue }
            }
            let markers = ["***","**","__","*","_","`"]
            if let marker = markers.first(where: { value[cursor...].hasPrefix($0) }) {
                let start = value.index(cursor,offsetBy: marker.count)
                let insideWord = marker.contains("_") && cursor > value.startIndex && start < value.endIndex && word(value[value.index(before: cursor)]) && word(value[start])
                if !insideWord {
                    var range = start..<value.endIndex
                    while let found = value.range(of: marker,range: range) {
                        var end = found
                        let escaped = end.lowerBound > value.startIndex && value[value.index(before: end.lowerBound)] == "\\"
                        if !escaped,end.lowerBound > start {
                            if marker != "`" {
                                let symbol = marker.first!
                                var runEnd = end.lowerBound
                                while runEnd < value.endIndex,value[runEnd] == symbol { runEnd = value.index(after: runEnd) }
                                let run = value.distance(from: end.lowerBound,to: runEnd)
                                if marker.count == 1 && run % 2 == 0 { range = runEnd..<value.endIndex;continue }
                                let prefix = value[start..<end.lowerBound]
                                if marker.count == 2,run > 2,prefix.filter({ $0 == symbol }).count % 2 == 1 {
                                    let closing = value.index(runEnd,offsetBy: -2);end = closing..<runEnd
                                }
                            }
                            let content = String(value[start..<end.lowerBound])
                            output += marker == "`" ? content : inline(content)
                            cursor = end.upperBound;break
                        }
                        range = end.upperBound..<value.endIndex
                    }
                    if cursor >= start { continue }
                }
                // Unclosed markup is retained rather than deleting real characters.
                output += marker;cursor = start;continue
            }
            output.append(value[cursor]);cursor = value.index(after: cursor)
        }
        return output
    }
}
