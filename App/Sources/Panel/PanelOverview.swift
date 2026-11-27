import Foundation
import Combine

/// Independent of the main window's search/filter. Reads existing stores only.
@MainActor final class PanelOverview: ObservableObject {
    @Published var recent: [HistoryRecord] = []
    @Published var favoriteCount = 0
    private let store: UserStore?
    private var task: Task<Void,Never>?
    init(store: UserStore? = nil) { self.store = store }
    func refresh(historyEnabled: Bool? = nil) {
        task?.cancel()
        guard let store else { return }
        task = Task {
            do {
                let enabled: Bool
                if let historyEnabled { enabled = historyEnabled }
                else { enabled = try await store.historyEnabled() }
                let records = enabled ? try await store.history() : []
                let words = try await store.favorites()
                guard !Task.isCancelled else { return }
                recent = Array(records.filter { DictionaryPresentation.showsInRecent($0.text) }.prefix(DictionaryPresentation.recentLimit)); favoriteCount = words.count
            } catch { if !Task.isCancelled { recent = []; favoriteCount = 0 } }
        }
    }
}
