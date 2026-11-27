import Foundation
import Combine

struct PanelPreferenceValues: Codable, Equatable {
    var selectionEnabled = false
    var pinned = false
    var oxfordGuideHandled = false
    var aiFundingHandled = false
    init(selectionEnabled: Bool = false,pinned: Bool = false,oxfordGuideHandled: Bool = false,aiFundingHandled: Bool = false) {
        self.selectionEnabled = selectionEnabled; self.pinned = pinned; self.oxfordGuideHandled = oxfordGuideHandled
        self.aiFundingHandled = aiFundingHandled
    }
    private enum CodingKeys: String,CodingKey { case selectionEnabled,pinned,oxfordGuideHandled,aiFundingHandled }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        selectionEnabled = try values.decodeIfPresent(Bool.self,forKey: .selectionEnabled) ?? false
        pinned = try values.decodeIfPresent(Bool.self,forKey: .pinned) ?? false
        oxfordGuideHandled = try values.decodeIfPresent(Bool.self,forKey: .oxfordGuideHandled) ?? false
        aiFundingHandled = try values.decodeIfPresent(Bool.self,forKey: .aiFundingHandled) ?? false
    }
}
protocol PanelPreferenceStore {
    func load() throws -> PanelPreferenceValues
    func save(_ values: PanelPreferenceValues) throws
}
struct PanelPreferenceFile: PanelPreferenceStore {
    let url: URL
    func load() throws -> PanelPreferenceValues {
        guard FileManager.default.fileExists(atPath: url.path) else { return PanelPreferenceValues() }
        return try PropertyListDecoder().decode(PanelPreferenceValues.self, from: Data(contentsOf: url))
    }
    func save(_ values: PanelPreferenceValues) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListEncoder().encode(values).write(to: url, options: .atomic)
    }
}
@MainActor final class PanelPreferences: ObservableObject {
    @Published private(set) var values: PanelPreferenceValues
    @Published var notice = ""
    private let store: PanelPreferenceStore
    init(store: PanelPreferenceStore) {
        self.store = store
        do { values = try store.load() }
        catch { values = PanelPreferenceValues(); notice = "无法读取面板偏好，已使用默认关闭状态" }
    }
    func setPinned(_ enabled: Bool) { var next = values; next.pinned = enabled; persist(next) }
    func dismissDictionaryRecommendation() { var next = values; next.oxfordGuideHandled = true; persist(next) }
    func acknowledgeFunding() { var next = values;next.aiFundingHandled = true;persist(next) }
    @discardableResult func setSelection(_ enabled: Bool, permissionGranted: Bool) -> Bool {
        var next = values; next.selectionEnabled = enabled && permissionGranted
        persist(next)
        // A lost permission must disable observation even if writing the preference fails.
        if !permissionGranted && values.selectionEnabled { var safe = values; safe.selectionEnabled = false; values = safe }
        return values.selectionEnabled
    }
    private func persist(_ next: PanelPreferenceValues) {
        do { try store.save(next); values = next; notice = "" }
        catch { notice = "面板偏好保存失败，未更改开关状态" }
    }
}
