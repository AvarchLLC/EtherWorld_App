import SwiftUI
import UserNotifications

struct SettingsView: View {
    @StateObject private var notificationManager = NotificationManager.shared
    @EnvironmentObject var authManager: AuthenticationManager
    @AppStorage("notificationsEnabled") private var notificationsEnabled = false
    @AppStorage("quietStartHour") private var quietStartHour: Int = 23
    @AppStorage("quietEndHour") private var quietEndHour: Int = 7
    @AppStorage("appTheme") private var appThemeRaw: String = AppTheme.system.rawValue
    @AppStorage("analyticsEnabled") private var analyticsEnabled = false
    @AppStorage("newsletterOptIn") private var newsletterOptIn = false
    @AppStorage("preferredTopicsJSON") private var preferredTopicsJSON: String = "[]"
    @AppStorage("feedMode") private var feedModeRaw: String = FeedMode.personalized.rawValue
    @State private var showingPrivacyPolicy = false
    @State private var showingLogoutConfirmation = false
    @State private var showingDeleteConfirmation = false
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    private var themeBinding: Binding<AppTheme> {
        Binding(
            get: { AppTheme(rawValue: appThemeRaw) ?? .system },
            set: { newValue in
                appThemeRaw = newValue.rawValue
                syncPreferences()
            }
        )
    }

    private func syncPreferences() {
        guard let userId = authManager.currentUser?.id else { return }
        let preferredTopics = PersonalizationSettingsView.decodeTopics(from: preferredTopicsJSON)
        let prefs = SupabaseService.UserPreferences(
            userId: userId,
            notificationsEnabled: notificationsEnabled,
            appTheme: appThemeRaw,
            analyticsEnabled: analyticsEnabled,
            newsletterOptIn: newsletterOptIn,
            appLanguage: "en",
            preferredTopics: preferredTopics,
            feedMode: feedModeRaw,
            lastUpdated: Date()
        )
        Task {
            await SupabaseService.shared.syncUserPreferences(prefs)
        }
    }
    
    var body: some View {
        NavigationStack {
            List {
                // Notifications Section
                Section {
                    Toggle(isOn: $notificationsEnabled) {
                        HStack(spacing: 12) {
                            Image(systemName: "bell.fill")
                                .foregroundStyle(.blue)
                                .frame(width: 28)
                                .font(.system(size: 16))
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
                                syncPreferences()
                            }
                            HapticFeedback.light()
                        } else {
                            notificationManager.cancelAllNotifications()
                            syncPreferences()
                        }
                    }

                    NavigationLink {
                        NotificationPreferencesView()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "slider.horizontal.3")
                                .foregroundStyle(.blue)
                                .frame(width: 28)
                                .font(.system(size: 16))
                            VStack(alignment: .leading, spacing: 4) {
                                Text(LocalizedStringKey("settings.notifications.prefs.title"))
                                    .fontWeight(.medium)
                                Text(LocalizedStringKey("settings.notifications.prefs.subtitle"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                    .disabled(!notificationsEnabled)
                } header: {
                    Text(LocalizedStringKey("settings.notifications.section"))
                }
                
                // Appearance Section
                Section {
                    NavigationLink {
                        PersonalizationSettingsView()
                            .environmentObject(authManager)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(.indigo)
                                .frame(width: 28)
                                .font(.system(size: 16))
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Personalization")
                                    .fontWeight(.medium)
                                Text("Configure your For You feed")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)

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
                
                // Privacy & Data Section
                Section {
                    Button {
                        showingPrivacyPolicy = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "lock.fill")
                                .foregroundStyle(.green)
                                .frame(width: 28)
                                .font(.system(size: 16))
                            Text(LocalizedStringKey("settings.privacy.policy"))
                                .fontWeight(.medium)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                    
                    Toggle(isOn: $analyticsEnabled) {
                        HStack(spacing: 12) {
                            Image(systemName: "chart.bar.fill")
                                .foregroundStyle(.blue)
                                .frame(width: 28)
                                .font(.system(size: 16))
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
                        syncPreferences()
                        AnalyticsManager.shared.setEnabled(analyticsEnabled)
                    }

                    BlockedUsersRow()
                } header: {
                    Text(LocalizedStringKey("settings.privacy.section"))
                }

                // Newsletter Section
                Section {
                    Toggle(isOn: $newsletterOptIn) {
                        HStack(spacing: 12) {
                            Image(systemName: "envelope.fill")
                                .foregroundStyle(.orange)
                                .frame(width: 28)
                                .font(.system(size: 16))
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
                        syncPreferences()
                    }
                } header: {
                    Text(LocalizedStringKey("settings.newsletter.section"))
                }
                
                // About Section
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(.gray)
                            .frame(width: 28)
                            .font(.system(size: 16))
                        Text(LocalizedStringKey("settings.about.version"))
                            .fontWeight(.medium)
                        Spacer()
                        Text("1.0.0")
                            .foregroundStyle(.secondary)
                    }
                    
                    Button {
                        if let url = URL(string: "https://etherworld.co") {
                            openURL(url)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "globe")
                                .foregroundStyle(.blue)
                                .frame(width: 28)
                                .font(.system(size: 16))
                            Text(LocalizedStringKey("settings.about.visit"))
                                .fontWeight(.medium)
                            Text("(Opens in Safari)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                    
                    Button {
                        if let url = URL(string: "https://twitter.com/AayushS20298601") {
                            openURL(url)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "at")
                                .foregroundStyle(.blue)
                                .frame(width: 28)
                                .font(.system(size: 16))
                            Text(LocalizedStringKey("settings.about.twitter"))
                                .fontWeight(.medium)
                            Text("(Opens in Safari)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(.primary)
                } header: {
                    Text(LocalizedStringKey("settings.about.section"))
                }
                
                // Account Section
                if authManager.isAuthenticated {
                    Section {
                        if let user = authManager.currentUser {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(LocalizedStringKey("settings.account.signedInAs"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(user.email)
                                    .font(.subheadline)
                                    .fontWeight(.medium)
                            }
                            .padding(.vertical, 4)
                        }
                        
                        Button(role: .destructive) {
                            showingLogoutConfirmation = true
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "rectangle.portrait.and.arrow.right")
                                    .foregroundStyle(.red)
                                    .frame(width: 28)
                                    .font(.system(size: 16))
                                Text(LocalizedStringKey("settings.account.signOut"))
                                    .fontWeight(.medium)
                            }
                        }
                        .disabled(authManager.isLoading)

                        DeleteAccountRow(showingConfirmation: $showingDeleteConfirmation)
                    } header: {
                        Text(LocalizedStringKey("settings.account.section"))
                    } footer: {
                        Text(LocalizedStringKey("profile.deleteWarning"))
                    }
                }
                
                // Offline & Cache Section
                OfflineControlsSection()

                // Developer Section (Debug Tools)
                Section {
                    Button {
                        Task { await BackgroundRefreshManager.performRefresh() }
                    } label: {
                        HStack {
                            Image(systemName: "bolt.fill")
                                .foregroundStyle(.orange)
                                .frame(width: 28)
                            Text(LocalizedStringKey("settings.developer.trigger"))
                        }
                    }
                    .disabled(!notificationManager.isAuthorized)
                    .accessibilityLabel("Trigger background refresh")
                    .accessibilityHint("Manually triggers the background refresh to check for new articles and send a test notification")
                } header: {
                    Text(LocalizedStringKey("settings.developer.section"))
                } footer: {
                    Text(LocalizedStringKey("settings.developer.footer"))
                }
            }
            .navigationTitle(Text(LocalizedStringKey("settings.title")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .foregroundStyle(.primary)
                    }
                }
            }
            .sheet(isPresented: $showingPrivacyPolicy) {
                PrivacyPolicyView()
            }
            .alert(LocalizedStringKey("settings.account.signOut"), isPresented: $showingLogoutConfirmation) {
                Button(role: .cancel) { } label: { Text(LocalizedStringKey("common.cancel")) }
                Button(role: .destructive) {
                    authManager.logout()
                } label: { Text(LocalizedStringKey("common.signOut")) }
            } message: {
                Text(LocalizedStringKey("profile.signOutConfirm"))
            }
            .accountDeletionAlerts(isPresented: $showingDeleteConfirmation, authManager: authManager)
        }
    }
    
    private func clearCache() {
        URLCache.shared.removeAllCachedResponses()
        // Clear JSON article cache
        let cacheURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!.appendingPathComponent("articles-cache.json")
        try? FileManager.default.removeItem(at: cacheURL)
        // Clear image cache
        ImageCache.shared.clear()
        let imagesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!.appendingPathComponent("images")
        try? FileManager.default.removeItem(at: imagesDir)
    }
}

#Preview {
    SettingsView()
        .environmentObject(AuthenticationManager())
}
