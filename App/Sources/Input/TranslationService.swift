#if APP_STORE
import AppKit

@MainActor final class TranslationService: NSObject {
    private let deliver: (String?) -> Void

    init(deliver: @escaping (String?) -> Void) { self.deliver = deliver }

    @objc(translateSelection:userData:error:)
    func translateSelection(_ pasteboard: NSPasteboard, userData: String?, error: AutoreleasingUnsafeMutablePointer<NSString?>?) {
        deliver(SelectionPolicy.selectedText(pasteboard.string(forType: .string)))
    }
}
#endif
