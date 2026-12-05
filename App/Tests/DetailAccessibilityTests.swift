import XCTest
import SwiftUI
import AppKit
import ApplicationServices

@MainActor final class DetailAccessibilityTests: XCTestCase {
    struct Node {
        let identifier: String
        let role: NSAccessibility.Role?
        let label: String
        let value: String
        let children: [Node]
        var all: [Node] { [self] + children.flatMap(\.all) }
    }
    func tree(_ object: Any,depth: Int = 0) -> Node? {
        guard depth < 50,let element = object as? NSAccessibilityProtocol else { return nil }
        return Node(identifier: element.accessibilityIdentifier() ?? "",role: element.accessibilityRole(),label: element.accessibilityLabel() ?? "",value: element.accessibilityValue() as? String ?? "",children: (element.accessibilityChildren() ?? []).compactMap { tree($0,depth: depth+1) })
    }
    #if !APP_STORE
    func testOffscreenDetailContainersPreserveLeafIdentifiersAndAIText() async throws {
        let helper = DetailTests(),model = try helper.query()
        _ = NSApplication.shared
        let ownApplication = AXUIElementCreateApplication(ProcessInfo.processInfo.processIdentifier)
        let enabled = AXUIElementSetAttributeValue(ownApplication,"AXManualAccessibility" as CFString,kCFBooleanTrue)
        try await helper.ready(model,"commit"); model.confirm()
        try await helper.waitFor { model.detail?.offlineRevision ?? 0 > 0 }
        let host = NSHostingView(rootView: QueryResultsView(model: model))
        host.sizingOptions = []; host.frame = CGRect(x: 0,y: 0,width: 360,height: 5000)
        let window = NSWindow(contentRect: host.frame,styleMask: .borderless,backing: .buffered,defer: false)
        window.contentView = host
        defer { window.contentView = nil; model.hide() }
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); if let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) { host.cacheDisplay(in: host.bounds,to: bitmap) }; try await Task.sleep(nanoseconds: 40_000_000) }
        let nodes = try XCTUnwrap(tree(host)).all
        if nodes.count <= 1 {
            throw XCTSkip("当前 hostless 进程未暴露 SwiftUI 离屏 AX 子树，self AXManualAccessibility=\(enabled.rawValue)；保留真实树断言供桌面单元运行，不把空树判为通过")
        }
        XCTAssertGreaterThan(nodes.count,10)
        for identifier in ["query.detail","query.detail.back","query.word.commit","query.detail.oxford","query.detail.forms","query.detail.english","query.detail.synonyms","query.detail.phrase.0","query.favorite.commit","query.ask.commit","query.detail.aiButton"] {
            XCTAssertEqual(nodes.filter { $0.identifier == identifier }.count,1,identifier)
        }
        for identifier in ["query.detail","query.detail.oxford","query.detail.forms","query.detail.synonyms","query.detail.english","query.detail.ai"] {
            let node = try XCTUnwrap(nodes.first { $0.identifier == identifier })
            XCTAssertFalse(node.children.isEmpty,identifier + " 必须是容器")
            XCTAssertFalse(node.children.flatMap(\.all).contains { $0.identifier == identifier },identifier + " 不得传递给子元素")
        }
        let english = try XCTUnwrap(nodes.firstIndex { $0.identifier == "query.detail.english" })
        let synonyms = try XCTUnwrap(nodes.firstIndex { $0.identifier == "query.detail.synonyms" })
        XCTAssertLessThan(english,synonyms)
        let groups = nodes.filter { $0.identifier.hasPrefix("query.detail.synonyms.group.") }
        XCTAssertFalse(groups.isEmpty); XCTAssertLessThanOrEqual(groups.count,3)
        for group in groups {
            let links = group.all.filter { $0.identifier.hasPrefix("query.detail.synonym.") }
            XCTAssertGreaterThan(links.count,0); XCTAssertLessThanOrEqual(links.count,5)
        }
        model.openDetail("commit a crime"); try await helper.waitFor { model.detail?.term == "commit a crime" }
        model.detail?.aiText = "离屏测试的完整 AI 正文"
        for _ in 0..<4 { host.layoutSubtreeIfNeeded(); try await Task.sleep(nanoseconds: 40_000_000) }
        let phraseNodes = try XCTUnwrap(tree(host)).all
        let text = try XCTUnwrap(phraseNodes.first { $0.identifier == "query.detail.ai.text" })
        XCTAssertTrue((text.label + text.value).contains("离屏测试的完整 AI 正文"))
        XCTAssertEqual(phraseNodes.filter { $0.identifier == "query.detail.ai" }.count,1)
        XCTAssertNotNil(phraseNodes.first { $0.identifier == "query.detail.core.commit" })
    }
    #endif
    func testContainerModifiersCannotUseInheritedLeafIdentifiers() throws {
        // Source guard complements the runtime test when the host cannot expose an AX subtree.
        // This catches the exact TASK7 regression, but is not evidence of OS AX behavior.
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/Panel/WordDetailView.swift")
        let source = try String(contentsOf: path,encoding: .utf8)
        for suffix in ["","oxford","forms","synonyms","english","examples","ai"] {
            XCTAssertTrue(source.contains(".detailContainer(\"" + suffix + "\")"),suffix)
            XCTAssertFalse(source.contains(".detailID(\"" + suffix + "\")"),suffix)
        }
        let helper = try XCTUnwrap(source.range(of: "func detailContainer("))
        let leaf = try XCTUnwrap(source.range(of: "func detailID(",range: helper.upperBound..<source.endIndex))
        let containerSource = source[helper.lowerBound..<leaf.lowerBound]
        XCTAssertTrue(containerSource.contains(".accessibilityElement(children: .contain).accessibilityIdentifier("))
        XCTAssertTrue(source.contains(".detailID(\"ai.text\")"))
    }
}
