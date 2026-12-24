import Foundation
import PiKit

@MainActor
final class HomeViewModel: ObservableObject {
    let api: APIClient

    @Published private(set) var projects: [Project] = []
    @Published private(set) var isLoading = false
    @Published private(set) var error: Error?

    private var hasLoaded = false

    init(api: APIClient) {
        self.api = api
    }

    func loadIfNeeded() async {
        guard !hasLoaded else { return }
        await load()
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let items = try await api.projects()
            projects = items.sorted { lhs, rhs in
                if lhs.live != rhs.live { return lhs.live && !rhs.live }
                let left = lhs.name.isEmpty ? lhs.path : lhs.name
                let right = rhs.name.isEmpty ? rhs.path : rhs.name
                return left.localizedCaseInsensitiveCompare(right) == .orderedAscending
            }
            error = nil
            hasLoaded = true
        } catch {
            if APIErrorMessage.isCancellation(error) { return }
            self.error = error
        }
    }
}
