import AppKit
import CoreText

enum CaptionTextLayout {
    /// Lay out the full recent text, then keep its last two wrapped lines, including interim text.
    static func tail(_ text: String,width: CGFloat,size: CGFloat,lines: Int = 2) -> String {
        slice(text,width: width,size: size,lines: lines).text
    }
    static func slice(_ text: String,width: CGFloat,size: CGFloat,lines: Int = 2) -> (text: String,range: NSRange) {
        guard width.isFinite,width > 0,!text.isEmpty else { return ("",NSRange(location: 0,length: 0)) }
        let source = text as NSString
        let limit = max(1,lines)
        let offsets = lineOffsets(text,width: width,size: size)
        var start = offsets[max(0,offsets.count-limit)], end = source.length
        func newline(_ index: Int) -> Bool { UnicodeScalar(source.character(at: index)).map { CharacterSet.newlines.contains($0) } ?? false }
        while end > start,newline(end-1) { end -= 1 }
        while start < end,newline(start) { start += 1 }
        // Reserve actual width for the leading ellipsis; it must not create a third line.
        while start < end {
            let value = (start > 0 ? "…" : "")+source.substring(with: NSRange(location: start,length: end-start))
            if lineOffsets(value,width: width,size: size).count <= limit { return (value,NSRange(location: start,length: end-start)) }
            start = NSMaxRange(source.rangeOfComposedCharacterSequence(at: start))
        }
        return ("",NSRange(location: end,length: 0))
    }
    static func styled(range: NSRange,displayed: String,size: CGFloat,color: NSColor,spans: [(range: NSRange,mutable: Bool)]) -> NSAttributedString {
        let value = NSMutableAttributedString(string: displayed,attributes: [.font: NSFont.systemFont(ofSize: size),.foregroundColor: color])
        let prefix = displayed.utf16.count-range.length
        for span in spans {
            let visible = NSIntersectionRange(span.range,range)
            guard visible.length > 0 else { continue }
            let ink = span.mutable ? Theme.mutedNS : Theme.inkNS
            value.addAttribute(.foregroundColor,value: ink,range: NSRange(location: visible.location-range.location+prefix,length: visible.length))
            if prefix > 0,visible.location == range.location { value.addAttribute(.foregroundColor,value: ink,range: NSRange(location: 0,length: prefix)) }
        }
        return value
    }
    private static func lineOffsets(_ text: String,width: CGFloat,size: CGFloat) -> [Int] {
        let source = text as NSString
        let attributed = NSAttributedString(string: text,attributes: [.font: NSFont.systemFont(ofSize: size)])
        let typesetter = CTTypesetterCreateWithAttributedString(attributed)
        var offsets: [Int] = [], position = 0
        while position < source.length {
            offsets.append(position)
            let length = CTTypesetterSuggestLineBreak(typesetter,position,Double(width))
            position += length > 0 ? length : source.rangeOfComposedCharacterSequence(at: position).length
        }
        return offsets.isEmpty ? [0] : offsets
    }
}
