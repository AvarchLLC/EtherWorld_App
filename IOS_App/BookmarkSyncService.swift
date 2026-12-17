import Foundation

struct RemoteBookmark: Codable, Hashable {
    let slug: String
    let title: String?
    let featureImage: String?
    let excerpt: String?
    let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case slug
        case title
        case featureImage = "feature_image"
        case excerpt
        case createdAt = "created_at"
    }
}

final class BookmarkSyncService {
    static let shared = BookmarkSyncService()
    private init() {}

    func fetchBookmarks(token: String) async throws -> [RemoteBookmark] {
        guard let url = URL(string: "\(EtherWorldAPI.baseURL)/auth/bookmarks") else {
            throw NetworkManager.NetworkError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        try EtherWorldAPI.validateResponse(response, data: data, fallbackMessage: "Failed to load bookmarks")

        struct BookmarksResponse: Codable { let bookmarks: [RemoteBookmark] }
        let decoded = try EtherWorldAPI.makeISO8601Decoder().decode(BookmarksResponse.self, from: data)
        return decoded.bookmarks
    }

    func saveBookmark(_ article: Article, token: String) async throws {
        guard let url = URL(string: "\(EtherWorldAPI.baseURL)/auth/bookmarks") else {
            throw NetworkManager.NetworkError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        struct SaveBookmarkPayload: Encodable {
            let slug: String
            let title: String?
            let feature_image: String?
            let excerpt: String?
        }

        let payload = SaveBookmarkPayload(
            slug: article.resolvedSlug,
            title: article.title,
            feature_image: article.imageURL?.absoluteString,
            excerpt: article.excerpt
        )
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        try EtherWorldAPI.validateResponse(response, data: data, fallbackMessage: "Failed to save bookmark")
    }

    func removeBookmark(slug: String, token: String) async throws {
        let encodedSlug = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
        guard let url = URL(string: "\(EtherWorldAPI.baseURL)/auth/bookmarks/\(encodedSlug)") else {
            throw NetworkManager.NetworkError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        try EtherWorldAPI.validateResponse(response, data: data, fallbackMessage: "Failed to remove bookmark")
    }
}
