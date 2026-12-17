import SwiftUI

struct ProfileSettingsView: View {
    @EnvironmentObject var authManager: AuthenticationManager
    @State private var showingLogoutConfirmation = false
    @State private var showingDeleteConfirmation = false
    @State private var showingExportSheet = false
    @State private var showingLoginSheet = false
    @State private var nameDraft = ""
    @State private var newsletterDraft = false

    private var trimmedNameDraft: String {
        nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var currentServerName: String {
        (authManager.accountProfile?.name ?? authManager.currentUser?.name ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var newsletterBinding: Binding<Bool> {
        Binding(
            get: { newsletterDraft },
            set: { newValue in
                let previous = newsletterDraft
                newsletterDraft = newValue
                Task {
                    let ok = await authManager.updateAccountNewsletter(newValue)
                    if !ok {
                        newsletterDraft = previous
                    } else {
                        HapticFeedback.light()
                    }
                }
            }
        )
    }
    
    var body: some View {
        NavigationStack {
            List {
                // Profile Section
                if authManager.isAuthenticated, let user = authManager.currentUser {
                    Section {
                        HStack(spacing: 16) {
                            // Avatar
                            Circle()
                                .fill(
                                    LinearGradient(
                                        colors: [.blue, .purple],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .frame(width: 60, height: 60)
                                .overlay(
                                    Text(user.name?.prefix(1).uppercased() ?? user.email.prefix(1).uppercased())
                                        .font(.title)
                                        .fontWeight(.bold)
                                        .foregroundColor(.white)
                                )
                            
                            VStack(alignment: .leading, spacing: 4) {
                                Text(user.name ?? "User")
                                    .font(.headline)
                                Text(user.email)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                
                                HStack(spacing: 4) {
                                    Image(systemName: providerIcon(user.authProvider))
                                        .font(.caption2)
                                    Text(providerName(user.authProvider))
                                        .font(.caption2)
                                }
                                .foregroundStyle(.blue)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.blue.opacity(0.1))
                                .cornerRadius(8)
                            }
                            
                            Spacer()
                        }
                        .padding(.vertical, 8)

                        if authManager.isBackendSessionUser {
                            if authManager.isLoadingAccountProfile && !authManager.isBackendAccountAvailable {
                                HStack(spacing: 10) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Loading profile...")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } else if authManager.isBackendAccountAvailable {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack(spacing: 8) {
                                        TextField("Display name", text: $nameDraft)
                                            .textContentType(.name)
                                            .textFieldStyle(.roundedBorder)
                                            .disabled(authManager.isUpdatingAccountProfile)
                                            .accessibilityIdentifier("profile-name-field")

                                        Button {
                                            Task {
                                                let ok = await authManager.updateAccountName(nameDraft)
                                                if ok {
                                                    HapticFeedback.light()
                                                }
                                            }
                                        } label: {
                                            if authManager.isUpdatingAccountProfile {
                                                ProgressView()
                                                    .controlSize(.small)
                                            } else {
                                                Text("Save")
                                            }
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                        .disabled(
                                            trimmedNameDraft.isEmpty ||
                                            trimmedNameDraft == currentServerName ||
                                            authManager.isUpdatingAccountProfile
                                        )
                                        .accessibilityIdentifier("profile-name-save-button")
                                    }

                                    Toggle("Newsletter emails", isOn: newsletterBinding)
                                        .disabled(authManager.isUpdatingAccountProfile)
                                        .accessibilityIdentifier("profile-newsletter-toggle")

                                    if let profileError = authManager.accountProfileError {
                                        Text(profileError)
                                            .font(.caption)
                                            .foregroundStyle(.red)
                                    }
                                }
                                .padding(.top, 4)
                            }
                        }
                    } header: {
                        Text(LocalizedStringKey("profile.title"))
                    }
                } else if !authManager.isAuthenticated {
                    Section {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Sign in to sync your preferences and access members-only content.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)

                            Button {
                                showingLoginSheet = true
                            } label: {
                                Text("Sign in")
                                    .fontWeight(.semibold)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(Color.blue)
                                    .foregroundColor(.white)
                                    .cornerRadius(10)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("profile-sign-in-button")
                        }
                        .padding(.vertical, 4)
                    } header: {
                        Text(LocalizedStringKey("profile.title"))
                    }
                }
                
                // Reading - native features
                Section {
                    NavigationLink {
                        ReadingStatsView()
                    } label: {
                        Label("Reading Stats & Streak", systemImage: "flame.fill")
                    }
                    .accessibilityIdentifier("profile-reading-stats-link")

                    NavigationLink {
                        HighlightsView()
                    } label: {
                        Label("Highlights & Notes", systemImage: "highlighter")
                    }
                    .accessibilityIdentifier("profile-highlights-link")
                } header: {
                    Text("Reading")
                }

                if authManager.isAuthenticated {
                    // Account Management
                    Section {
                        HStack {
                            Label(LocalizedStringKey("profile.activeSessions"), systemImage: "laptopcomputer.and.iphone")
                            Spacer()
                            Text("Coming soon")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityLabel(LocalizedStringKey("profile.activeSessions"))
                        .accessibilityHint("Feature coming soon")
                        
                        Button {
                            showingExportSheet = true
                        } label: {
                            Label(LocalizedStringKey("profile.exportData"), systemImage: "square.and.arrow.up")
                        }
                        .foregroundStyle(.primary)
                    } header: {
                        Text(LocalizedStringKey("account.accountManagement"))
                    }
                }
                
                // Settings Sections
                SettingsSectionsView()
                
                if authManager.isAuthenticated {
                    // Danger Zone
                    Section {
                        Button(role: .destructive) {
                            showingLogoutConfirmation = true
                        } label: {
                            Label(LocalizedStringKey("profile.signOut"), systemImage: "rectangle.portrait.and.arrow.right")
                        }
                        .disabled(authManager.isLoading)
                        
                        DeleteAccountRow(showingConfirmation: $showingDeleteConfirmation)
                    } header: {
                        Text(LocalizedStringKey("profile.dangerZone"))
                    } footer: {
                        Text(LocalizedStringKey("profile.deleteWarning"))
                    }
                }
            }
            .navigationTitle(LocalizedStringKey("profile.title"))
            .navigationBarTitleDisplayMode(.large)
            .alert(LocalizedStringKey("profile.signOut"), isPresented: $showingLogoutConfirmation) {
                Button(role: .cancel) { } label: { Text(LocalizedStringKey("common.cancel")) }
                Button(role: .destructive) {
                    authManager.logout()
                } label: { Text(LocalizedStringKey("common.signOut")) }
            } message: {
                Text(LocalizedStringKey("profile.signOutConfirm"))
            }
            .accountDeletionAlerts(isPresented: $showingDeleteConfirmation, authManager: authManager)
            .sheet(isPresented: $showingExportSheet) {
                DataExportView()
            }
            .sheet(isPresented: $showingLoginSheet) {
                LoginView()
                    .environmentObject(authManager)
            }
            .task {
                syncProfileDrafts()
                await authManager.refreshBackendAccountProfile()
            }
            .onChange(of: authManager.isAuthenticated) { _, isAuthenticated in
                if isAuthenticated {
                    syncProfileDrafts()
                    Task { await authManager.refreshBackendAccountProfile() }
                }
            }
            .onChange(of: authManager.accountProfile) { _, _ in
                syncProfileDrafts()
            }
        }
    }

    private func syncProfileDrafts() {
        nameDraft = authManager.accountProfile?.name ?? authManager.currentUser?.name ?? ""
        if let remoteNewsletter = authManager.accountProfile?.newsletter {
            newsletterDraft = remoteNewsletter
        } else {
            newsletterDraft = UserDefaults.standard.bool(forKey: "newsletterOptIn")
        }
    }
    
    private func providerIcon(_ provider: AuthenticationManager.AuthProvider) -> String {
        switch provider {
        case .email: return "envelope.fill"
        case .apple: return "applelogo"
        case .google: return "g.circle.fill"
        }
    }
    
    private func providerName(_ provider: AuthenticationManager.AuthProvider) -> String {
        switch provider {
        case .email: return "Email"
        case .apple: return "Apple"
        case .google: return "Google"
        }
    }
}

struct DeleteAccountRow: View {
    @EnvironmentObject var authManager: AuthenticationManager
    @Binding var showingConfirmation: Bool

    var body: some View {
        Button(role: .destructive) {
            showingConfirmation = true
        } label: {
            HStack {
                Label(LocalizedStringKey("profile.deleteAccount"), systemImage: "trash")
                if authManager.isLoading {
                    Spacer()
                    ProgressView()
                }
            }
        }
        .disabled(authManager.isLoading)
    }
}

private struct AccountDeletionAlertsModifier: ViewModifier {
    @Binding var isPresented: Bool
    @ObservedObject var authManager: AuthenticationManager

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { authManager.deleteAccountError != nil },
            set: { if !$0 { authManager.deleteAccountError = nil } }
        )
    }

    func body(content: Content) -> some View {
        content
            .alert(LocalizedStringKey("profile.deleteAccount"), isPresented: $isPresented) {
                Button(role: .cancel) { } label: { Text(LocalizedStringKey("common.cancel")) }
                Button(role: .destructive) {
                    Task { await authManager.deleteAccount() }
                } label: { Text(LocalizedStringKey("profile.deleteAccount")) }
            } message: {
                Text(LocalizedStringKey("profile.deleteConfirm"))
            }
            .alert("Account Deletion Failed", isPresented: errorBinding) {
                Button("OK", role: .cancel) { authManager.deleteAccountError = nil }
            } message: {
                Text(authManager.deleteAccountError ?? "")
            }
    }
}

extension View {
    func accountDeletionAlerts(isPresented: Binding<Bool>, authManager: AuthenticationManager) -> some View {
        modifier(AccountDeletionAlertsModifier(isPresented: isPresented, authManager: authManager))
    }
}

// Extracted settings sections to reuse existing SettingsView components
struct SettingsSectionsView: View {
    @StateObject private var notificationManager = NotificationManager.shared
    @AppStorage("notificationsEnabled") private var notificationsEnabled = false
    @AppStorage("quietStartHour") private var quietStartHour: Int = 23
    @AppStorage("quietEndHour") private var quietEndHour: Int = 7
    @AppStorage("appTheme") private var appThemeRaw: String = AppTheme.system.rawValue
    @AppStorage("analyticsEnabled") private var analyticsEnabled = false
    @AppStorage("newsletterOptIn") private var newsletterOptIn = false
    @Environment(\.openURL) private var openURL
    @EnvironmentObject var authManager: AuthenticationManager
    @EnvironmentObject var viewModel: ArticleViewModel
    @State private var showingPrivacyPolicy = false

    private var themeBinding: Binding<AppTheme> {
        Binding(
            get: { AppTheme(rawValue: appThemeRaw) ?? .system },
            set: { newValue in
                appThemeRaw = newValue.rawValue
            }
        )
    }
    
    var body: some View {
        // Notifications
        Section {
            Toggle(isOn: $notificationsEnabled) {
                HStack(spacing: 12) {
                    Image(systemName: "bell.fill")
                        .foregroundStyle(.blue)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(LocalizedStringKey("settings.notifications.title"))
                            .fontWeight(.medium)
                        Text(LocalizedStringKey("settings.notifications.subtitle"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onChange(of: notificationsEnabled) { _, newValue in
                if newValue {
                    notificationManager.requestPermission { granted in
                        if !granted {
                            notificationsEnabled = false
                        }
                    }
                    HapticFeedback.light()
                } else {
                    notificationManager.cancelAllNotifications()
                }
            }
            
            if notificationsEnabled {
                NavigationLink {
                    NotificationPreferencesView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "slider.horizontal.3")
                            .foregroundStyle(.blue)
                            .frame(width: 28)
                        Text(LocalizedStringKey("settings.notifications.prefs.title"))
                    }
                }
            }
        } header: {
            Text(LocalizedStringKey("settings.notifications.section"))
        }
        
        // Appearance
        Section {
            NavigationLink {
                PersonalizationSettingsView()
                    .environmentObject(authManager)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(.indigo)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Personalization")
                            .fontWeight(.medium)
                        Text("Configure your For You feed")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                    Label {
                    Text(LocalizedStringKey("settings.appearance.theme"))
                        .fontWeight(.medium)
                } icon: {
                    Image(systemName: "circle.lefthalf.filled")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.tint)
                }

                ThemeSelectionCardsView(selection: themeBinding)
            }
            .padding(.vertical, 6)
            .onChange(of: appThemeRaw) { _, _ in
                HapticFeedback.light()
            }
        } header: {
            Text(LocalizedStringKey("settings.appearance.section"))
        }
        
        // Newsletter
        Section {
            Toggle(isOn: $newsletterOptIn) {
                HStack(spacing: 12) {
                    Image(systemName: "envelope.fill")
                        .foregroundStyle(.orange)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(LocalizedStringKey("settings.newsletter.title"))
                            .fontWeight(.medium)
                        Text(LocalizedStringKey("settings.newsletter.subtitle"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onChange(of: newsletterOptIn) { _, _ in
                HapticFeedback.light()
            }
        } header: {
            Text(LocalizedStringKey("settings.newsletter.section"))
        }
        
        // Privacy
        Section {
            Button {
                showingPrivacyPolicy = true
            } label: {
                Label(LocalizedStringKey("settings.privacy.policy"), systemImage: "lock.fill")
            }
            .foregroundStyle(.primary)
            
            Toggle(isOn: $analyticsEnabled) {
                HStack(spacing: 12) {
                    Image(systemName: "chart.bar.fill")
                        .foregroundStyle(.blue)
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(LocalizedStringKey("settings.privacy.analytics.title"))
                            .fontWeight(.medium)
                        Text(LocalizedStringKey("settings.privacy.analytics.subtitle"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .onChange(of: analyticsEnabled) { _, _ in
                HapticFeedback.light()
            }

            BlockedUsersRow()
        } header: {
            Text(LocalizedStringKey("settings.privacy.section"))
        }
        
        // Offline & Storage
        OfflineControlsSection()
        
        // About
        Section {
            HStack {
                Text(LocalizedStringKey("settings.about.version"))
                Spacer()
                Text("1.0.0")
                    .foregroundStyle(.secondary)
            }
            
            Button {
                if let url = URL(string: "https://etherworld.co") {
                    openURL(url)
                }
            } label: {
                HStack {
                    Label(LocalizedStringKey("settings.about.visit"), systemImage: "globe")
                    Spacer()
                    Text("(Opens in Safari)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(.primary)
        } header: {
            Text(LocalizedStringKey("settings.about.section"))
        }
        
        .sheet(isPresented: $showingPrivacyPolicy) {
            PrivacyPolicyView()
        }
    }
}

#Preview {
    ProfileSettingsView()
        .environmentObject(AuthenticationManager())
        .environmentObject(ArticleViewModel())
}
