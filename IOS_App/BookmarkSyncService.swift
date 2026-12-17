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

    private let baseURL = "https://etherworld.co"

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        let formatterWithFractional = ISO8601DateFormatter()
        formatterWithFractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let formatterBasic = ISO8601DateFormatter()
        formatterBasic.formatOptions = [.withInternetDateTime]

        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = formatterWithFractional.date(from: string) ?? formatterBasic.date(from: string) {
                return date
            }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid ISO8601 date: \(string)")
        }
        return decoder
    }

    private func validateResponse(_ response: URLResponse, data: Data, fallbackMessage: String) throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            throw NetworkManager.NetworkError.invalidResponse
        }
        if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
            throw NetworkManager.NetworkError.unauthorized
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            if let serverMessage = decodeServerError(data) {
                throw NetworkManager.NetworkError.serverError(serverMessage)
            }
            throw NetworkManager.NetworkError.serverError("\(fallbackMessage) (HTTP \(httpResponse.statusCode))")
        }
    }

    func fetchBookmarks(token: String) async throws -> [RemoteBookmark] {
        guard let url = URL(string: "\(baseURL)/auth/bookmarks") else {
            throw NetworkManager.NetworkError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        try validateResponse(response, data: data, fallbackMessage: "Failed to load bookmarks")

        struct BookmarksResponse: Codable { let bookmarks: [RemoteBookmark] }
        let decoded = try makeDecoder().decode(BookmarksResponse.self, from: data)
        return decoded.bookmarks
    }

    func saveBookmark(_ article: Article, token: String) async throws {
        guard let url = URL(string: "\(baseURL)/auth/bookmarks") else {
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
        try validateResponse(response, data: data, fallbackMessage: "Failed to save bookmark")
    }

    func removeBookmark(slug: String, token: String) async throws {
        let encodedSlug = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
        guard let url = URL(string: "\(baseURL)/auth/bookmarks/\(encodedSlug)") else {
            throw NetworkManager.NetworkError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        try validateResponse(response, data: data, fallbackMessage: "Failed to remove bookmark")
    }
}
