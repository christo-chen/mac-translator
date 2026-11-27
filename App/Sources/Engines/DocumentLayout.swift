import AppKit
import PDFKit

struct DocumentLayoutLine: Equatable, Sendable {
    let text: String
    let box: CGRect // Page coordinates, bottom-left origin. OCR is scaled into the same convention.
    let fontSize: CGFloat
    let characterWidth: CGFloat
    var order = 0
}
enum DocumentLayout {
    private static let bulletStart = try! NSRegularExpression(pattern: "^\\s*(?:[•◦▪‣·]|[–*\\-](?=\\s)|(?:[0-9]+[.)]|[A-Za-z]\\))(?=\\s))\\s*")
    // A middle dot/dash inside prose or a technology list is ambiguous; only explicit bullet
    // glyphs surrounded by whitespace split a physical line into virtual list items.
    private static let inlineBullet = try! NSRegularExpression(pattern: "(?<=\\s)[•◦▪‣](?=\\s)")
    private static func marker(_ text: String) -> NSRange? {
        bulletStart.firstMatch(in: text,range: NSRange(location: 0,length: text.utf16.count))?.range
    }
    private static func splitInline(_ line: DocumentLayoutLine) -> [DocumentLayoutLine] {
        let text = line.text as NSString
        let cuts = [0] + inlineBullet.matches(in: line.text,range: NSRange(location: 0,length: text.length)).map(\.range.location).filter { $0 > 0 }
        return cuts.enumerated().compactMap { index,start in
            let end = index+1 < cuts.count ? cuts[index+1] : text.length
            let value = text.substring(with: NSRange(location: start,length: end-start)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { return nil }
            return DocumentLayoutLine(text: value,box: line.box,fontSize: line.fontSize,characterWidth: line.characterWidth,order: line.order)
        }
    }
    static func median(_ values: [CGFloat]) -> CGFloat {
        let values = values.filter { $0 > 0 && $0.isFinite }.sorted()
        guard !values.isEmpty else { return 0 }; return (values[(values.count-1)/2]+values[values.count/2])/2
    }
    /// PDFKit can return separate text runs on one baseline, including the fallback path.
    /// Repeated gutters on multiple baselines remain columns; isolated horizontal gaps do not.
    private static func joinedBaselines(_ lines: [DocumentLayoutLine]) -> [DocumentLayoutLine] {
        var rows: [[DocumentLayoutLine]] = []
        for line in lines.sorted(by: { $0.box.midY == $1.box.midY ? $0.box.minX < $1.box.minX : $0.box.midY > $1.box.midY }) {
            if let last = rows.indices.last,abs(rows[last][0].box.midY-line.box.midY) <= max(1,min(rows[last][0].box.height,line.box.height)*0.3) { rows[last].append(line) }
            else { rows.append([line]) }
        }
        rows = rows.map { $0.sorted { $0.box.minX < $1.box.minX } }
        struct Gap { let row: Int; let left: CGFloat; let right: CGFloat }
        var gaps: [Gap] = []
        for (index,row) in rows.enumerated() {
            for (a,b) in zip(row,row.dropFirst()) where b.box.minX-a.box.maxX > max(a.fontSize,b.fontSize)*2.5 {
                gaps.append(Gap(row: index,left: a.box.maxX,right: b.box.minX))
            }
        }
        var result: [DocumentLayoutLine] = []
        for (index,row) in rows.enumerated() {
            guard var current = row.first else { continue }
            for next in row.dropFirst() {
                let gap = next.box.minX-current.box.maxX,unit = max(current.fontSize,next.fontSize)
                let repeated = gap > unit*2.5 && gaps.contains { $0.row != index && min($0.right,next.box.minX)-max($0.left,current.box.maxX) > unit*1.5 }
                if !repeated,gap >= -unit*0.2 {
                    current = DocumentLayoutLine(text: current.text.trimmingCharacters(in: .whitespacesAndNewlines)+" "+next.text.trimmingCharacters(in: .whitespacesAndNewlines),box: current.box.union(next.box),fontSize: max(current.fontSize,next.fontSize),characterWidth: max(current.characterWidth,next.characterWidth),order: min(current.order,next.order))
                } else { result.append(current); current = next }
            }
            result.append(current)
        }
        return result
    }
    static func pdfLines(_ page: PDFPage) -> [DocumentLayoutLine] {
        guard let selection = page.selection(for: NSRange(location: 0,length: page.numberOfCharacters)),let text = page.string else { return [] }
        struct Glyph { let text: String; let range: NSRange; let box: CGRect; let font: CGFloat; let rowY: CGFloat }
        let string = text as NSString, attributes = page.attributedString
        var glyphs: [Glyph] = [], seen: Set<Int> = []
        // Selections can be word/run fragments in a justified PDF. Collect them before forming visual rows.
        for line in selection.selectionsByLine() {
            // Glyph ink boxes have different heights (a, y, punctuation). The selection's
            // line box supplies a stable row anchor, including at small PDF font sizes.
            let rowY = line.bounds(for: page).midY
            for part in 0..<line.numberOfTextRanges(on: page) {
                let range = line.range(at: part,on: page)
                var index = range.location
                while index < min(NSMaxRange(range),string.length) {
                    let sequence = string.rangeOfComposedCharacterSequence(at: index)
                    if seen.insert(sequence.location).inserted {
                        let value = string.substring(with: sequence), box = page.characterBounds(at: index)
                        if !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            let font = (attributes != nil && index < attributes!.length ? attributes!.attribute(.font,at: index,effectiveRange: nil) as? NSFont : nil)?.pointSize ?? box.height
                            glyphs.append(Glyph(text: value,range: sequence,box: box,font: font,rowY: rowY))
                        }
                    }
                    index = NSMaxRange(sequence)
                }
            }
        }
        var check = 0
        while check < string.length {
            let sequence = string.rangeOfComposedCharacterSequence(at: check)
            if !string.substring(with: sequence).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !seen.contains(sequence.location) {
                return text.components(separatedBy: .newlines).enumerated().map { DocumentLayoutLine(text: $0.element,box: .zero,fontSize: 0,characterWidth: 0,order: $0.offset) }
            }
            check = NSMaxRange(sequence)
        }
        guard glyphs.allSatisfy({ !$0.box.isEmpty && $0.box.minX.isFinite && $0.box.minY.isFinite && $0.box.width.isFinite && $0.box.height.isFinite }) else {
            return selection.selectionsByLine().enumerated().compactMap { i,line in
                guard let text = line.string,!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                let attributed = line.attributedString
                let font = attributed != nil && attributed!.length > 0 ? (attributed!.attribute(.font,at: 0,effectiveRange: nil) as? NSFont)?.pointSize : nil
                return DocumentLayoutLine(text: text,box: line.bounds(for: page),fontSize: font ?? line.bounds(for: page).height,characterWidth: 0,order: i)
            }
        }
        var rows: [[Glyph]] = []
        for glyph in glyphs.sorted(by: { $0.rowY == $1.rowY ? $0.box.minX < $1.box.minX : $0.rowY > $1.rowY }) {
            if let i = rows.indices.last,abs(rows[i][0].rowY-glyph.rowY) <= min(rows[i][0].font,glyph.font)*0.3 { rows[i].append(glyph) }
            else { rows.append([glyph]) }
        }
        var result: [DocumentLayoutLine] = []
        for row in rows {
            let row = row.sorted { $0.box.minX == $1.box.minX ? $0.range.location < $1.range.location : $0.box.minX < $1.box.minX }
            let characterWidth = median(row.map { $0.box.width })
            var buffer = "", bounds = CGRect.null, fonts: [CGFloat] = [], start = 0, previous: Glyph?
            func flush() {
                if !buffer.isEmpty { result.append(DocumentLayoutLine(text: buffer,box: bounds,fontSize: median(fonts),characterWidth: characterWidth,order: start)) }
                buffer = ""; bounds = .null; fonts = []; previous = nil
            }
            for glyph in row {
                if let prev = previous {
                    let gap = glyph.box.minX-prev.box.maxX
                    if gap > max(glyph.font*2.5,characterWidth*5) { flush() }
                    else if NSMaxRange(prev.range) != glyph.range.location {
                        let lo = NSMaxRange(prev.range), hi = glyph.range.location
                        let whitespace = hi > lo && string.substring(with: NSRange(location: lo,length: hi-lo)).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        if whitespace || gap > max(glyph.font*0.15,characterWidth*0.4) { buffer += " " }
                    }
                }
                if buffer.isEmpty { start = glyph.range.location }
                buffer += glyph.text; bounds = bounds.union(glyph.box); fonts.append(glyph.font); previous = glyph
            }
            flush()
        }
        return result
    }
    static func ocrLines(_ lines: [RecognizedLine],size: CGSize) -> [DocumentLayoutLine] {
        lines.enumerated().map { index,line in
            let box = CGRect(x: line.box.minX*size.width,y: line.box.minY*size.height,width: line.box.width*size.width,height: line.box.height*size.height)
            return DocumentLayoutLine(text: line.text,box: box,fontSize: box.height,characterWidth: box.width/CGFloat(max(1,line.text.filter { !$0.isWhitespace }.count)),order: index)
        }
    }
    static func removeFurniture(_ pages: [[DocumentLayoutLine]?]) -> [[DocumentLayoutLine]?] {
        guard pages.count >= 3 else { return pages }
        func edges(_ lines: [DocumentLayoutLine]) -> [Int] {
            guard lines.count >= 3 else { return [] }
            let indices = lines.indices.sorted { lines[$0].box.midY > lines[$1].box.midY }
            return [indices.first!,indices.last!]
        }
        var counts: [String: Int] = [:]
        for lines in pages.compactMap({ $0 }) {
            for text in Set(edges(lines).map { lines[$0].text }) where text.count <= 80 { counts[text,default: 0] += 1 }
        }
        return pages.map { page in
            guard let page else { return nil }; let edge = Set(edges(page))
            return page.enumerated().compactMap { index,line in
                guard edge.contains(index) else { return line }
                let number = line.text.range(of: "^(?:第\\s*)?\\d+(?:\\s*页)?$",options: .regularExpression) != nil
                return number || (line.text.count <= 80 && counts[line.text,default: 0] >= max(3,(pages.count*2+2)/3)) ? nil : line
            }
        }
    }
    static func paragraphs(_ input: [DocumentLayoutLine]) -> [String] {
        let rawLines = input.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !rawLines.isEmpty else { return [] }
        guard rawLines.allSatisfy({ !$0.box.isEmpty && $0.box.minX.isFinite && $0.box.minY.isFinite }) else { return rawLines.sorted { $0.order < $1.order }.flatMap(splitInline).map(\.text) }
        let lines = joinedBaselines(rawLines)
        let font = median(lines.map(\.fontSize)), character = max(median(lines.map(\.characterWidth)),font*0.3)
        let body = lines.filter { $0.fontSize <= font*1.2 }
        // Short addresses and paragraph endings should not define the normal width of prose.
        let widths = body.map { $0.box.width }.sorted()
        let width = max(character,median(Array(widths.suffix(max(1,(widths.count+1)/2)))))
        let candidates = body.filter { $0.box.width <= width*1.3 }
        var columns: [[DocumentLayoutLine]] = []
        for line in candidates.sorted(by: { $0.box.minX < $1.box.minX }) {
            if let i = columns.firstIndex(where: { group in group.contains { $0.box.maxX+character*2 >= line.box.minX && line.box.maxX+character*2 >= $0.box.minX } }) { columns[i].append(line) }
            else { columns.append([line]) }
        }
        if columns.isEmpty { columns = [lines] }
        let intervals = columns.map { group in group.dropFirst().reduce(group[0].box) { $0.union($1.box) } }
        var groups = Array(repeating: [DocumentLayoutLine](),count: columns.count), spanning: [DocumentLayoutLine] = []
        for line in lines {
            let matches = intervals.indices.filter { i in line.box.minX >= intervals[i].minX-character*2 && line.box.maxX <= intervals[i].maxX+character*2 }
            if matches.count == 1 { groups[matches[0]].append(line) }
            else { spanning.append(line) }
        }
        let order: (DocumentLayoutLine,DocumentLayoutLine) -> Bool = { a,b in a.box.midY == b.box.midY ? a.box.minX < b.box.minX : a.box.midY > b.box.midY }
        var output: [String] = []
        func process(_ column: [DocumentLayoutLine]) {
            let column = column.sorted(by: order); guard !column.isEmpty else { return }
            let regular = column.filter { $0.fontSize <= font*1.2 }
            let usualWidth = max(character,median(Array(regular.map { $0.box.width }.sorted().suffix(max(1,(regular.count+1)/2)))))
            let normalRows = regular.filter { $0.box.width >= usualWidth*0.75 }
            let start = medianPosition((normalRows.isEmpty ? regular : normalRows).map { $0.box.minX })
            let distances = zip(column,column.dropFirst()).compactMap { a,b -> CGFloat? in
                let value = a.box.midY-b.box.midY; return value > 0 && a.fontSize <= font*1.2 && b.fontSize <= font*1.2 ? value : nil
            }
            let spacing = median(distances)
            var paragraph = "", previous: DocumentLayoutLine?, bulletOrigin: CGFloat?
            func flush() { if !paragraph.isEmpty { output.append(paragraph) }; paragraph = ""; bulletOrigin = nil }
            for line in column.flatMap(splitInline) {
                let bullet = marker(line.text)
                if let previous {
                    let gap = previous.box.midY-line.box.midY
                    let end = previous.text.trimmingCharacters(in: .whitespaces)
                    let sentence = end.range(of: "[.!?。！？][\\\"'’”）)]*$",options: .regularExpression) != nil
                    let hanging = end.hasSuffix(",") || end.hasSuffix("，") || end.hasSuffix("-") || end.hasSuffix("—") || end.hasSuffix("–")
                    let short = (previous.box.width < usualWidth*0.75 && sentence) || (previous.box.width < usualWidth*0.4 && !hanging)
                    let heading = line.fontSize > font*1.2 || previous.fontSize > font*1.2
                    let indent = line.box.minX-start > character*2
                    let crossing = line.box.minX > previous.box.maxX+character*2 || line.box.maxX < previous.box.minX-character*2
                    let continuation = bullet == nil && bulletOrigin.map { line.box.minX > $0+max(1,character*0.5) } == true
                    let returnsToBody = bulletOrigin != nil && !continuation && bullet == nil
                    if bullet != nil || returnsToBody || (spacing > 0 && gap > spacing*1.5) || heading || (!continuation && (short || indent || crossing)) { flush() }
                }
                if bullet != nil { bulletOrigin = line.box.minX }
                if paragraph.isEmpty { paragraph = line.text }
                else if paragraph.range(of: "[A-Za-z]-$",options: .regularExpression) != nil && line.text.first?.isASCII == true && line.text.first?.isLetter == true { paragraph.removeLast(); paragraph += line.text }
                else { paragraph += (paragraph.last.map { TextRouter.hasChinese(String($0)) } == true && line.text.first.map { TextRouter.hasChinese(String($0)) } == true ? "" : " ")+line.text }
                previous = line
            }
            flush()
        }
        // Full-width headings/blocks divide the page into bands; within each band read columns left to right.
        for separator in spanning.sorted(by: order) {
            for i in groups.indices {
                process(groups[i].filter { $0.box.midY > separator.box.midY })
                groups[i].removeAll { $0.box.midY > separator.box.midY }
            }
            output.append(contentsOf: splitInline(separator).map(\.text))
        }
        for group in groups { process(group) }
        return output
    }
    private static func medianPosition(_ values: [CGFloat]) -> CGFloat {
        let values = values.sorted(); guard !values.isEmpty else { return 0 }; return (values[(values.count-1)/2]+values[values.count/2])/2
    }
}
