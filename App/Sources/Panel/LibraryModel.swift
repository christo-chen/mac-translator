import SwiftUI

@MainActor final class LibraryModel: ObservableObject {
    @Published var history: [HistoryRecord] = []
    @Published var words: [SavedWord] = []
    @Published var search = ""
    @Published var notice = ""
    @Published var tab = 0
    var wordsChanged: (() -> Void)?
    let store: UserStore
    private var refreshTask: Task<Void, Never>?
    init(store: UserStore) { self.store = store }
    func refresh() {
        refreshTask?.cancel(); let query = search
        refreshTask = Task {
            do {
                let records = try await store.history(search: query), favorites = try await store.favorites(search: query)
                guard !Task.isCancelled else { return }; history = records; words = favorites
            } catch { if !Task.isCancelled { notice = error.localizedDescription } }
        }
    }
    func deleteHistory(_ id: Int) { Task { do { try await store.deleteHistory(id); refresh() } catch { notice = error.localizedDescription } } }
    func clearHistory() { Task { do { try await store.clearHistory(); refresh() } catch { notice = error.localizedDescription } } }
    func deleteWord(_ text: String) { Task { do { try await store.deleteFavorite(text); refresh(); wordsChanged?() } catch { notice = error.localizedDescription } } }
}
