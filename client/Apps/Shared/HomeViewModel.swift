import Foundation
import PiKit

@MainActor
final class HomeViewModel: ObservableObject {
    let api: APIClient

    @Published private(set) var projects: [Project] = []
    @Published private(set) var hidden = 0
    @Published private(set) var total = 0
    @Published private(set) var hasMore = false
    @Published private(set) var nextOffset: Int?
    @Published private(set) var tempSessions: [TempSession] = []
    @Published private(set) var roots: [String] = []
    @Published private(set) var isLoadingMore = false
    @Published private(set) var query = ""
    @Published private(set) var isLoading = false
    @Published private(set) var error: Error?
    @Published private(set) var hasLoaded = false
    private var loadGeneration = 0

    init(api: APIClient) {
        self.api = api
    }

    func loadIfNeeded() async {
        guard !hasLoaded else { return }
        await load()
    }

    func load(query: String? = nil) async {
        let previousQuery = self.query
        if let query {
            self.query = query
        }
        let requestQuery = self.query
        if requestQuery != previousQuery {
            // A new search must not keep showing results for the old query if it fails
            // or while it is loading; refresh of the same query keeps rows until done.
            projects = []
            error = nil
        }
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        defer {
            if generation == loadGeneration {
                isLoading = false
            }
        }
        do {
            let page = try await api.projectsPage(query: requestQuery, limit: 40, offset: 0)
            guard generation == loadGeneration else { return }
            projects = []
            merge(page.projects)
            applyHeader(page)
            error = nil
            self.hasLoaded = true
        } catch {
            guard generation == loadGeneration else { return }
            if APIErrorMessage.isCancellation(error) { return }
            self.error = error
        }
    }

    func loadMore() async {
        guard !isLoadingMore, !isLoading, hasMore, let offset = nextOffset else { return }
        let requestQuery = query
        let generation = loadGeneration
        isLoadingMore = true
        defer { isLoadingMore = false }
        do {
            let page = try await api.projectsPage(query: requestQuery, limit: 40, offset: offset)
            guard generation == loadGeneration else { return }
            merge(page.projects)
            hidden = page.hidden
            total = page.total
            hasMore = page.hasMore
            nextOffset = page.nextOffset
            roots = page.roots
            tempSessions = page.tempSessions
            error = nil
        } catch {
            guard generation == loadGeneration else { return }
            if APIErrorMessage.isCancellation(error) { return }
            self.error = error
        }
    }

    private func merge(_ items: [Project]) {
        var seen = Set(projects.map(\.path))
        for item in items where seen.insert(item.path).inserted {
            projects.append(item)
        }
    }

    private func applyHeader(_ page: ProjectsResponse) {
        hidden = page.hidden
        total = page.total
        hasMore = page.hasMore
        nextOffset = page.nextOffset
        roots = page.roots
        tempSessions = page.tempSessions
    }
}
