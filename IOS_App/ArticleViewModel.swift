import Foundation
import SwiftUI
import Combine

@MainActor
final class ArticleViewModel: ObservableObject {
    @Published private(set) var articles: [Article] = []
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var isLoadingMore: Bool = false
    @Published private(set) var hasMoreArticles: Bool = true
    @Published var errorMessage: String?
    @Published private(set) var lastUpdated: Date?
    
    private let service: ArticleService
    private let paginatedService: PaginatedArticleService?
    private let saveKey = "savedArticlesIds"
    private let savedArticlesListKey = "savedArticlesList"
    private let readKey = "readArticles"
    private let lastUpdatedKey = "lastArticlesUpdate"
    private var currentPage: Int = 1
    private let pageSize: Int = 50
    
    private let cacheURL: URL = {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
        return caches.appendingPathComponent("articles-cache.json")
    }()
    
    private let savedArticlesURL: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first!
        return docs.appendingPathComponent("saved-articles.json")
    }()
    
    @Published private(set) var fullSavedArticles: [Article] = []
    @Published private(set) var searchResults: [Article] = []
    @Published var searchText: String = ""
    
    private var searchCancellable: AnyCancellable?
    private var accountDeletedCancellable: AnyCancellable?
    private weak var authManager: AuthenticationManager?
    private var isSyncingBookmarks = false
    private var skipRemoteBookmarkSyncForSession = false
    private var lastSyncedUserId: String?
    private var pushedLocalBookmarkSlugs: Set<String> = []
    private let pushedBookmarksKeyPrefix = "pushedBookmarkSlugs"
    
    init(service: ArticleService = ServiceFactory.makeArticleService(environment: .production)) {
        self.service = service
        self.paginatedService = service as? PaginatedArticleService
        loadCachedArticles()
        loadSavedArticlesFromFile()
        loadSavedState()
        loadReadState()
        loadLastUpdated()
        setupSearch()
        accountDeletedCancellable = NotificationCenter.default.publisher(for: .etherworldAccountDeleted)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.clearLocalBookmarksOnAccountDeletion()
            }
    }

    func configureAuth(_ authManager: AuthenticationManager) {
        self.authManager = authManager
        refreshSyncSessionIfNeeded(for: authManager)
    }

    func resetBookmarkSyncSession() {
        skipRemoteBookmarkSyncForSession = false
        lastSyncedUserId = nil
        pushedLocalBookmarkSlugs = []
    }

    private func pushedBookmarksDefaultsKey(for userId: String?) -> String {
        if let userId, !userId.isEmpty {
            return "\(pushedBookmarksKeyPrefix)_\(userId)"
        }
        return pushedBookmarksKeyPrefix
    }

    private func loadPushedBookmarkSlugs(for userId: String?) {
        let key = pushedBookmarksDefaultsKey(for: userId)
        let stored = UserDefaults.standard.stringArray(forKey: key) ?? []
        pushedLocalBookmarkSlugs = Set(stored)
    }

    private func savePushedBookmarkSlugs(for userId: String?) {
        let key = pushedBookmarksDefaultsKey(for: userId)
        UserDefaults.standard.set(Array(pushedLocalBookmarkSlugs), forKey: key)
    }

    private func refreshSyncSessionIfNeeded(for authManager: AuthenticationManager) {
        let userId = authManager.currentUser?.id
        if userId != lastSyncedUserId {
            lastSyncedUserId = userId
            skipRemoteBookmarkSyncForSession = false
            loadPushedBookmarkSlugs(for: userId)
        }
    }
    
    private func setupSearch() {
        searchCancellable = $searchText
            .debounce(for: .milliseconds(500), scheduler: RunLoop.main)
            .removeDuplicates()
            .sink { [weak self] query in
                if query.count >= 2 {
                    Task { [weak self] in
                        await self?.performSearch(query: query)
                    }
                } else {
                    self?.searchResults = []
                }
            }
    }
    
    private func performSearch(query: String) async {
        do {
            let results = try await service.searchArticles(query: query)
            self.searchResults = results.map { article in
                var mutableArticle = article
                mutableArticle.isSaved = isSaved(article: article)
                return mutableArticle
            }
        } catch {
            print("Search error: \(error)")
        }
    }

    var articleService: ArticleService { service }
    
    func load() async {
        guard !isLoading else { return }
        isLoading = true
        currentPage = 1
        hasMoreArticles = true
        defer { isLoading = false }

        // Quick connectivity check to provide clearer UX when offline
        if !(await isOnline()) {
            print("⚠️ No network connectivity detected")
            if !self.articles.isEmpty {
                self.errorMessage = "Using cached articles — no network connection"
            } else {
                self.errorMessage = "No network connection. Check your internet and try again."
            }
            return
        }

        do {
            let result = try await service.fetchArticles()
            enrichSavedArticles(with: result)
            self.articles = result.map { article in
                var mutableArticle = article
                mutableArticle.isSaved = isSaved(article: article)
                return mutableArticle
            }
            saveCache(articles)
            // Prefetch images for first screen to accelerate rendering
            await prefetchImages(count: 10)
            self.errorMessage = nil
            saveLastUpdated()
            // Check if we got fewer than expected (means no more pages)
            if result.count < pageSize {
                hasMoreArticles = false
            }
            SpotlightIndexer.index(articles: self.articles)
        } catch {
            let message = "Failed to load articles: \(error.localizedDescription)"
            print("❌ Article load error: \(error)")
            // If we have cached articles, keep showing them but inform user
            if !self.articles.isEmpty {
                self.errorMessage = "Using cached articles — network error: \(error.localizedDescription)"
            } else {
                self.errorMessage = message
            }
        }
    }

    /// Tries a quick request to the Ghost base URL to check connectivity and provides richer diagnostics
    private func isOnline(timeout: TimeInterval = 6.0) async -> Bool {
        guard let url = URL(string: Configuration.ghostBaseURL) else { return false }
        var request = URLRequest(url: url)
        // Some servers don't handle HEAD consistently, use GET for a clearer result
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        let session = URLSession.shared
        do {
            let (_, response) = try await session.data(for: request)
            if let http = response as? HTTPURLResponse {
                print("🔌 Connectivity check HTTP status: \(http.statusCode)")
                return (200...399).contains(http.statusCode)
            }
            print("🔌 Connectivity check: non-HTTP response received, considered online")
            return true
        } catch {
            if let urlErr = error as? URLError {
                print("🔌 Connectivity check failed: URL error \(urlErr.code) - \(urlErr.localizedDescription)")
            } else {
                print("🔌 Connectivity check failed: \(error.localizedDescription)")
            }
            return false
        }
    }
    
    func loadMore() async {
        guard !isLoadingMore, !isLoading, hasMoreArticles else { return }
        guard let paginatedService = paginatedService else { return }
        
        isLoadingMore = true
        defer { isLoadingMore = false }
        
        currentPage += 1
        do {
            let result = try await paginatedService.fetchArticles(page: currentPage, limit: pageSize)
            if result.isEmpty {
                hasMoreArticles = false
            } else {
                enrichSavedArticles(with: result)
                let newArticles = result.map { article in
                    var mutableArticle = article
                    mutableArticle.isSaved = isSaved(article: article)
                    return mutableArticle
                }
                // Filter out duplicates
                let existingIds = Set(articles.map { $0.id })
                let uniqueNew = newArticles.filter { !existingIds.contains($0.id) }
                articles.append(contentsOf: uniqueNew)
                
                if result.count < pageSize {
                    hasMoreArticles = false
                }
            }
            SpotlightIndexer.index(articles: self.articles)
        } catch {
            currentPage -= 1 // Revert on error
            print("❌ Load more error: \(error)")
            errorMessage = "Failed to load more articles: \(error.localizedDescription)"
        }
    }

    func toggleSaved(article: Article) {
        let wasSaved = isSaved(article: article)
        let previousFullSaved = fullSavedArticles
        let previousFeedSaved = articles.first(where: { $0.id == article.id || $0.resolvedSlug == article.resolvedSlug })?.isSaved
        let previousSearchSaved = searchResults.first(where: { $0.id == article.id || $0.resolvedSlug == article.resolvedSlug })?.isSaved

        let targetNowSaved = !wasSaved
        applySavedState(for: article, isSaved: targetNowSaved)

        saveSavedArticlesToFile()
        saveSavedState()
        
        // Haptic feedback
        HapticFeedback.shared.impact(.light)

        guard let authManager, authManager.isAuthenticated else { return }
        refreshSyncSessionIfNeeded(for: authManager)
        guard !skipRemoteBookmarkSyncForSession else { return }

        let syncUserId = authManager.currentUser?.id
        let isBackendSessionUser = authManager.isBackendSessionUser

        Task { [weak self] in
            guard let self else { return }
            guard let token = await authManager.authTokenForBackend() else {
                if isBackendSessionUser {
                    self.revertSavedState(
                        for: article,
                        previousFullSaved: previousFullSaved,
                        previousFeedSaved: previousFeedSaved,
                        previousSearchSaved: previousSearchSaved
                    )
                } else {
                    self.skipRemoteBookmarkSyncForSession = true
                }
                return
            }

            do {
                if targetNowSaved {
                    try await BookmarkSyncService.shared.saveBookmark(article, token: token)
                    self.pushedLocalBookmarkSlugs.insert(article.resolvedSlug)
                    self.savePushedBookmarkSlugs(for: syncUserId)
                } else {
                    try await BookmarkSyncService.shared.removeBookmark(slug: article.resolvedSlug, token: token)
                    self.pushedLocalBookmarkSlugs.remove(article.resolvedSlug)
                    self.savePushedBookmarkSlugs(for: syncUserId)
                }
            } catch NetworkManager.NetworkError.unauthorized {
                // Backend rejects Firebase-only tokens with 401/403; keep local bookmark and disable remote sync for this user.
                self.skipRemoteBookmarkSyncForSession = true
            } catch {
                if isBackendSessionUser {
                    print("⚠️ Bookmark sync failed, reverting optimistic update: \(error)")
                    self.revertSavedState(
                        for: article,
                        previousFullSaved: previousFullSaved,
                        previousFeedSaved: previousFeedSaved,
                        previousSearchSaved: previousSearchSaved
                    )
                } else {
                    print("⚠️ Bookmark sync skipped for Firebase-only user: \(error)")
                }
            }
        }
    }

    func syncBookmarksWithBackend() async {
        guard let authManager, authManager.isAuthenticated, !isSyncingBookmarks else { return }
        refreshSyncSessionIfNeeded(for: authManager)
        guard !skipRemoteBookmarkSyncForSession else { return }
        guard let token = await authManager.authTokenForBackend() else { return }

        let syncUserId = authManager.currentUser?.id
        isSyncingBookmarks = true
        defer { isSyncingBookmarks = false }

        do {
            let remoteBookmarks = try await BookmarkSyncService.shared.fetchBookmarks(token: token)
            let remoteSlugs = Set(remoteBookmarks.map(\.slug))
            let localSlugs = Set(fullSavedArticles.map(\.resolvedSlug))

            let localOnly = fullSavedArticles.filter {
                !remoteSlugs.contains($0.resolvedSlug) && !pushedLocalBookmarkSlugs.contains($0.resolvedSlug)
            }

            var didModifyLocal = false
            for remote in remoteBookmarks where !localSlugs.contains(remote.slug) {
                if let matched = articles.first(where: { $0.resolvedSlug == remote.slug }) {
                    var savedArticle = matched
                    savedArticle.isSaved = true
                    fullSavedArticles.append(savedArticle)
                } else {
                    let placeholder = Article(
                        id: remote.slug,
                        title: remote.title ?? remote.slug,
                        excerpt: remote.excerpt ?? "",
                        contentHTML: "",
                        publishedAt: remote.createdAt ?? Date(),
                        url: "\(Configuration.ghostBaseURL)/\(remote.slug)",
                        author: nil,
                        authorSlug: nil,
                        authorProfileImage: nil,
                        imageURL: remote.featureImage.flatMap { URL(string: $0) },
                        tags: [],
                        readingTimeMinutes: nil,
                        visibility: "public",
                        slug: remote.slug,
                        isSaved: true,
                        isRead: isRead(articleId: remote.slug)
                    )
                    fullSavedArticles.append(placeholder)
                }
                didModifyLocal = true
            }

            if didModifyLocal {
                loadSavedState()
                saveSavedArticlesToFile()
                saveSavedState()
            }

            for article in localOnly {
                do {
                    try await BookmarkSyncService.shared.saveBookmark(article, token: token)
                    pushedLocalBookmarkSlugs.insert(article.resolvedSlug)
                    savePushedBookmarkSlugs(for: syncUserId)
                } catch NetworkManager.NetworkError.unauthorized {
                    skipRemoteBookmarkSyncForSession = true
                    break
                } catch {
                    print("⚠️ Failed pushing local bookmark \(article.resolvedSlug): \(error)")
                }
            }
        } catch NetworkManager.NetworkError.unauthorized {
            skipRemoteBookmarkSyncForSession = true
        } catch {
            print("⚠️ Failed to sync bookmarks from backend: \(error)")
        }
    }

    private func applySavedState(for article: Article, isSaved nowSaved: Bool) {
        for i in articles.indices where articles[i].id == article.id || articles[i].resolvedSlug == article.resolvedSlug {
            articles[i].isSaved = nowSaved
        }
        for i in searchResults.indices where searchResults[i].id == article.id || searchResults[i].resolvedSlug == article.resolvedSlug {
            searchResults[i].isSaved = nowSaved
        }

        if nowSaved {
            if !fullSavedArticles.contains(where: { $0.id == article.id || $0.resolvedSlug == article.resolvedSlug }) {
                var newSaved = article
                newSaved.isSaved = true
                fullSavedArticles.append(newSaved)
            }
        } else {
            fullSavedArticles.removeAll { $0.id == article.id || $0.resolvedSlug == article.resolvedSlug }
        }
    }

    private func revertSavedState(
        for article: Article,
        previousFullSaved: [Article],
        previousFeedSaved: Bool?,
        previousSearchSaved: Bool?
    ) {
        fullSavedArticles = previousFullSaved
        if let previousFeedSaved {
            for i in articles.indices where articles[i].id == article.id || articles[i].resolvedSlug == article.resolvedSlug {
                articles[i].isSaved = previousFeedSaved
            }
        }
        if let previousSearchSaved {
            for i in searchResults.indices where searchResults[i].id == article.id || searchResults[i].resolvedSlug == article.resolvedSlug {
                searchResults[i].isSaved = previousSearchSaved
            }
        }
        saveSavedArticlesToFile()
        saveSavedState()
    }

    private func clearLocalBookmarksOnAccountDeletion() {
        fullSavedArticles = []
        skipRemoteBookmarkSyncForSession = false
        lastSyncedUserId = nil
        pushedLocalBookmarkSlugs.removeAll()
        for i in articles.indices {
            articles[i].isSaved = false
        }
        for i in searchResults.indices {
            searchResults[i].isSaved = false
        }
        try? FileManager.default.removeItem(at: savedArticlesURL)
        UserDefaults.standard.removeObject(forKey: saveKey)
    }

    private func enrichSavedArticles(with fetched: [Article]) {
        var updated = false
        for i in fullSavedArticles.indices {
            let saved = fullSavedArticles[i]
            if saved.contentHTML.isEmpty,
               let full = fetched.first(where: { $0.id == saved.id || $0.resolvedSlug == saved.resolvedSlug }) {
                var enriched = full
                enriched.isSaved = true
                enriched.isRead = saved.isRead || full.isRead
                fullSavedArticles[i] = enriched
                updated = true
            }
        }
        if updated {
            saveSavedArticlesToFile()
            saveSavedState()
        }
    }
    
    var savedArticles: [Article] {
        fullSavedArticles
    }
    
    private func loadSavedArticlesFromFile() {
        guard let data = try? Data(contentsOf: savedArticlesURL) else { return }
        if let decoded = try? JSONDecoder().decode([Article].self, from: data) {
            self.fullSavedArticles = decoded.filter { $0.isPublic }
        }
    }
    
    private func saveSavedArticlesToFile() {
        guard let data = try? JSONEncoder().encode(fullSavedArticles) else { return }
        try? data.write(to: savedArticlesURL)
    }
    
    func isSaved(article: Article) -> Bool {
        return fullSavedArticles.contains(where: { $0.id == article.id || $0.resolvedSlug == article.resolvedSlug })
    }

    private func isSaved(articleId: String) -> Bool {
        return fullSavedArticles.contains(where: { $0.id == articleId })
    }
    
    private func loadSavedState() {
        // Just sync current feed with fullSavedArticles
        for i in 0..<articles.count {
            articles[i].isSaved = isSaved(article: articles[i])
        }
        for i in 0..<searchResults.count {
            searchResults[i].isSaved = isSaved(article: searchResults[i])
        }
    }
    
    private func saveSavedState() {
        // IDs are now derived from fullSavedArticles
        let savedIds = fullSavedArticles.map { $0.id }
        UserDefaults.standard.set(savedIds, forKey: saveKey)
    }
    
    private func isRead(articleId: String) -> Bool {
        let read = UserDefaults.standard.stringArray(forKey: readKey) ?? []
        return read.contains(articleId)
    }
    
    private func loadReadState() {
        let read = UserDefaults.standard.stringArray(forKey: readKey) ?? []
        articles = articles.map { article in
            var mutableArticle = article
            mutableArticle.isRead = read.contains(article.id)
            return mutableArticle
        }
    }
    
    private func saveReadState() {
        let readIds = articles.filter { $0.isRead }.map { $0.id }
        UserDefaults.standard.set(readIds, forKey: readKey)
    }

    func markAsRead(article: Article) {
        if let index = articles.firstIndex(where: { $0.id == article.id }) {
            articles[index].isRead = true
        }
        if let searchIndex = searchResults.firstIndex(where: { $0.id == article.id }) {
            searchResults[searchIndex].isRead = true
        }
        
        // Persist read state
        var readIds = UserDefaults.standard.stringArray(forKey: readKey) ?? []
        if !readIds.contains(article.id) {
            readIds.append(article.id)
            UserDefaults.standard.set(readIds, forKey: readKey)
        }
    }

    private func loadCachedArticles() {
        guard let data = try? Data(contentsOf: cacheURL) else { return }
        if let decoded = try? JSONDecoder().decode([Article].self, from: data) {
            self.articles = decoded.filter { $0.isPublic }
        }
    }
    
    private func saveCache(_ articles: [Article]) {
        guard let data = try? JSONEncoder().encode(articles) else { return }
        try? data.write(to: cacheURL)
    }
    
    private func prefetchImages(count: Int) async {
        let session = URLSession(configuration: {
            let c = URLSessionConfiguration.default
            c.requestCachePolicy = .returnCacheDataElseLoad
            c.urlCache = URLCache.shared
            return c
        }())
        let targets = articles.prefix(count)
        await withTaskGroup(of: Void.self) { group in
            for article in targets {
                if let url = article.imageURL {
                    group.addTask {
                        if let (data, _) = try? await session.data(from: url), let img = UIImage(data: data) {
                            await ImageCache.shared.set(img, forKey: url.absoluteString)
                        }
                    }
                }
                if let url = article.authorProfileImage {
                    group.addTask {
                        if let (data, _) = try? await session.data(from: url), let img = UIImage(data: data) {
                            await ImageCache.shared.set(img, forKey: url.absoluteString)
                        }
                    }
                }
            }
        }
    }
    
    private func loadLastUpdated() {
        if let timestamp = UserDefaults.standard.object(forKey: lastUpdatedKey) as? Date {
            self.lastUpdated = timestamp
        }
    }
    
    private func saveLastUpdated() {
        let now = Date()
        UserDefaults.standard.set(now, forKey: lastUpdatedKey)
        self.lastUpdated = now
    }
    
    func lastUpdatedText() -> String {
        guard let lastUpdated = lastUpdated else { return "" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: lastUpdated, relativeTo: Date())
    }
}

