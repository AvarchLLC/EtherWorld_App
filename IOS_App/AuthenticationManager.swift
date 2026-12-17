import Foundation
import SwiftUI
import Combine
import AuthenticationServices
import CryptoKit
import FirebaseAuth

@MainActor
final class AuthenticationManager: ObservableObject {
    @Published private(set) var isAuthenticated: Bool = false
    @Published private(set) var currentUser: User?
    @Published var isLoading: Bool = false
    @Published var errorMessage: String?
    @Published var deleteAccountError: String?
    @Published var otpSent: Bool = false
    @Published private(set) var accountProfile: AccountProfile?
    @Published private(set) var isBackendAccountAvailable: Bool = false
    @Published private(set) var isLoadingAccountProfile: Bool = false
    @Published private(set) var isUpdatingAccountProfile: Bool = false
    @Published var accountProfileError: String?
    
    private let tokenKey = "authToken"
    private let userKey = "currentUser"
    
    // For Apple Sign-In nonce
    private var currentNonce: String?
    
    // Retain active OAuthProvider to prevent premature ARC deallocation during async flows
    private var activeOAuthProvider: OAuthProvider?
    
    struct User: Codable {
        let id: String
        let email: String
        let name: String?
        let authProvider: AuthProvider
    }
    
    enum AuthProvider: String, Codable {
        case email
        case apple
        case google
    }
    
    init() {
        checkAuthStatus()
        // Firebase listener will be set up after Firebase.configure() is called
    }
    
    #if canImport(FirebaseAuth)
    private var authStateListener: AuthStateDidChangeListenerHandle?
    
    func setupFirebaseAuthListener() {
        // Only set up listener if not already configured
        guard authStateListener == nil else { return }
        
        // Check if Firebase is configured before accessing Auth
        guard FirebaseAuth.Auth.auth().app != nil else {
            print("⚠️ Firebase not yet configured, skipping Auth listener setup")
            return
        }
        
        authStateListener = FirebaseAuth.Auth.auth().addStateDidChangeListener { [weak self] _, firebaseUser in
            Task { @MainActor [weak self] in
                if let firebaseUser = firebaseUser {
                    self?.handleFirebaseUser(firebaseUser)
                } else if self?.isAuthenticated == true {
                    // User signed out from Firebase
                    self?.logout()
                }
            }
        }
    }
    
    private func handleFirebaseUser(_ firebaseUser: FirebaseAuth.User) {
        let provider: AuthProvider = {
            if let providerData = firebaseUser.providerData.first {
                switch providerData.providerID {
                case "apple.com": return .apple
                case "google.com": return .google
                default: return .email
                }
            }
            return .email
        }()
        
        let user = User(
            id: firebaseUser.uid,
            email: firebaseUser.email ?? "",
            name: firebaseUser.displayName,
            authProvider: provider
        )
        
        firebaseUser.getIDToken { [weak self] token, error in
            guard let token = token, error == nil else { return }
            Task { @MainActor [weak self] in
                _ = KeychainHelper.shared.save(token, forKey: self?.tokenKey ?? "authToken")
                self?.saveUserData(user)
                self?.isAuthenticated = true
            }
        }
    }
    
    deinit {
        if let listener = authStateListener {
            FirebaseAuth.Auth.auth().removeStateDidChangeListener(listener)
        }
    }
    #endif
    
    func checkAuthStatus() {
        if let token = KeychainHelper.shared.get(forKey: tokenKey),
           !token.isEmpty {
            isAuthenticated = true
            loadUserData()
        } else {
            isAuthenticated = false
            currentUser = nil
        }
    }
    
    func sendOTP(email: String) async {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedEmail = trimmed.lowercased()
        guard !normalizedEmail.isEmpty else { return }

        isLoading = true
        errorMessage = nil
        otpSent = false
        defer { isLoading = false }

        // Log the request to Supabase for analytics/throttling (non-blocking)
        let extractedName = extractName(from: normalizedEmail)
        Task { await SupabaseService.shared.logEmail(email: normalizedEmail, name: extractedName) }

        do {
            _ = try await NetworkManager.shared.sendOTP(email: normalizedEmail)
            UserDefaults.standard.set(normalizedEmail, forKey: "emailForOTP")
            print("✅ OTP sent via backend to \(normalizedEmail)")
            otpSent = true
        } catch {
            if let networkError = error as? NetworkManager.NetworkError {
                switch networkError {
                case .notConfigured:
                    errorMessage = "Email login is temporarily unavailable. Please try Apple or Google sign-in."
                case .serverError(let message):
                    errorMessage = message
                default:
                    errorMessage = "Couldn't send code. Please try again."
                }
            } else if let urlError = error as? URLError {
                switch urlError.code {
                case .notConnectedToInternet:
                    errorMessage = "No internet connection. Please try again."
                case .appTransportSecurityRequiresSecureConnection:
                    errorMessage = "Login server requires a secure (HTTPS) connection."
                case .cannotFindHost, .cannotConnectToHost, .timedOut, .networkConnectionLost:
                    errorMessage = "Couldn't reach the login server. Please try again."
                default:
                    errorMessage = "Couldn't send code. Please try again."
                }
            } else {
                errorMessage = "Couldn't send code. Please try again."
            }
            print("❌ OTP send error: \(error)")
        }
    }
    
    func verifyOTP(email: String, code: String) async {
        let trimmed = email.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedEmail = trimmed.lowercased()
        guard !normalizedEmail.isEmpty, code.count == 6 else {
            errorMessage = "Please enter a valid 6-digit code"
            return
        }

        isLoading = true
        errorMessage = nil
        defer { isLoading = false }

        do {
            let authResponse = try await NetworkManager.shared.verifyOTP(email: normalizedEmail, code: code)

            let user = User(
                id: authResponse.user.id,
                email: authResponse.user.email,
                name: authResponse.user.name,
                authProvider: .email
            )

            _ = KeychainHelper.shared.save(authResponse.token, forKey: tokenKey)
            saveUserData(user)
            isAuthenticated = true
            currentUser = user
            UserDefaults.standard.removeObject(forKey: "emailForOTP")
            print("✅ Successfully signed in with OTP: \(normalizedEmail)")
            Task { await refreshBackendAccountProfile() }

            #if canImport(FirebaseAuth)
            if let firebaseToken = authResponse.firebaseToken {
                Task {
                    do {
                        _ = try await FirebaseAuth.Auth.auth().signIn(withCustomToken: firebaseToken)
                        print("✅ Firebase authenticated with custom token")
                    } catch {
                        print("⚠️ Firebase auth failed but user logged in: \(error)")
                    }
                }
            }
            #endif
        } catch {
            if let networkError = error as? NetworkManager.NetworkError {
                switch networkError {
                case .notConfigured:
                    errorMessage = "Email login is temporarily unavailable. Please try Apple or Google sign-in."
                case .serverError(let message):
                    errorMessage = message
                case .unauthorized:
                    errorMessage = "Invalid or expired verification code"
                default:
                    errorMessage = "Verification failed. Please try again."
                }
            } else if let urlError = error as? URLError {
                switch urlError.code {
                case .notConnectedToInternet:
                    errorMessage = "No internet connection. Please try again."
                case .appTransportSecurityRequiresSecureConnection:
                    errorMessage = "Login server requires a secure (HTTPS) connection."
                case .cannotFindHost, .cannotConnectToHost, .timedOut, .networkConnectionLost:
                    errorMessage = "Couldn't reach the login server. Please try again."
                default:
                    errorMessage = "Verification failed. Please try again."
                }
            } else {
                errorMessage = "Verification failed. Please try again."
            }
            print("❌ OTP verification error: \(error)")
        }
    }
    

    
    func signInWithApple(authorization: ASAuthorization) {
        guard let appleIDCredential = authorization.credential as? ASAuthorizationAppleIDCredential else {
            errorMessage = "Failed to get Apple ID credentials"
            return
        }
        
        #if canImport(FirebaseAuth)
        // Firebase Auth: Sign in with Apple
        guard let idTokenData = appleIDCredential.identityToken,
              let idTokenString = String(data: idTokenData, encoding: .utf8) else {
            errorMessage = "Failed to get Apple ID token"
            return
        }
        
        // Use the stored nonce from the request
        guard let nonce = currentNonce else {
            errorMessage = "Invalid nonce state. Please try again."
            return
        }
        
        // Firebase 12+: use the dedicated Apple helper for OIDC credential
        let credential = OAuthProvider.appleCredential(
            withIDToken: idTokenString,
            rawNonce: nonce,
            fullName: appleIDCredential.fullName
        )
        
        Task {
            isLoading = true
            defer { isLoading = false }
            
            do {
                let result = try await FirebaseAuth.Auth.auth().signIn(with: credential)
                print("✅ Apple Sign-In successful via Firebase: \(result.user.email ?? "no email")")
                
                // Log email and name to Supabase
                let email = result.user.email ?? ""
                let name = appleIDCredential.fullName?.givenName ?? appleIDCredential.fullName?.familyName ?? nil
                if !email.isEmpty {
                    Task {
                        await SupabaseService.shared.logEmail(email: email, name: name)
                        print("✅ Logged Apple sign-in email to Supabase: \(email)")
                    }
                }
                
                // Firebase listener will handle the rest
            } catch {
                await MainActor.run {
                    errorMessage = "Apple Sign-In failed: \(error.localizedDescription)"
                }
                print("❌ Firebase Apple Sign-In error: \(error)")
            }
        }
        #else
        errorMessage = "Apple Sign-In requires FirebaseAuth. Please ensure Firebase is configured."
        return
        #endif
    }
    
    func signInWithGoogle() async {
        await MainActor.run {
            isLoading = true
            errorMessage = nil
        }

        do {
            let provider = OAuthProvider(providerID: "google.com")
            provider.scopes = ["email", "profile"]
            
            // Retain the provider instance
            self.activeOAuthProvider = provider

            // Bridge the callback-based API to async/await
            let credential = try await withCheckedThrowingContinuation { continuation in
                provider.getCredentialWith(nil) { [weak self] credential, error in
                    self?.activeOAuthProvider = nil // Release the provider
                    if let credential {
                        continuation.resume(returning: credential)
                    } else {
                        let nsError = error ?? NSError(
                            domain: "GoogleSignIn",
                            code: -1,
                            userInfo: [NSLocalizedDescriptionKey: "Unable to create Google credential"]
                        )
                        continuation.resume(throwing: nsError)
                    }
                }
            }

            let authResult = try await FirebaseAuth.Auth.auth().signIn(with: credential)

            await MainActor.run {
                isLoading = false
            }
            print("✅ Google Sign-In successful via Firebase: \(authResult.user.email ?? "no email")")
            
            // Log email to Supabase
            let email = authResult.user.email ?? ""
            let name = authResult.user.displayName
            if !email.isEmpty {
                Task {
                    await SupabaseService.shared.logEmail(email: email, name: name)
                    print("✅ Logged Google sign-in email to Supabase: \(email)")
                }
            }
            
            // Firebase listener will handle the rest

        } catch let error as NSError {
            await MainActor.run {
                if let code = AuthErrorCode(rawValue: error.code) {
                    switch code {
                    case .operationNotAllowed:
                        errorMessage = "Google Sign-In is disabled in Firebase Console. Enable Google provider and try again."
                    case .webContextCancelled, .webSignInUserInteractionFailure:
                        errorMessage = "Sign-in was cancelled"
                    default:
                        errorMessage = "Google Sign-In failed: \(error.localizedDescription)"
                    }
                } else {
                    errorMessage = "Google Sign-In failed: \(error.localizedDescription)"
                }
                isLoading = false
            }
            print("❌ Firebase Google Sign-In error: \(error)")
        }
    }
    
    func logout() {
        #if canImport(FirebaseAuth)
        AnalyticsManager.shared.log(.logout)
        do {
            try FirebaseAuth.Auth.auth().signOut()
            print("✅ Firebase sign-out successful")
        } catch {
            print("❌ Firebase sign-out error: \(error)")
        }
        #endif
        
        _ = KeychainHelper.shared.delete(forKey: tokenKey)
        UserDefaults.standard.removeObject(forKey: userKey)
        isAuthenticated = false
        currentUser = nil
        accountProfile = nil
        isBackendAccountAvailable = false
        accountProfileError = nil
    }

    var isBackendSessionUser: Bool {
        #if canImport(FirebaseAuth)
        let hasFirebaseUser = FirebaseAuth.Auth.auth().currentUser != nil
        #else
        let hasFirebaseUser = false
        #endif
        return (currentUser?.authProvider == .email) || !hasFirebaseUser
    }

    func authTokenForBackend() async -> String? {
        let storedToken = KeychainHelper.shared.get(forKey: tokenKey)
        let hasStoredToken = storedToken.map { !$0.isEmpty } ?? false

        #if canImport(FirebaseAuth)
        if let firebaseUser = FirebaseAuth.Auth.auth().currentUser {
            if currentUser?.authProvider == .email, let storedToken, !storedToken.isEmpty {
                return storedToken
            }
            if let idToken = try? await firebaseUser.getIDToken(), !idToken.isEmpty {
                return idToken
            }
        }
        #endif

        return hasStoredToken ? storedToken : nil
    }

    func refreshBackendAccountProfile() async {
        guard isAuthenticated, isBackendSessionUser else {
            isBackendAccountAvailable = false
            accountProfile = nil
            accountProfileError = nil
            return
        }
        guard let token = await authTokenForBackend() else { return }

        isLoadingAccountProfile = true
        accountProfileError = nil
        defer { isLoadingAccountProfile = false }

        do {
            let profile = try await NetworkManager.shared.fetchAccountProfile(token: token)
            accountProfile = profile
            isBackendAccountAvailable = true
            applyAccountProfileLocally(profile)
        } catch is AccountEndpointError {
            isBackendAccountAvailable = false
            accountProfile = nil
            accountProfileError = nil
        } catch is DecodingError {
            isBackendAccountAvailable = false
            accountProfile = nil
            accountProfileError = nil
        } catch {
            if isBackendAccountAvailable {
                accountProfileError = friendlyAccountError(error, fallback: "Could not load account profile.")
            }
        }
    }

    @discardableResult
    func updateAccountName(_ newName: String) async -> Bool {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            accountProfileError = "Name cannot be empty."
            return false
        }
        guard isAuthenticated, isBackendSessionUser, isBackendAccountAvailable else { return false }
        guard let token = await authTokenForBackend() else {
            accountProfileError = "Session expired. Please sign in again."
            return false
        }

        isUpdatingAccountProfile = true
        accountProfileError = nil
        defer { isUpdatingAccountProfile = false }

        do {
            var updated = try await NetworkManager.shared.updateAccountProfile(token: token, name: trimmed, newsletter: nil)
            if updated.name == nil { updated.name = trimmed }
            if updated.newsletter == nil { updated.newsletter = accountProfile?.newsletter }
            accountProfile = updated
            applyAccountProfileLocally(updated)
            return true
        } catch is AccountEndpointError {
            isBackendAccountAvailable = false
            accountProfileError = nil
            return false
        } catch is DecodingError {
            isBackendAccountAvailable = false
            accountProfileError = nil
            return false
        } catch {
            accountProfileError = friendlyAccountError(error, fallback: "Could not update name.")
            return false
        }
    }

    @discardableResult
    func updateAccountNewsletter(_ subscribed: Bool) async -> Bool {
        guard isAuthenticated, isBackendSessionUser, isBackendAccountAvailable else { return false }
        guard let token = await authTokenForBackend() else {
            accountProfileError = "Session expired. Please sign in again."
            return false
        }

        let previousNewsletter = accountProfile?.newsletter
        accountProfile?.newsletter = subscribed
        isUpdatingAccountProfile = true
        accountProfileError = nil
        defer { isUpdatingAccountProfile = false }

        do {
            var updated = try await NetworkManager.shared.updateAccountProfile(token: token, name: nil, newsletter: subscribed)
            if updated.newsletter == nil { updated.newsletter = subscribed }
            if updated.name == nil { updated.name = accountProfile?.name }
            accountProfile = updated
            applyAccountProfileLocally(updated)
            return true
        } catch is AccountEndpointError {
            accountProfile?.newsletter = previousNewsletter
            isBackendAccountAvailable = false
            accountProfileError = nil
            return false
        } catch is DecodingError {
            accountProfile?.newsletter = previousNewsletter
            isBackendAccountAvailable = false
            accountProfileError = nil
            return false
        } catch {
            accountProfile?.newsletter = previousNewsletter
            accountProfileError = friendlyAccountError(error, fallback: "Could not update newsletter preference.")
            return false
        }
    }

    private func applyAccountProfileLocally(_ profile: AccountProfile) {
        if let newsletter = profile.newsletter {
            UserDefaults.standard.set(newsletter, forKey: "newsletterOptIn")
        }
        if let current = currentUser {
            let updatedUser = User(
                id: profile.id ?? current.id,
                email: profile.email ?? current.email,
                name: profile.name ?? current.name,
                authProvider: current.authProvider
            )
            saveUserData(updatedUser)
        }
    }

    private func friendlyAccountError(_ error: Error, fallback: String) -> String {
        if let networkError = error as? NetworkManager.NetworkError {
            switch networkError {
            case .serverError(let msg): return msg
            case .unauthorized: return "Your session has expired. Please sign in again."
            default: return fallback
            }
        }
        return fallback
    }

    @discardableResult
    func deleteAccount() async -> Bool {
        let storedToken = KeychainHelper.shared.get(forKey: tokenKey)
        let hasStoredToken = storedToken.map { !$0.isEmpty } ?? false

        #if canImport(FirebaseAuth)
        let firebaseUser = FirebaseAuth.Auth.auth().currentUser
        #else
        let firebaseUser: AnyObject? = nil
        #endif

        guard hasStoredToken || firebaseUser != nil else {
            deleteAccountError = "No active session found. Please sign in again."
            return false
        }

        isLoading = true
        deleteAccountError = nil
        defer { isLoading = false }

        // Email OTP accounts authenticate against the backend session API;
        // Apple/Google accounts authenticate via Firebase and only hold a Firebase ID token.
        let isBackendSessionUser = (currentUser?.authProvider == .email) || (firebaseUser == nil && hasStoredToken)

        if isBackendSessionUser, let token = storedToken, !token.isEmpty {
            do {
                try await NetworkManager.shared.deleteAccount(token: token)
            } catch {
                if let networkError = error as? NetworkManager.NetworkError {
                    switch networkError {
                    case .serverError(let message):
                        deleteAccountError = message
                    case .unauthorized:
                        deleteAccountError = "Your session has expired. Please sign in again before deleting your account."
                    default:
                        deleteAccountError = "Could not delete your account. Please try again."
                    }
                } else {
                    deleteAccountError = "Could not delete your account: \(error.localizedDescription)"
                }
                print("❌ Backend account deletion error: \(error)")
                return false
            }
        }

        #if canImport(FirebaseAuth)
        if let firebaseUser {
            if !isBackendSessionUser {
                if let idToken = await authTokenForBackend() {
                    _ = try? await NetworkManager.shared.deleteAccount(token: idToken)
                }
            }

            do {
                try await firebaseUser.delete()
                print("✅ Account deleted successfully from Firebase")
            } catch {
                print("⚠️ Firebase user deletion failed: \(error)")
            }
        }
        #endif

        clearLocalAccountData()
        logout()
        NotificationCenter.default.post(name: .etherworldAccountDeleted, object: nil)
        return true
    }

    private func clearLocalAccountData() {
        if let bundleId = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: bundleId)
        }
        _ = KeychainHelper.shared.delete(forKey: tokenKey)
        UserDefaults.standard.removeObject(forKey: userKey)

        URLCache.shared.removeAllCachedResponses()
        if let cacheURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: cacheURL.appendingPathComponent("articles-cache.json"))
        }
        if let docsURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
            try? FileManager.default.removeItem(at: docsURL.appendingPathComponent("saved-articles.json"))
        }
    }
    
    private func loadUserData() {
        guard let data = UserDefaults.standard.data(forKey: userKey),
              let user = try? JSONDecoder().decode(User.self, from: data) else {
            return
        }
        currentUser = user
    }
    
    private func saveUserData(_ user: User) {
        guard let data = try? JSONEncoder().encode(user) else { return }
        UserDefaults.standard.set(data, forKey: userKey)
        currentUser = user
    }
    
    private func extractName(from email: String) -> String? {
        let name = email.components(separatedBy: "@").first?
            .replacingOccurrences(of: ".", with: " ")
            .capitalized
        return name
    }
    
    // MARK: - Apple Sign-In Helpers
    
    /// Generates a cryptographically secure random nonce for Apple Sign-In
    func generateNonce() -> String {
        let nonce = randomNonceString()
        currentNonce = nonce
        return sha256(nonce)
    }
    
    private func randomNonceString(length: Int = 32) -> String {
        precondition(length > 0)
        var randomBytes = [UInt8](repeating: 0, count: length)
        let errorCode = SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes)
        if errorCode != errSecSuccess {
            fatalError("Unable to generate nonce. SecRandomCopyBytes failed with OSStatus \(errorCode)")
        }
        
        let charset: [Character] = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVXYZabcdefghijklmnopqrstuvwxyz-._")
        let nonce = randomBytes.map { byte in
            charset[Int(byte) % charset.count]
        }
        return String(nonce)
    }
    
    private func sha256(_ input: String) -> String {
        let inputData = Data(input.utf8)
        let hashedData = SHA256.hash(data: inputData)
        let hashString = hashedData.compactMap {
            String(format: "%02x", $0)
        }.joined()
        return hashString
    }

    func logNewsletterPreference(email: String, name: String?, subscribed: Bool, authMethod: String) {
        Task {
            await SupabaseService.shared.logNewsletterPreference(
                email: email,
                name: name,
                subscribed: subscribed,
                authMethod: authMethod
            )
        }
    }
}

extension Notification.Name {
    static let etherworldAccountDeleted = Notification.Name("etherworld.accountDeleted")
}
