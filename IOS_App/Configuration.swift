import Foundation

enum Configuration {
    enum Error: Swift.Error {
        case missingKey, invalidValue
    }

    nonisolated static func value<T>(for key: String) throws -> T where T: LosslessStringConvertible {
        guard let object = Bundle.main.object(forInfoDictionaryKey: key) else {
            throw Error.missingKey
        }

        // If the value comes from build settings (e.g. "$(FOO)"), Xcode will substitute it.
        // When not substituted, we must treat it as invalid so callers can safely fall back.
        if let string = object as? String {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                throw Error.invalidValue
            }
            if trimmed.contains("$(") {
                throw Error.invalidValue
            }
            guard let value = T(trimmed) else {
                throw Error.invalidValue
            }
            return value
        }

        if let value = object as? T {
            return value
        }

        throw Error.invalidValue
    }
    nonisolated static func sanitizeURL(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            .replacingOccurrences(of: "\\/", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func urlValue(for key: String) -> String? {
        guard let raw: String = try? value(for: key) else {
            return nil
        }
        let cleaned = sanitizeURL(raw)
        return cleaned.isEmpty ? nil : cleaned
    }
}

extension Configuration {
    nonisolated static var ghostAPIKey: String {
        return (try? value(for: "GhostAPIKey")) ?? "5b9aefe2ea7623b8fd81c52dec"
    }

    nonisolated static var ghostBaseURL: String {
        return urlValue(for: "GhostBaseURL") ?? "https://etherworld.co"
    }

    nonisolated static var supabaseURL: String {
        // Intentionally no in-code default. Provide via Info.plist/build settings.
        return urlValue(for: "SupabaseURL") ?? ""
    }

    nonisolated static var supabaseAnonKey: String {
        // Intentionally no in-code default. Provide via Info.plist/build settings.
        return (try? value(for: "SupabaseAnonKey")) ?? ""
    }
}
