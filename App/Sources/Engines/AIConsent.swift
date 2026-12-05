#if APP_STORE
import SwiftUI
import AppKit

struct AIConsentRequired: LocalizedError {
    static let message = "使用 AI 前需要先同意数据说明"
    var errorDescription: String? { Self.message }
}

private final class AIConsentPanel: NSPanel {
    var dismissed: (() -> Void)?

    override func cancelOperation(_ sender: Any?) { close() }
    override func close() {
        super.close()
        dismissed?()
    }
    override func orderOut(_ sender: Any?) {
        super.orderOut(sender)
        dismissed?()
    }
}

@MainActor final class AIConsent: ObservableObject {
    static let currentVersion = 1
    static let versionKey = "aiDisclosureVersion"
    #if APPSTORE_UNIT_TESTS
    static var shared: AIConsent = {
        let defaults = UserDefaults(suiteName: "MacTranslatorTests." + UUID().uuidString)!
        defaults.set(currentVersion, forKey: versionKey)
        return AIConsent(defaults: defaults, version: currentVersion)
    }()
    #else
    static var shared = AIConsent(defaults: .standard, version: currentVersion)
    #endif
    static var policyURL: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "PrivacyPolicyURL") as? String).flatMap(URL.init(string:))
    }

    private let present: @MainActor (NSPanel) -> Void
    private let defaults: UserDefaults
    private let version: Int
    @Published private(set) var accepted: Bool
    @Published private(set) var declined = false
    @Published private(set) var presenting = false
    private var waiters = [CheckedContinuation<Bool, Never>]()
    private var window: AIConsentPanel?
    private weak var disclosureOrigin: FloatingQueryPanel?
    private var keychainAccesses = 0
    var protectsQueryPanel: Bool { presenting || keychainAccesses > 0 }

    init(defaults: UserDefaults, version: Int, present: @escaping @MainActor (NSPanel) -> Void = { panel in
        panel.center()
        NSApplication.shared.activate()
        panel.makeKeyAndOrderFront(nil)
    }) {
        self.present = present
        self.defaults = defaults
        self.version = version
        accepted = defaults.integer(forKey: Self.versionKey) == version
    }

    func require() async throws {
        try Task.checkCancellation()
        if !accepted && !declined {
            guard await waitForDecision() else { throw AIConsentRequired() }
        }
        try Task.checkCancellation()
        guard accepted else { throw AIConsentRequired() }
    }

    func withKeychainAccess<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await require()
        let origin = NSApp?.keyWindow as? FloatingQueryPanel
        keychainAccesses += 1
        defer {
            restoreFocus(to: origin)
            keychainAccesses -= 1
        }
        // Security can wait for a system password dialog. Keep AppKit processing focus events.
        let value = try await Task.detached(operation: operation).value
        try Task.checkCancellation()
        guard accepted else { throw AIConsentRequired() }
        return value
    }

    private func restoreFocus(to origin: FloatingQueryPanel?) {
        if let origin, origin.isVisible, !origin.isKeyWindow, window == nil {
            origin.makeKeyAndOrderFront(nil)
        }
    }

    func review(onAgreement: () -> Void = {}) async {
        if await waitForDecision(), accepted, !Task.isCancelled { onAgreement() }
    }

    private func waitForDecision() async -> Bool {
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
            guard !presenting else { return }
            presenting = true
            disclosureOrigin = NSApp?.keyWindow as? FloatingQueryPanel
            let panel = AIConsentPanel(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            panel.title = "AI 数据说明 · AI data disclosure"
            panel.isReleasedWhenClosed = false
            panel.hidesOnDeactivate = false
            panel.level = .modalPanel
            panel.contentView = NSHostingView(rootView: AIConsentExplanation(resolve: decide))
            panel.setContentSize(panel.contentView!.fittingSize)
            window = panel
            panel.dismissed = { [weak self] in self?.decide(false) }
            present(panel)
        }
    }

    func isDisclosureWindow(_ candidate: NSWindow?) -> Bool {
        guard let window else { return false }
        return candidate === window
    }

    func decide(_ allowed: Bool) { finish(allowed, returnFocus: true) }

    @discardableResult func dismissForFocusChange() -> Bool {
        finish(false, returnFocus: false)
    }

    @discardableResult private func finish(_ allowed: Bool, returnFocus: Bool) -> Bool {
        guard !waiters.isEmpty else { return false }
        let pending = waiters
        waiters.removeAll()
        defaults.set(allowed ? version : 0, forKey: Self.versionKey)
        accepted = allowed
        declined = !allowed
        window?.dismissed = nil
        if let window, window.isVisible { window.orderOut(nil) }
        window = nil
        if returnFocus { restoreFocus(to: disclosureOrigin) }
        disclosureOrigin = nil
        presenting = false
        for waiter in pending { waiter.resume(returning: allowed) }
        return true
    }

    func revoke() {
        defaults.removeObject(forKey: Self.versionKey)
        accepted = false
        declined = false
    }
}

private struct AIConsentExplanation: View {
    let resolve: (Bool) -> Void
    @StateObject private var copy = CopyFeedback()
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.padding) {
            SectionLabel("AI 数据说明 · AI data disclosure")
            Text("你要求 AI 处理的词句、长文、对话、文档段落和同传识别文字会发送给 DeepSeek。免费额度还会发送随机设备 ID、App 版本及计量信息。音频、截图图片、查询历史和单词本不会发送。")
            Text("未填自己的 Key 时，文字经开发者的 Cloudflare 中转发送给 DeepSeek。中转不记录正文。填写自己的 Key 时，文字直接发送给 DeepSeek。")
            Text("Words, sentences, long text, chat context, document paragraphs and live transcripts you ask AI to process are sent to DeepSeek. The free service also receives a random device ID, app version and usage metadata. Audio, screenshot images, lookup history and vocabulary lists stay on your Mac.")
            Text("Without a personal key, the developer’s Cloudflare proxy forwards the text to DeepSeek without logging its contents. With your own key, the app sends the text directly to DeepSeek.")
            if let url = AIConsent.policyURL {
                VStack(alignment: .leading, spacing: Theme.compact) {
                    Text("隐私政策 · Privacy policy")
                    Text(verbatim: url.absoluteString).font(Theme.mono(Theme.caption))
                    Button(copy.copied ? "已复制 · Copied" : "复制链接 · Copy URL") { copy.copy(url.absoluteString) }
                        .buttonStyle(BrutalButtonStyle(bordered: true)).accessibilityIdentifier("consent.copyPolicy")
                }
            }
            BrutalCellRow(count: 2) { index in
                Button { resolve(index == 0) } label: {
                    Text(index == 0 ? "同意并继续 · Agree" : "不同意 · Decline").brutalCellLabel()
                }.buttonStyle(BrutalButtonStyle()).accessibilityIdentifier(index == 0 ? "consent.agree" : "consent.decline")
            }
        }.font(Theme.font(Theme.body)).foregroundStyle(Theme.ink).padding(Theme.padding).frame(width: 480).fixedSize(horizontal: false, vertical: true).background(Theme.paper)
    }
}

struct ConsentReviewButton: View {
    let message: String
    var onAgreement: () -> Void = {}
    var body: some View {
        if message == AIConsentRequired.message {
            Button("查看说明") {
                Task {
                    await AIConsent.shared.review(onAgreement: onAgreement)
                }
            }.buttonStyle(BrutalButtonStyle(bordered: true)).accessibilityIdentifier("consent.review")
        }
    }
}

struct AIPrivacySettings: View {
    @ObservedObject var consent: AIConsent
    var body: some View {
        VStack(alignment: .leading, spacing: Theme.compact) {
            SectionLabel("隐私").accessibilityIdentifier("settings.privacy")
            Text(consent.accepted ? "已同意 AI 数据说明" : "尚未同意 AI 数据说明")
            HStack {
                Button("查看说明") { Task { await consent.review() } }
                if consent.accepted { Button("撤回同意") { consent.revoke() } }
                if let url = AIConsent.policyURL { Link("隐私政策", destination: url) }
            }.buttonStyle(BrutalButtonStyle(bordered: true))
        }.padding(Theme.padding)
    }
}
#endif
