import Foundation

struct Article: Identifiable, Hashable, Codable {
    let id: String
    let title: String
    let excerpt: String
    let contentHTML: String
    let publishedAt: Date
    let url: String
    let author: String?
    let authorSlug: String?
    let authorProfileImage: URL?
    let imageURL: URL?
    let tags: [String]
    let readingTimeMinutes: Int?
    var visibility: String? = "public"
    var isSaved: Bool = false
    var isRead: Bool = false

    var isPublic: Bool {
        (visibility ?? "public") == "public"
    }
    
    // Helper property to get display title
    var displayTitle: String {
        return title
    }
    
    // Helper property to get display excerpt
    var displayExcerpt: String {
        return excerpt
    }
    
    // Helper property to get display content
    var displayContent: String {
        return contentHTML
    }
}