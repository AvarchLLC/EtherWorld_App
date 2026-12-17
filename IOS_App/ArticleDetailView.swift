import SwiftUI
import WebKit
import UIKit
import Combine

struct ArticleDetailView: View {
    let article: Article
    @EnvironmentObject var viewModel: ArticleViewModel
    @EnvironmentObject var authManager: AuthenticationManager
    @StateObject private var detailVM: ArticleDetailViewModel
    @ObservedObject private var audioReader = AudioReaderManager.shared
    @ObservedObject private var highlightsManager = HighlightsManager.shared
    @State private var isSaved: Bool = false
    @State private var isRead: Bool = false
    @State private var scrollOffset: CGFloat = 0
    @State private var isExcerptExpanded: Bool = false
    @State private var showingHighlightSheet: Bool = false
    @State private var showingLoginSheet: Bool = false
    @State private var hasLoggedRead: Bool = false

    private var canReadFullArticle: Bool {
        authManager.isAuthenticated || detailVM.article.isPublic
    }
    
    private var excerptWords: [String] {
        detailVM.article.displayExcerpt.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
    }
    
    private var displayedExcerpt: String {
        if isExcerptExpanded || excerptWords.count <= 30 {
            return detailVM.article.displayExcerpt
        } else {
            return excerptWords.prefix(30).joined(separator: " ") + "..."
        }
    }
    
    init(article: Article) {
        self.article = article
        _detailVM = StateObject(wrappedValue: ArticleDetailViewModel(article: article))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Hero Image
                if let imageURL = detailVM.article.imageURL {
                    CachedAsyncImage(url: imageURL) { image in
                        image
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .accessibilityLabel(LocalizedStringKey("article.coverImageAccessibility"))
                            .transition(.opacity)
                    } placeholder: {
                        ZStack {
                            Rectangle()
                                .fill(
                                    LinearGradient(
                                        gradient: Gradient(colors: [
                                            Color.gray.opacity(0.1),
                                            Color.gray.opacity(0.2),
                                            Color.gray.opacity(0.1)
                                        ]),
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                            ProgressView()
                        }
                        .frame(height: 250)
                    }
                }
                
                VStack(alignment: .leading, spacing: 12) {
                    Text(detailVM.article.displayTitle)
                        .font(.title)
                        .bold()
                        .accessibilityAddTraits(.isHeader)

                    if canReadFullArticle {
                        AudioPlayerControls(article: detailVM.article)
                    }
                    
                    // Expandable Excerpt
                    VStack(alignment: .leading, spacing: 4) {
                        Text(displayedExcerpt)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        
                        if excerptWords.count > 30 {
                            Button(action: {
                                withAnimation {
                                    isExcerptExpanded.toggle()
                                }
                            }) {
                                Text(LocalizedStringKey(isExcerptExpanded ? "article.showLess" : "article.showMore"))
                                    .font(.caption)
                                    .foregroundColor(.blue)
                                        .bold()
                                }
                            }
                        }
                        
                        HStack(spacing: 12) {
                            if let author = detailVM.article.author, let authorSlug = detailVM.article.authorSlug {
                                NavigationLink(destination: AuthorProfileView(authorSlug: authorSlug)) {
                                    HStack(spacing: 8) {
                                        if let profileImage = detailVM.article.authorProfileImage {
                                            CachedAsyncImage(url: profileImage) { image in
                                                image
                                                    .resizable()
                                                    .scaledToFill()
                                                    .frame(width: 32, height: 32)
                                                    .clipShape(Circle())
                                            } placeholder: {
                                                Circle()
                                                    .fill(Color.gray.opacity(0.2))
                                                    .frame(width: 32, height: 32)
                                            }
                                        } else {
                                            Circle()
                                                .fill(Color.gray.opacity(0.2))
                                                .frame(width: 32, height: 32)
                                        }
                                        
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(author)
                                                .font(.subheadline)
                                                .foregroundColor(.blue)
                                                .bold()
                                            Text(detailVM.article.publishedAt, format: Date.FormatStyle(date: .abbreviated, time: .omitted))
                                                .font(.caption)
                                                .foregroundColor(.gray)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            } else if let author = detailVM.article.author {
                                HStack(spacing: 8) {
                                    Circle()
                                        .fill(Color.gray.opacity(0.2))
                                        .frame(width: 32, height: 32)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(author)
                                            .font(.subheadline)
                                            .foregroundColor(.gray)
                                        Text(detailVM.article.publishedAt, format: Date.FormatStyle(date: .abbreviated, time: .omitted))
                                            .font(.caption)
                                            .foregroundColor(.gray)
                                    }
                                }
                            }
                            Spacer()
                        }
                        
                        Divider()
                            .padding(.vertical, 8)

                        if canReadFullArticle {
                            DynamicHTMLContentView(html: detailVM.article.displayContent)
                            if detailVM.article.isPublic {
                                ArticleCommentsSection(
                                    slug: detailVM.article.resolvedSlug,
                                    onRequestSignIn: { showingLoginSheet = true }
                                )
                            }
                        } else {
                            membersOnlyCard
                        }
                    }
                    .padding()
                }
            }
            .navigationTitle(LocalizedStringKey("article.articleTitle"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarItems(trailing: 
                HStack(spacing: 16) {
                    ShareLink(item: URL(string: detailVM.article.url) ?? URL(fileURLWithPath: ""), subject: Text(detailVM.article.displayTitle), message: Text(detailVM.article.displayExcerpt)) {
                        Image(systemName: "square.and.arrow.up")
                            .foregroundColor(.blue)
                    }
                    .accessibilityLabel(LocalizedStringKey("article.share"))
                    .accessibilityHint(LocalizedStringKey("article.shareHint"))

                    Button(action: {
                        showingHighlightSheet = true
                        HapticFeedback.light()
                    }) {
                        Image(systemName: "highlighter")
                            .foregroundColor(.indigo)
                    }
                    .disabled(!canReadFullArticle)
                    .accessibilityLabel("Add highlight")
                    .accessibilityIdentifier("article-highlight-button")
                    
                    Button(action: {
                        isSaved.toggle()
                        viewModel.toggleSaved(article: detailVM.article)
                        HapticFeedback.medium()
                    }) {
                        Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                            .foregroundColor(.blue)
                    }
                    .accessibilityLabel(LocalizedStringKey(isSaved ? "article.removeBookmark" : "article.bookmark"))
                    .accessibilityHint(LocalizedStringKey(isSaved ? "article.removeBookmarkHint" : "article.addBookmarkHint"))
                }
            )
            .sheet(isPresented: $showingHighlightSheet) {
                AddHighlightSheet(article: detailVM.article)
            }
            .sheet(isPresented: $showingLoginSheet) {
                LoginView()
                    .environmentObject(authManager)
            }
            .onAppear {
                isSaved = viewModel.isSaved(article: detailVM.article)
                isRead = detailVM.article.isRead
                if canReadFullArticle {
                    // Mark as read when user opens the article
                    self.viewModel.markAsRead(article: detailVM.article)
                    AnalyticsManager.shared.log(.articleOpen, params: ["id": detailVM.article.id])
                    if !hasLoggedRead {
                        hasLoggedRead = true
                        ReadingStatsManager.shared.recordArticleRead(article: detailVM.article)
                    }
                }
            }
            .onChange(of: viewModel.fullSavedArticles) { _, _ in
                isSaved = viewModel.isSaved(article: detailVM.article)
            }
            .task {
                if canReadFullArticle {
                    await detailVM.loadContentIfNeeded(service: viewModel.articleService)
                }
            }
            .onChange(of: authManager.isAuthenticated) { _, isAuthenticated in
                if isAuthenticated && canReadFullArticle {
                    viewModel.markAsRead(article: detailVM.article)
                    if !hasLoggedRead {
                        hasLoggedRead = true
                        ReadingStatsManager.shared.recordArticleRead(article: detailVM.article)
                    }
                    Task {
                        await detailVM.loadContentIfNeeded(service: viewModel.articleService)
                    }
                }
            }
    }

    private var membersOnlyCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.fill")
                .font(.title2)
                .foregroundStyle(.blue)
                .padding(12)
                .background(Color.blue.opacity(0.12))
                .clipShape(Circle())

            Text("Sign in to read this members-only article")
                .font(.headline)
                .multilineTextAlignment(.center)

            Text("Sign in to your EtherWorld account to unlock members-only stories.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            Button {
                showingLoginSheet = true
            } label: {
                Text("Sign in")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .cornerRadius(12)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("article-members-sign-in-button")
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(16)
        .padding(.vertical, 8)
    }
}

struct ScrollOffsetPreferenceKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = nextValue()
    }
}

struct DynamicHTMLContentView: View {
    let html: String
    @State private var contentHeight: CGFloat = 500
    
    var body: some View {
        WebViewContainer(html: html, contentHeight: $contentHeight)
            .frame(height: contentHeight)
    }
}

private enum ArticleHTMLRenderer {
    static func resolvedThemeClass(appThemeRaw: String, colorScheme: ColorScheme) -> String {
        let hasStoredTheme = UserDefaults.standard.string(forKey: "appTheme") != nil
        let theme = hasStoredTheme ? (AppTheme(rawValue: appThemeRaw) ?? .system) : AppTheme.fromUserDefaults()
        switch theme {
        case .dark:
            return "theme-dark"
        case .light:
            return "theme-light"
        case .system:
            return colorScheme == .dark ? "theme-dark" : "theme-light"
        }
    }

    static func wrapTables(in html: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: "<table\\b[^>]*>.*?</table>",
            options: [.caseInsensitive, .dotMatchesLineSeparators]
        ) else {
            return html
        }
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        return regex.stringByReplacingMatches(
            in: html,
            options: [],
            range: range,
            withTemplate: "<div class=\"table-wrap\" style=\"overflow-x:auto\">$0</div>"
        )
    }

    static func wrapHTMLDocument(bodyHTML: String, themeClass: String) -> String {
        let processedBody = wrapTables(in: bodyHTML)
        return """
        <html>
        <head>
            <meta charset="UTF-8">
            <meta name="viewport" content="width=device-width, initial-scale=1.0">
            <style>
                body {
                    font-family: -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto;
                    font-size: 16px;
                    line-height: 1.6;
                    margin: 0;
                    padding: 10px;
                    color: #333333;
                }
                img { max-width: 100%; height: auto; display: block; margin: 12px 0; }
                a { color: #007AFF; }
                h1, h2, h3, h4 { color: #111111; }
                h1 { font-size: 1.625em; font-weight: 700; line-height: 1.25; margin: 24px 0 12px; }
                h2 { font-size: 1.375em; font-weight: 700; line-height: 1.3; margin: 20px 0 10px; }
                h3 { font-size: 1.15em; font-weight: 600; line-height: 1.35; margin: 16px 0 8px; }
                h4 { font-size: 1.0em; font-weight: 600; line-height: 1.4; margin: 14px 0 6px; }
                p { margin: 10px 0; }
                strong { color: #111111; }
                em { color: #333333; }
                ul, ol { margin: 10px 0; padding-left: 24px; }
                li { margin: 6px 0; }
                hr { border: none; border-top: 1px solid #d0d7de; margin: 20px 0; }
                blockquote {
                    margin: 14px 0;
                    padding: 10px 14px;
                    border-left: 3px solid #007AFF;
                    background-color: #f5f7fa;
                    color: #444444;
                    border-radius: 0 6px 6px 0;
                }
                code {
                    font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
                    font-size: 0.875em;
                    background-color: #f2f4f7;
                    padding: 2px 5px;
                    border-radius: 4px;
                }
                pre {
                    font-family: ui-monospace, SFMono-Regular, Menlo, Monaco, Consolas, monospace;
                    font-size: 0.875em;
                    line-height: 1.5;
                    background-color: #f2f4f7;
                    padding: 12px 14px;
                    border-radius: 8px;
                    overflow-x: auto;
                    -webkit-overflow-scrolling: touch;
                    margin: 14px 0;
                }
                pre code { background: none; padding: 0; border-radius: 0; font-size: inherit; }
                .table-wrap { overflow-x: auto; -webkit-overflow-scrolling: touch; margin: 14px 0; }
                table { width: 100%; border-collapse: collapse; font-size: 0.9375em; }
                th, td { border: 1px solid #d0d7de; padding: 8px 12px; text-align: left; vertical-align: top; }
                th { background-color: #f4f6f8; font-weight: 600; color: #111111; }

                body.theme-dark { color: #e0e0e0; }
                body.theme-dark a { color: #64B5F6; }
                body.theme-dark h1,
                body.theme-dark h2,
                body.theme-dark h3,
                body.theme-dark h4 { color: #ffffff; }
                body.theme-dark strong { color: #f0f0f0; }
                body.theme-dark em { color: #e0e0e0; }
                body.theme-dark hr { border-top-color: #3a3d42; }
                body.theme-dark blockquote {
                    border-left-color: #64B5F6;
                    background-color: #1e2228;
                    color: #c8cdd4;
                }
                body.theme-dark code { background-color: #25282c; color: #e6edf3; }
                body.theme-dark pre { background-color: #1b1e23; color: #e6edf3; }
                body.theme-dark pre code { background: none; }
                body.theme-dark th,
                body.theme-dark td { border-color: #3a3d42; }
                body.theme-dark th { background-color: #25282c; color: #ffffff; }

                @media (prefers-color-scheme: dark) {
                    body:not(.theme-light) { color: #e0e0e0; }
                    body:not(.theme-light) a { color: #64B5F6; }
                    body:not(.theme-light) h1,
                    body:not(.theme-light) h2,
                    body:not(.theme-light) h3,
                    body:not(.theme-light) h4 { color: #ffffff; }
                    body:not(.theme-light) strong { color: #f0f0f0; }
                    body:not(.theme-light) em { color: #e0e0e0; }
                    body:not(.theme-light) hr { border-top-color: #3a3d42; }
                    body:not(.theme-light) blockquote {
                        border-left-color: #64B5F6;
                        background-color: #1e2228;
                        color: #c8cdd4;
                    }
                    body:not(.theme-light) code { background-color: #25282c; color: #e6edf3; }
                    body:not(.theme-light) pre { background-color: #1b1e23; color: #e6edf3; }
                    body:not(.theme-light) pre code { background: none; }
                    body:not(.theme-light) th,
                    body:not(.theme-light) td { border-color: #3a3d42; }
                    body:not(.theme-light) th { background-color: #25282c; color: #ffffff; }
                }
            </style>
            <script>
                function sendHeight() {
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.heightHandler) {
                        window.webkit.messageHandlers.heightHandler.postMessage(document.documentElement.scrollHeight);
                    }
                }
                function attachImageListeners() {
                    var images = document.querySelectorAll('img');
                    for (var i = 0; i < images.length; i++) {
                        var img = images[i];
                        if (img.complete) {
                            sendHeight();
                        } else {
                            img.addEventListener('load', sendHeight);
                            img.addEventListener('error', sendHeight);
                        }
                    }
                }
                window.addEventListener('load', function() {
                    sendHeight();
                    attachImageListeners();
                    setTimeout(sendHeight, 300);
                });
                window.addEventListener('resize', sendHeight);
                if (typeof ResizeObserver !== 'undefined') {
                    new ResizeObserver(sendHeight).observe(document.body);
                }
            </script>
        </head>
        <body class="\(themeClass)">\(processedBody)</body>
        </html>
        """
    }
}

struct WebViewContainer: UIViewRepresentable {
    let html: String
    @Binding var contentHeight: CGFloat
    @AppStorage("appTheme") private var appThemeRaw: String = AppTheme.system.rawValue
    @Environment(\.colorScheme) private var colorScheme

    private func sanitizeVisiblePercentSpaces(in html: String) -> String {
        // Replace percent-encoded spaces that leaked into rendered text ("%20" or "% 20")
        // but avoid changing anything inside tags/attributes to keep URLs intact.
        var output = ""
        output.reserveCapacity(html.count)

        var inTag = false
        var textBuffer = ""
        textBuffer.reserveCapacity(min(html.count, 1024))

        func flushText() {
            guard !textBuffer.isEmpty else { return }
            var cleaned = textBuffer
            if let regex = try? NSRegularExpression(pattern: "%\\s?20") {
                let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
                cleaned = regex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: " ")
            }
            output.append(cleaned)
            textBuffer.removeAll(keepingCapacity: true)
        }

        for ch in html {
            if ch == "<" {
                flushText()
                inTag = true
                output.append(ch)
            } else if ch == ">" {
                inTag = false
                output.append(ch)
            } else {
                if inTag {
                    output.append(ch)
                } else {
                    textBuffer.append(ch)
                }
            }
        }
        flushText()

        return output
    }
    
    func makeUIView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "heightHandler")
        let config = WKWebViewConfiguration()
        config.userContentController = contentController
        
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.navigationDelegate = context.coordinator
        
        let safeBodyHTML = sanitizeVisiblePercentSpaces(in: html)
        let themeClass = ArticleHTMLRenderer.resolvedThemeClass(appThemeRaw: appThemeRaw, colorScheme: colorScheme)
        context.coordinator.lastLoadedBodyHTML = safeBodyHTML
        context.coordinator.lastLoadedThemeClass = themeClass
        let htmlString = ArticleHTMLRenderer.wrapHTMLDocument(bodyHTML: safeBodyHTML, themeClass: themeClass)
        webView.loadHTMLString(htmlString, baseURL: URL(string: "https://etherworld.co"))
        
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        // When translation completes, the SwiftUI `html` changes. We must reload
        // the web view, otherwise it will keep showing the initial (English) HTML.
        let safeBodyHTML = sanitizeVisiblePercentSpaces(in: html)
        let themeClass = ArticleHTMLRenderer.resolvedThemeClass(appThemeRaw: appThemeRaw, colorScheme: colorScheme)
        guard safeBodyHTML != context.coordinator.lastLoadedBodyHTML || themeClass != context.coordinator.lastLoadedThemeClass else { return }
        context.coordinator.lastLoadedBodyHTML = safeBodyHTML
        context.coordinator.lastLoadedThemeClass = themeClass
        let htmlString = ArticleHTMLRenderer.wrapHTMLDocument(bodyHTML: safeBodyHTML, themeClass: themeClass)
        uiView.loadHTMLString(htmlString, baseURL: URL(string: "https://etherworld.co"))
    }
    
    func makeCoordinator() -> Coordinator {
        Coordinator(contentHeight: $contentHeight)
    }
    
    class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        @Binding var contentHeight: CGFloat
        var lastLoadedBodyHTML: String = ""
        var lastLoadedThemeClass: String = ""
        
        init(contentHeight: Binding<CGFloat>) {
            _contentHeight = contentHeight
        }
        
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            webView.evaluateJavaScript("document.documentElement.scrollHeight") { (result, _) in
                if let height = result as? CGFloat {
                    DispatchQueue.main.async {
                        self.contentHeight = height
                    }
                } else if let number = result as? NSNumber {
                    DispatchQueue.main.async {
                        self.contentHeight = CGFloat(truncating: number)
                    }
                }
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            guard navigationAction.navigationType == .linkActivated,
                  let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }

            if isInternalURL(url) {
                decisionHandler(.allow)
                return
            }

            DispatchQueue.main.async {
                UIApplication.shared.open(url)
            }
            decisionHandler(.cancel)
        }

        private func isInternalURL(_ url: URL) -> Bool {
            guard let host = url.host?.lowercased() else { return false }
            return host == "etherworld.co" || host.hasSuffix(".etherworld.co")
        }
        
        // Listen for height updates from ResizeObserver
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            if message.name == "heightHandler" {
                if let height = message.body as? CGFloat {
                    DispatchQueue.main.async { self.contentHeight = height }
                } else if let number = message.body as? NSNumber {
                    DispatchQueue.main.async { self.contentHeight = CGFloat(truncating: number) }
                } else if let doubleVal = message.body as? Double {
                    DispatchQueue.main.async { self.contentHeight = CGFloat(doubleVal) }
                }
            }
        }
    }
}

struct HTMLContentView: UIViewRepresentable {
    let html: String
    @AppStorage("appTheme") private var appThemeRaw: String = AppTheme.system.rawValue
    @Environment(\.colorScheme) private var colorScheme

    private func sanitizeVisiblePercentSpaces(in html: String) -> String {
        var output = ""
        output.reserveCapacity(html.count)

        var inTag = false
        var textBuffer = ""
        textBuffer.reserveCapacity(min(html.count, 1024))

        func flushText() {
            guard !textBuffer.isEmpty else { return }
            var cleaned = textBuffer
            if let regex = try? NSRegularExpression(pattern: "%\\s?20") {
                let range = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
                cleaned = regex.stringByReplacingMatches(in: cleaned, options: [], range: range, withTemplate: " ")
            }
            output.append(cleaned)
            textBuffer.removeAll(keepingCapacity: true)
        }

        for ch in html {
            if ch == "<" {
                flushText()
                inTag = true
                output.append(ch)
            } else if ch == ">" {
                inTag = false
                output.append(ch)
            } else {
                if inTag {
                    output.append(ch)
                } else {
                    textBuffer.append(ch)
                }
            }
        }
        flushText()

        return output
    }
    
    func makeUIView(context: Context) -> WKWebView {
        let contentController = WKUserContentController()
        contentController.add(context.coordinator, name: "heightHandler")
        let config = WKWebViewConfiguration()
        config.userContentController = contentController

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.isOpaque = false
        webView.backgroundColor = .clear
        
        let safeBodyHTML = sanitizeVisiblePercentSpaces(in: html)
        let themeClass = ArticleHTMLRenderer.resolvedThemeClass(appThemeRaw: appThemeRaw, colorScheme: colorScheme)
        context.coordinator.lastLoadedBodyHTML = safeBodyHTML
        context.coordinator.lastLoadedThemeClass = themeClass
        let htmlString = ArticleHTMLRenderer.wrapHTMLDocument(bodyHTML: safeBodyHTML, themeClass: themeClass)
        webView.loadHTMLString(htmlString, baseURL: nil)
        
        return webView
    }
    
    func updateUIView(_ uiView: WKWebView, context: Context) {
        let safeBodyHTML = sanitizeVisiblePercentSpaces(in: html)
        let themeClass = ArticleHTMLRenderer.resolvedThemeClass(appThemeRaw: appThemeRaw, colorScheme: colorScheme)
        guard safeBodyHTML != context.coordinator.lastLoadedBodyHTML || themeClass != context.coordinator.lastLoadedThemeClass else { return }
        context.coordinator.lastLoadedBodyHTML = safeBodyHTML
        context.coordinator.lastLoadedThemeClass = themeClass
        let htmlString = ArticleHTMLRenderer.wrapHTMLDocument(bodyHTML: safeBodyHTML, themeClass: themeClass)
        uiView.loadHTMLString(htmlString, baseURL: nil)
    }
    
    class Coordinator: NSObject, WKScriptMessageHandler {
        var lastLoadedBodyHTML: String = ""
        var lastLoadedThemeClass: String = ""

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            // Height message received but we don't need to do anything
            // The content will naturally expand
        }
    }
    
    func makeCoordinator() -> Coordinator {
        return Coordinator()
    }
}

#Preview {
    NavigationStack {
        ArticleDetailView(article: Article(
            id: "1",
            title: "Sample Title",
            excerpt: "Short excerpt for preview purposes.",
            contentHTML: "<p>Full content</p>",
            publishedAt: .now,
            url: "https://example.com",
            author: "Preview",
            authorSlug: "preview",
            authorProfileImage: nil,
            imageURL: nil,
            tags: ["Swift"],
            readingTimeMinutes: 5
        ))
        .environmentObject(ArticleViewModel())
        .environmentObject(AuthenticationManager())
    }
}

