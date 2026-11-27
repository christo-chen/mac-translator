import AppKit

/// One attributed text value keeps native selection across paragraphs and streaming updates.
enum MarkdownPresentation {
    static func render(_ source: String) -> NSAttributedString {
        let output = NSMutableAttributedString(string: "")
        func append(_ text: String,bold: Bool = false,italic: Bool = false,code: Bool = false) {
            var font = code ? NSFont.monospacedSystemFont(ofSize: Theme.body,weight: .regular) : NSFont.systemFont(ofSize: Theme.body,weight: bold ? .bold : .regular)
            if italic { font = NSFontManager.shared.convert(font,toHaveTrait: .italicFontMask) }
            var attributes: [NSAttributedString.Key:Any] = [.font:font]
            if code { attributes[.backgroundColor] = Theme.inkNS.withAlphaComponent(0.08) }
            output.append(NSAttributedString(string: text,attributes: attributes))
        }
        func inline(_ value: String,bold: Bool = false,italic: Bool = false) {
            var cursor = value.startIndex
            while cursor < value.endIndex {
                if value[cursor] == "\\" {
                    let next = value.index(after: cursor)
                    if next < value.endIndex { append(String(value[next]),bold: bold,italic: italic); cursor = value.index(after: next); continue }
                }
                let marker = ["***","**","__","*","_","`"].first { value[cursor...].hasPrefix($0) }
                if let marker {
                    let start = value.index(cursor,offsetBy: marker.count)
                    if let end = value.range(of: marker,range: start..<value.endIndex),end.lowerBound > start {
                        let content = String(value[start..<end.lowerBound])
                        if marker == "`" { append(content,bold: bold,italic: italic,code: true) }
                        else { inline(content,bold: bold || marker.count > 1,italic: italic || marker.count == 1 || marker == "***") }
                        cursor = end.upperBound; continue
                    }
                    // Do not reinterpret an incomplete ** as two italic delimiters.
                    append(marker,bold: bold,italic: italic); cursor = start; continue
                }
                append(String(value[cursor]),bold: bold,italic: italic); cursor = value.index(after: cursor)
            }
        }
        for (index,line) in source.components(separatedBy: "\n").enumerated() {
            if index > 0 { append("\n") }
            if let header = line.range(of: "^#{1,6}\\s+",options: .regularExpression) { inline(String(line[header.upperBound...]),bold: true) }
            else if let bullet = line.range(of: "^\\s*[-*+]\\s+",options: .regularExpression) { append("• "); inline(String(line[bullet.upperBound...])) }
            else { inline(line) }
        }
        return output
    }
}
