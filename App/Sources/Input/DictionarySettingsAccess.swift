#if !APP_STORE
import AppKit
import ApplicationServices
import OSLog
import Combine

enum DictionarySettingsPolicy {
    static let launchTimeout: TimeInterval = 5
    static let settingsTimeout: TimeInterval = 3
    static let observationInterval: TimeInterval = 0.05
    static func now() -> TimeInterval { Double(Performance.now()) / 1_000_000_000 }
}
enum DictionarySettingsFailure: String,Error { case launch, launchTimeout, windows, menu, search, write, settingsTimeout, permission, focus, input, list, filter }
protocol DictionarySettingsAccess: Sendable {
    func launch() async throws -> Int32
    func windows(_ pid: Int32,deadline: TimeInterval) async throws -> [Int]
    func searchFields(_ pid: Int32,deadline: TimeInterval) async throws -> [Int]
    func settingsItems(_ pid: Int32,deadline: TimeInterval) async throws -> [Int]
    func pressSettings(_ item: Int,deadline: TimeInterval) async throws
    func listSnapshot(_ field: Int,deadline: TimeInterval) async throws -> DictionarySearchSnapshot
    func fillSearch(_ field: Int,text: String,deadline: TimeInterval) async throws
}

/// The adapter exposes only the two permitted mutations: press a verified settings
/// menu item and type in a verified search field. Checkbox elements are never actionable.
actor SystemDictionarySettingsAccess: DictionarySettingsAccess {
    private var nodes: [Int:AXUIElement] = [:]
    private var nextID = 0
    private var contexts: [Int:(pid: Int32,window: AXUIElement)] = [:]
    func launch() async throws -> Int32 {
        nodes.removeAll();contexts.removeAll()
        return try await withCheckedThrowingContinuation { continuation in
            Task { @MainActor in
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Dictionary") else { continuation.resume(throwing: DictionarySettingsFailure.launch); return }
                NSWorkspace.shared.openApplication(at: url,configuration: NSWorkspace.OpenConfiguration()) { app,_ in
                    if let app { continuation.resume(returning: app.processIdentifier) }
                    else { continuation.resume(throwing: DictionarySettingsFailure.launch) }
                }
            }
        }
    }
    private func check(_ deadline: TimeInterval) throws {
        try Task.checkCancellation()
        guard AXIsProcessTrusted() else { throw DictionarySettingsFailure.permission }
        guard DictionarySettingsPolicy.now() < deadline else { throw DictionarySettingsFailure.settingsTimeout }
    }
    private func root(_ pid: Int32,deadline: TimeInterval) throws -> AXUIElement {
        try check(deadline)
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element,Float(min(0.1,max(0.001,deadline-DictionarySettingsPolicy.now()))))
        return element
    }
    private func value(_ node: AXUIElement,_ key: CFString) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(node,key,&result) == .success ? result : nil
    }
    private func children(_ node: AXUIElement,_ key: CFString = kAXChildrenAttribute as CFString) -> [AXUIElement] {
        value(node,key) as? [AXUIElement] ?? []
    }
    private func text(_ node: AXUIElement,_ key: CFString) -> String { value(node,key) as? String ?? "" }
    private func keep(_ node: AXUIElement) -> Int { nextID += 1; nodes[nextID] = node; return nextID }
    private func walk(_ start: [AXUIElement],deadline: TimeInterval) throws -> [AXUIElement] {
        var queue = start,result: [AXUIElement] = []
        while !queue.isEmpty {
            try check(deadline)
            guard result.count < 1200 else { throw DictionarySettingsFailure.search }
            let node = queue.removeFirst()
            if result.contains(where: { CFEqual($0,node) }) { continue }
            result.append(node); queue += children(node)
        }
        return result
    }
    func windows(_ pid: Int32,deadline: TimeInterval) throws -> [Int] {
        let app = try root(pid,deadline: deadline)
        return children(app,kAXWindowsAttribute as CFString).map(keep)
    }
    func searchFields(_ pid: Int32,deadline: TimeInterval) throws -> [Int] {
        let app = try root(pid,deadline: deadline)
        var candidates: [Int] = []
        for window in children(app,kAXWindowsAttribute as CFString) {
            let tree = try walk([window],deadline: deadline)
            // A dictionary content window also has a search field. Require the
            // preferences table/checkbox structure, without consulting its title.
            let preferences = tree.contains { [kAXTableRole as String,kAXCheckBoxRole as String].contains(text($0,kAXRoleAttribute as CFString)) }
            if preferences {
                for field in tree.filter({ text($0,kAXSubroleAttribute as CFString) == kAXSearchFieldSubrole as String }) {
                    let id = keep(field);contexts[id] = (pid,window);candidates.append(id)
                }
            }
        }
        return candidates
    }
    private func settingsItem(_ node: AXUIElement) -> Bool {
        text(node,kAXRoleAttribute as CFString) == kAXMenuItemRole as String && text(node,kAXMenuItemCmdCharAttribute as CFString) == "," && (value(node,kAXMenuItemCmdModifiersAttribute as CFString) as? NSNumber)?.intValue == 0
    }
    func settingsItems(_ pid: Int32,deadline: TimeInterval) throws -> [Int] {
        let app = try root(pid,deadline: deadline)
        guard let bar = value(app,kAXMenuBarAttribute as CFString),CFGetTypeID(bar) == AXUIElementGetTypeID() else { return [] }
        return try walk([unsafeBitCast(bar,to: AXUIElement.self)],deadline: deadline).filter(settingsItem).map(keep)
    }
    func pressSettings(_ item: Int,deadline: TimeInterval) throws {
        try check(deadline)
        guard let node = nodes[item],settingsItem(node) else { throw DictionarySettingsFailure.menu }
        try check(deadline)
        guard AXUIElementPerformAction(node,kAXPressAction as CFString) == .success else { throw DictionarySettingsFailure.menu }
    }
    private func element(_ node: AXUIElement,_ key: CFString) -> AXUIElement? {
        guard let value = value(node,key),CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return unsafeBitCast(value,to: AXUIElement.self)
    }
    private func verifiedField(_ field: Int,deadline: TimeInterval) throws -> (AXUIElement,Int32,AXUIElement) {
        try check(deadline)
        guard let node = nodes[field],let context = contexts[field],text(node,kAXSubroleAttribute as CFString) == kAXSearchFieldSubrole as String,
              let window = element(node,kAXWindowAttribute as CFString),CFEqual(window,context.window) else { throw DictionarySettingsFailure.search }
        var pid: Int32 = 0
        guard AXUIElementGetPid(node,&pid) == .success,pid == context.pid else { throw DictionarySettingsFailure.search }
        return (node,pid,window)
    }
    func listSnapshot(_ field: Int,deadline: TimeInterval) throws -> DictionarySearchSnapshot {
        let (node,_,window) = try verifiedField(field,deadline: deadline)
        let tree = try walk([window],deadline: deadline)
        let tables = tree.filter { text($0,kAXRoleAttribute as CFString) == kAXTableRole as String }
        guard tables.count == 1 else { throw DictionarySettingsFailure.list }
        let table = tables[0]
        let allRows = children(table,kAXRowsAttribute as CFString)
        let available = allRows.isEmpty ? children(table,kAXVisibleRowsAttribute as CFString) : allRows
        var names: [String] = []
        for row in available {
            let descendants = try walk([row],deadline: deadline)
            var labels: [String] = []
            for item in descendants where text(item,kAXRoleAttribute as CFString) == kAXStaticTextRole as String || text(item,kAXRoleAttribute as CFString) == kAXCheckBoxRole as String {
                let label = [text(item,kAXValueAttribute as CFString),text(item,kAXTitleAttribute as CFString)].first { !$0.isEmpty } ?? ""
                if !label.isEmpty && !labels.contains(label) { labels.append(label) }
            }
            guard !labels.isEmpty else { throw DictionarySettingsFailure.list }
            names.append(labels.joined(separator: " "))
        }
        return DictionarySearchSnapshot(query: text(node,kAXValueAttribute as CFString),rows: names,complete: !allRows.isEmpty)
    }
    func fillSearch(_ field: Int,text search: String,deadline: TimeInterval) throws {
        let (node,pid,window) = try verifiedField(field,deadline: deadline)
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(node,kAXFocusedAttribute as CFString,&settable) == .success,settable.boolValue else { throw DictionarySettingsFailure.focus }
        try check(deadline)
        guard AXUIElementSetAttributeValue(node,kAXFocusedAttribute as CFString,kCFBooleanTrue) == .success else { throw DictionarySettingsFailure.focus }
        let app = try root(pid,deadline: deadline)
        try DictionarySearchInput.send(search,pid: pid,validate: {
            try self.check(deadline)
            guard let focus = self.element(app,kAXFocusedUIElementAttribute as CFString),CFEqual(focus,node),
                  let focusedWindow = self.element(app,kAXFocusedWindowAttribute as CFString),CFEqual(focusedWindow,window) else { throw DictionarySettingsFailure.focus }
        },post: { event,target in event.postToPid(target) })
    }

}

@MainActor final class DictionarySettingsSession: ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var manual = false
    @Published private(set) var successQuery: String?
    private(set) var failure: DictionarySettingsFailure?
    private var deadline: TimeInterval = 0,launching = true,checkingFilter = false
    private let access: any DictionarySettingsAccess
    private let clock: () -> TimeInterval
    private let automatic: Bool
    private let pause: () async throws -> Void
    private var work: Task<Void,Never>?,timer: Task<Void,Never>?
    private var token = UUID()
    private static let logger = Logger(subsystem: "com.cwz.mac-translator",category: "dictionary-guide")
    init(access: any DictionarySettingsAccess = SystemDictionarySettingsAccess(),clock: @escaping () -> TimeInterval = DictionarySettingsPolicy.now,automatic: Bool = true,pause: @escaping () async throws -> Void = { try await Task.sleep(nanoseconds: 50_000_000) }) {
        self.access = access; self.clock = clock; self.automatic = automatic; self.pause = pause
    }
    func stop() { token = UUID(); busy = false; successQuery = nil; manual = false; work?.cancel(); timer?.cancel(); work = nil; timer = nil }
    private func valid(_ id: UUID) throws {
        try Task.checkCancellation()
        guard busy,id == token else { throw CancellationError() }
        if clock() >= deadline { throw launching ? DictionarySettingsFailure.launchTimeout : checkingFilter ? .filter : .settingsTimeout }
    }
    func tick() { if busy,clock() >= deadline { finish(launching ? .launchTimeout : checkingFilter ? .filter : .settingsTimeout) } }
    func open(search: String) {
        guard !busy else { return }; stop(); busy = true; manual = false; failure = nil; launching = true; checkingFilter = false
        deadline = clock()+DictionarySettingsPolicy.launchTimeout
        let id = token
        work = Task {
            do {
                let pid = try await access.launch(); try valid(id)
                while try await access.windows(pid,deadline: deadline).isEmpty { try valid(id); try await pause(); try valid(id) }
                try valid(id); launching = false; deadline = clock()+DictionarySettingsPolicy.settingsTimeout
                var fields = try await access.searchFields(pid,deadline: deadline); try valid(id)
                guard fields.count <= 1 else { throw DictionarySettingsFailure.search }
                if fields.isEmpty {
                    let items = try await access.settingsItems(pid,deadline: deadline); try valid(id)
                    guard items.count == 1 else { throw DictionarySettingsFailure.menu }
                    try await access.pressSettings(items[0],deadline: deadline); try valid(id)
                    repeat {
                        fields = try await access.searchFields(pid,deadline: deadline); try valid(id)
                        if fields.isEmpty { try await pause(); try valid(id) }
                    } while fields.isEmpty
                }
                guard fields.count == 1 else { throw DictionarySettingsFailure.search }
                let before = try await access.listSnapshot(fields[0],deadline: deadline);try valid(id)
                try await access.fillSearch(fields[0],text: search,deadline: deadline); try valid(id);checkingFilter = true
                while true {
                    let after = try await access.listSnapshot(fields[0],deadline: deadline);try valid(id)
                    if after.confirms(search,after: before) { finish(nil,search: search);break }
                    try await pause();try valid(id)
                }
            } catch is CancellationError { }
            catch { guard id == token,busy else { return }; finish(clock() >= deadline ? (launching ? .launchTimeout : checkingFilter ? .filter : .settingsTimeout) : error as? DictionarySettingsFailure ?? (launching ? .windows : .search)) }
        }
        if automatic { timer = Task { while !Task.isCancelled,busy { try? await Task.sleep(nanoseconds: 50_000_000); tick() } } }
    }
    private func finish(_ reason: DictionarySettingsFailure?,search: String? = nil) {
        stop(); failure = reason; manual = reason != nil; successQuery = reason == nil ? search : nil
        if let reason { Self.logger.notice("guide_stage=\(reason.rawValue,privacy: .public)") }
    }
}
#endif
