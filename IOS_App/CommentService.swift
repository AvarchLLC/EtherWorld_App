import Foundation
import Combine

struct BlockedUser: Codable, Identifiable, Hashable {
    let id: String
    let name: String
}

@MainActor
final class CommentModerationManager: ObservableObject {
    static let shared = CommentModerationManager()
    static let supportEmail = "contact@etherworld.co"

    private let blockedUsersKey = "blockedCommentUsers"

    @Published private(set) var blockedUsers: [BlockedUser] = []

    private static let blockedTermsRegex: NSRegularExpression? = {
        let terms = [
            "fuck", "fucking", "shit", "bitch", "asshole", "bastard",
            "cunt", "dick", "slut", "whore", "faggot", "fag",
            "nigger", "nigga", "retard", "kike", "spic", "chink",
            "tranny", "kys", "kill yourself"
        ]
        let pattern = "\\b(" + terms.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|") + ")\\b"
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }()

    private static let linkSpamRegex: NSRegularExpression? = {
        try? NSRegularExpression(
            pattern: "(https?://|www\\.|t\\.me/|discord\\.gg/|\\b[a-z0-9-]+\\.(com|net|org|io|xyz|co|ru|cn)/\\S*)",
            options: [.caseInsensitive]
        )
    }()

    private init() {
        loadBlockedUsers()
    }

    func isBlocked(userId: String) -> Bool {
        blockedUsers.contains { $0.id == userId }
    }

    func blockUser(id: String, name: String) {
        guard !isBlocked(userId: id) else { return }
        let displayName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        blockedUsers.append(BlockedUser(id: id, name: displayName.isEmpty ? "User" : displayName))
        saveBlockedUsers()
    }

    func unblockUser(id: String) {
        blockedUsers.removeAll { $0.id == id }
        saveBlockedUsers()
    }

    func filterError(for text: String) -> String? {
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        if let regex = Self.linkSpamRegex, regex.firstMatch(in: text, options: [], range: range) != nil {
            return "Links aren't allowed in comments to prevent spam."
        }
        if let regex = Self.blockedTermsRegex, regex.firstMatch(in: text, options: [], range: range) != nil {
            return "Please keep comments respectful — profanity or abusive language isn't allowed."
        }
        return nil
    }

    func reportMailtoURL(comment: ArticleComment, slug: String) -> URL? {
        var components = URLComponents()
        components.scheme = "mailto"
        components.path = Self.supportEmail
        let bodyText = """
        Please review the following comment:

        Comment ID: \(comment.id)
        Article Slug: \(slug)
        Author: \(comment.authorName) (\(comment.userId))
        Comment Text:
        \(comment.body)
        """
        components.queryItems = [
            URLQueryItem(name: "subject", value: "Report Comment #\(comment.id) (\(slug))"),
            URLQueryItem(name: "body", value: bodyText)
        ]
        return components.url
    }

    private func loadBlockedUsers() {
        guard let data = UserDefaults.standard.data(forKey: blockedUsersKey),
              let decoded = try? JSONDecoder().decode([BlockedUser].self, from: data) else {
            return
        }
        blockedUsers = decoded
    }

    private func saveBlockedUsers() {
        guard let data = try? JSONEncoder().encode(blockedUsers) else { return }
        UserDefaults.standard.set(data, forKey: blockedUsersKey)
    }
}

struct ArticleComment: Identifiable, Codable, Hashable {
    let id: Int
    let postSlug: String
    let userId: String
    let authorName: String
    let body: String
    let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case postSlug = "post_slug"
        case userId = "user_id"
        case authorName = "author_name"
        case body
        case createdAt = "created_at"
    }
}

final class CommentService {
    static let shared = CommentService()
    private init() {}

    func fetchComments(slug: String) async throws -> [ArticleComment] {
        let encodedSlug = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
        guard let url = URL(string: "\(EtherWorldAPI.baseURL)/auth/comments/\(encodedSlug)") else {
            throw NetworkManager.NetworkError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        try EtherWorldAPI.validateResponse(response, data: data, fallbackMessage: "Failed to load comments")

        struct CommentsResponse: Codable { let comments: [ArticleComment] }
        let decoded = try EtherWorldAPI.makeISO8601Decoder().decode(CommentsResponse.self, from: data)
        return decoded.comments
    }

    func postComment(slug: String, body: String, token: String) async throws -> ArticleComment {
        let encodedSlug = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
        guard let url = URL(string: "\(EtherWorldAPI.baseURL)/auth/comments/\(encodedSlug)") else {
            throw NetworkManager.NetworkError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let payload = ["body": body]
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        try EtherWorldAPI.validateResponse(response, data: data, fallbackMessage: "Failed to post comment")

        struct PostCommentResponse: Codable { let comment: ArticleComment }
        let decoded = try EtherWorldAPI.makeISO8601Decoder().decode(PostCommentResponse.self, from: data)
        return decoded.comment
    }

    func deleteComment(slug: String, commentId: Int, token: String) async throws {
        let encodedSlug = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
        guard let url = URL(string: "\(EtherWorldAPI.baseURL)/auth/comments/\(encodedSlug)/\(commentId)") else {
            throw NetworkManager.NetworkError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await URLSession.shared.data(for: request)
        try EtherWorldAPI.validateResponse(response, data: data, fallbackMessage: "Failed to delete comment")
    }
}
