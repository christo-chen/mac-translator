import Foundation

/// Test targets only. No labels, values or dictionary text enter scroll snapshots.
struct DictionaryShotPosition {
    let section: CGRect
    let content: [Int:CGRect]
    func matches(_ other: Self) -> Bool {
        func close(_ a: CGRect,_ b: CGRect) -> Bool {
            abs(a.minX-b.minX)<0.5 && abs(a.minY-b.minY)<0.5 && abs(a.width-b.width)<0.5 && abs(a.height-b.height)<0.5
        }
        return close(section,other.section) && Set(content.keys) == Set(other.content.keys) && content.allSatisfy { key,value in other.content[key].map { close(value,$0) } ?? false }
    }
}
struct DictionaryShotScroll {
    static let pageLimit = 100
    private(set) var unchanged = 0
    mutating func observe(before: DictionaryShotPosition,after: DictionaryShotPosition) -> Bool {
        unchanged = before.matches(after) ? unchanged+1 : 0
        return unchanged >= 2
    }
    static func distance(section: CGRect,viewport: CGRect) -> CGFloat {
        let page = max(40,viewport.height-40)
        guard !section.isEmpty else { return page }
        return max(-page,min(page,section.minY-viewport.minY))
    }
}
