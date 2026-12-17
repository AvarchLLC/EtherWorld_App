import SwiftUI
import Combine

@MainActor
final class ArticleCommentsViewModel: ObservableObject {
    static let maxCharacterCount = 1000

    @Published private(set) var comments: [ArticleComment] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isPosting = false
    @Published private(set) var deletingCommentIds: Set<Int> = []
    @Published var errorMessage: String?
    @Published var actionError: String?
    @Published var backendAuthRejected = false

    func loadComments(slug: String) async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            comments = try await CommentService.shared.fetchComments(slug: slug)
        } catch {
            errorMessage = message(for: error, fallback: "Could not load comments.")
        }
    }

    func postComment(slug: String, rawBody: String, authManager: AuthenticationManager) async -> Bool {
        let trimmed = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= Self.maxCharacterCount else { return false }
        guard !isPosting else { return false }

        isPosting = true
        actionError = nil
        defer { isPosting = false }

        guard let token = await authManager.authTokenForBackend() else {
            backendAuthRejected = true
            actionError = "Sign in with email to comment."
            return false
        }

        do {
            let created = try await CommentService.shared.postComment(slug: slug, body: trimmed, token: token)
            comments.insert(created, at: 0)
            return true
        } catch NetworkManager.NetworkError.unauthorized {
            backendAuthRejected = true
            actionError = "Sign in with email to comment."
            return false
        } catch {
            actionError = message(for: error, fallback: "Could not post comment. Please try again.")
            return false
        }
    }

    func deleteComment(slug: String, comment: ArticleComment, authManager: AuthenticationManager) async {
        guard !deletingCommentIds.contains(comment.id) else { return }
        deletingCommentIds.insert(comment.id)
        actionError = nil
        defer { deletingCommentIds.remove(comment.id) }

        guard let token = await authManager.authTokenForBackend() else {
            backendAuthRejected = true
            actionError = "Sign in with email to manage comments."
            return
        }

        do {
            try await CommentService.shared.deleteComment(slug: slug, commentId: comment.id, token: token)
            comments.removeAll { $0.id == comment.id }
        } catch NetworkManager.NetworkError.unauthorized {
            backendAuthRejected = true
            actionError = "Sign in with email to manage comments."
        } catch {
            actionError = message(for: error, fallback: "Could not delete comment. Please try again.")
        }
    }

    private func message(for error: Error, fallback: String) -> String {
        if let networkError = error as? NetworkManager.NetworkError {
            switch networkError {
            case .serverError(let msg): return msg
            case .unauthorized: return "Sign in with email to comment."
            default: return fallback
            }
        }
        return fallback
    }
}

struct ArticleCommentsSection: View {
    let slug: String
    let onRequestSignIn: () -> Void

    @EnvironmentObject var authManager: AuthenticationManager
    @Environment(\.openURL) private var openURL
    @StateObject private var commentsVM = ArticleCommentsViewModel()
    @ObservedObject private var moderation = CommentModerationManager.shared
    @AppStorage("acceptedCommentGuidelines") private var acceptedCommentGuidelines = false
    @State private var draftText = ""
    @State private var showingTermsSheet = false
    @State private var showingReportConfirmation = false

    private var trimmedDraft: String {
        draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var visibleComments: [ArticleComment] {
        commentsVM.comments.filter { !moderation.isBlocked(userId: $0.userId) }
    }

    private var canPostAsEmailUser: Bool {
        authManager.isAuthenticated && authManager.isBackendSessionUser && !commentsVM.backendAuthRejected
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Divider()
                .padding(.vertical, 4)

            HStack(spacing: 8) {
                Text("Comments")
                    .font(.title3)
                    .fontWeight(.bold)

                if !visibleComments.isEmpty {
                    Text("\(visibleComments.count)")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.16))
                        .clipShape(Capsule())
                }
                Spacer()
            }

            composerSection

            if let actionError = commentsVM.actionError {
                Text(actionError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            commentsListSection
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: slug) {
            await commentsVM.loadComments(slug: slug)
        }
        .onChange(of: authManager.isAuthenticated) { _, _ in
            commentsVM.backendAuthRejected = false
            commentsVM.actionError = nil
        }
        .sheet(isPresented: $showingTermsSheet) {
            CommentGuidelinesSheet(
                onAgree: {
                    acceptedCommentGuidelines = true
                    showingTermsSheet = false
                    submitDraft()
                },
                onCancel: {
                    showingTermsSheet = false
                }
            )
            .presentationDetents([.medium])
        }
        .alert("Report Submitted", isPresented: $showingReportConfirmation) {
            Button("OK", role: .cancel) { }
        } message: {
            Text("Thanks, we'll review this within 24 hours")
        }
    }

    private func handlePostTap() {
        guard !trimmedDraft.isEmpty else { return }
        if !acceptedCommentGuidelines {
            showingTermsSheet = true
            return
        }
        submitDraft()
    }

    private func submitDraft() {
        let candidate = trimmedDraft
        guard !candidate.isEmpty else { return }
        if let filterError = moderation.filterError(for: candidate) {
            commentsVM.actionError = filterError
            return
        }
        Task {
            let posted = await commentsVM.postComment(
                slug: slug,
                rawBody: draftText,
                authManager: authManager
            )
            if posted {
                draftText = ""
                HapticFeedback.light()
            }
        }
    }

    @ViewBuilder
    private var composerSection: some View {
        if !authManager.isAuthenticated {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Join the conversation")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                    Text("Sign in to share your thoughts on this article.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Sign in to comment") {
                    onRequestSignIn()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .accessibilityIdentifier("comments-sign-in-button")
            }
            .padding(14)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(12)
        } else if !canPostAsEmailUser {
            HStack(spacing: 10) {
                Image(systemName: "envelope.badge")
                    .foregroundStyle(.secondary)
                Text("Sign in with email to comment")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(14)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(12)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Write a comment...", text: $draftText, axis: .vertical)
                    .lineLimit(3...6)
                    .textFieldStyle(.plain)
                    .padding(10)
                    .background(Color(.tertiarySystemBackground))
                    .cornerRadius(10)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                    )
                    .onChange(of: draftText) { _, newValue in
                        if newValue.count > ArticleCommentsViewModel.maxCharacterCount {
                            draftText = String(newValue.prefix(ArticleCommentsViewModel.maxCharacterCount))
                        }
                    }
                    .accessibilityIdentifier("comment-input-field")

                HStack {
                    Text("\(trimmedDraft.count)/\(ArticleCommentsViewModel.maxCharacterCount)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)

                    Spacer()

                    Button {
                        handlePostTap()
                    } label: {
                        HStack(spacing: 6) {
                            if commentsVM.isPosting {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text("Post")
                                .fontWeight(.semibold)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(trimmedDraft.isEmpty || commentsVM.isPosting)
                    .accessibilityIdentifier("comment-post-button")
                }
            }
            .padding(14)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(12)
        }
    }

    @ViewBuilder
    private var commentsListSection: some View {
        if commentsVM.isLoading && commentsVM.comments.isEmpty {
            HStack(spacing: 10) {
                ProgressView()
                Text("Loading comments...")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 16)
        } else if let error = commentsVM.errorMessage, commentsVM.comments.isEmpty {
            VStack(spacing: 10) {
                Text(error)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Retry") {
                    Task { await commentsVM.loadComments(slug: slug) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity)
            .padding(16)
            .background(Color(.secondarySystemBackground))
            .cornerRadius(12)
        } else if visibleComments.isEmpty {
            Text("No comments yet")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.vertical, 16)
        } else {
            LazyVStack(alignment: .leading, spacing: 10) {
                ForEach(visibleComments) { comment in
                    commentRow(comment)
                }
            }
        }
    }

    private func commentRow(_ comment: ArticleComment) -> some View {
        let isOwnComment = canPostAsEmailUser && comment.userId == authManager.currentUser?.id
        let isDeleting = commentsVM.deletingCommentIds.contains(comment.id)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(comment.authorName)
                    .font(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)

                Text(comment.createdAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                if isOwnComment {
                    Button(role: .destructive) {
                        Task {
                            await commentsVM.deleteComment(
                                slug: slug,
                                comment: comment,
                                authManager: authManager
                            )
                        }
                    } label: {
                        if isDeleting {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "trash")
                                .font(.caption)
                        }
                    }
                    .disabled(isDeleting)
                    .accessibilityLabel("Delete comment")
                } else {
                    Menu {
                        Button {
                            if let url = moderation.reportMailtoURL(comment: comment, slug: slug) {
                                openURL(url)
                            }
                            showingReportConfirmation = true
                        } label: {
                            Label("Report comment", systemImage: "flag")
                        }

                        Button(role: .destructive) {
                            moderation.blockUser(id: comment.userId, name: comment.authorName)
                            HapticFeedback.medium()
                        } label: {
                            Label("Block user", systemImage: "hand.raised")
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Comment options")
                }
            }

            Text(comment.body)
                .font(.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(12)
    }
}

private struct CommentGuidelinesSheet: View {
    let onAgree: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.title2)
                        .foregroundStyle(.blue)
                    Text("Community Guidelines")
                        .font(.title3)
                        .fontWeight(.bold)
                }

                Text("By posting you agree to EtherWorld's community guidelines. No abusive, hateful or spam content. Offending content and users will be removed.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer()

                VStack(spacing: 10) {
                    Button {
                        onAgree()
                    } label: {
                        Text("Agree")
                            .fontWeight(.semibold)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.blue)
                            .foregroundColor(.white)
                            .cornerRadius(12)
                    }
                    .buttonStyle(.plain)

                    Button(role: .cancel) {
                        onCancel()
                    } label: {
                        Text("Cancel")
                            .fontWeight(.medium)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(24)
            .navigationBarTitleDisplayMode(.inline)
        }
    }
}

struct BlockedUsersRow: View {
    @ObservedObject private var moderation = CommentModerationManager.shared

    var body: some View {
        NavigationLink {
            BlockedUsersListView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "hand.raised.fill")
                    .foregroundStyle(.red)
                    .frame(width: 28)
                    .font(.system(size: 16))
                Text("Blocked Users")
                    .fontWeight(.medium)
                Spacer()
                if !moderation.blockedUsers.isEmpty {
                    Text("\(moderation.blockedUsers.count)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .foregroundStyle(.primary)
    }
}

struct BlockedUsersListView: View {
    @ObservedObject private var moderation = CommentModerationManager.shared

    var body: some View {
        Group {
            if moderation.blockedUsers.isEmpty {
                ContentUnavailableView(
                    "No blocked users",
                    systemImage: "hand.raised.slash",
                    description: Text("Users you block from article comments will appear here.")
                )
            } else {
                List {
                    ForEach(moderation.blockedUsers) { user in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(user.name)
                                    .font(.body)
                                    .fontWeight(.medium)
                            }
                            Spacer()
                            Button("Unblock") {
                                moderation.unblockUser(id: user.id)
                                HapticFeedback.light()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("Blocked Users")
        .navigationBarTitleDisplayMode(.inline)
    }
}
