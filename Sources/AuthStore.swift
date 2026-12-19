import Foundation
import LocalAuthentication
import Security

enum AuthStore {
    private static let defaults = UserDefaults.standard
    private static let zaiKeyName = "aiUsageMonitor.zaiApiKey"
    private static let claudeKeychainEnabledName = "aiUsageMonitor.claudeUseKeychain"
    private static let cerebrasKeyName = "aiUsageMonitor.cerebrasApiKey"
    private static let kimiKeyName = "aiUsageMonitor.kimiApiKey"
    private static let minimaxKeyName = "aiUsageMonitor.minimaxApiKey"
    private static let qwenCloudKeyName = "aiUsageMonitor.qwenCloudApiKey"

    private static let openCodeGoKeyName = "aiUsageMonitor.openCodeGoApiKey"
    private static let commandCodeKeyName = "aiUsageMonitor.commandCodeApiKey"

    /// Only the connection flag belongs in defaults. WebKit owns the Melious session.
    static var meliousConnected: Bool {
        get { self.defaults.bool(forKey: "aiUsageMonitor.meliousConnected") }
        set { self.defaults.set(newValue, forKey: "aiUsageMonitor.meliousConnected") }
    }

    static func loadCommandCodeAPIKey() -> String? {
        self.trimmedNonempty(self.defaults.string(forKey: self.commandCodeKeyName))
    }

    static func saveCommandCodeAPIKey(_ value: String) -> Bool {
        guard let trimmed = self.trimmedNonempty(value) else { return false }
        self.defaults.set(trimmed, forKey: self.commandCodeKeyName)
        return true
    }

    static func clearCommandCodeAPIKey() {
        self.defaults.removeObject(forKey: self.commandCodeKeyName)
    }

    static func loadOpenCodeGoAPIKey() -> String? {
        self.trimmedNonempty(self.defaults.string(forKey: self.openCodeGoKeyName))
    }

    static func saveOpenCodeGoAPIKey(_ value: String) -> Bool {
        guard let trimmed = self.trimmedNonempty(value) else { return false }
        self.defaults.set(trimmed, forKey: self.openCodeGoKeyName)
        return true
    }

    static func clearOpenCodeGoAPIKey() {
        self.defaults.removeObject(forKey: self.openCodeGoKeyName)
    }

    static func loadZAIAPIKey() -> String? {
        let value = self.defaults.string(forKey: self.zaiKeyName)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    static func saveZAIAPIKey(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaults.set(trimmed, forKey: self.zaiKeyName)
        return true
    }

    static func clearZAIAPIKey() {
        self.defaults.removeObject(forKey: self.zaiKeyName)
    }

    static func isClaudeKeychainEnabled() -> Bool {
        self.defaults.bool(forKey: self.claudeKeychainEnabledName)
    }

    static func setClaudeKeychainEnabled(_ enabled: Bool) {
        self.defaults.set(enabled, forKey: self.claudeKeychainEnabledName)
    }

    static func loadCerebrasAPIKey() -> String? {
        let value = self.defaults.string(forKey: self.cerebrasKeyName)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    static func saveCerebrasAPIKey(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaults.set(trimmed, forKey: self.cerebrasKeyName)
        return true
    }

    static func clearCerebrasAPIKey() {
        self.defaults.removeObject(forKey: self.cerebrasKeyName)
    }

    static func loadKimiAPIKey() -> String? {
        let value = self.defaults.string(forKey: self.kimiKeyName)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    static func saveKimiAPIKey(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaults.set(trimmed, forKey: self.kimiKeyName)
        return true
    }

    static func clearKimiAPIKey() {
        self.defaults.removeObject(forKey: self.kimiKeyName)
    }

    static func loadMinimaxAPIKey() -> String? {
        let value = self.defaults.string(forKey: self.minimaxKeyName)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    static func saveMinimaxAPIKey(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        self.defaults.set(trimmed, forKey: self.minimaxKeyName)
        return true
    }

    static func clearMinimaxAPIKey() {
        self.defaults.removeObject(forKey: self.minimaxKeyName)
    }

    static func loadQwenCloudAPIKey() -> String? {
        if let stored = self.trimmedNonempty(self.defaults.string(forKey: self.qwenCloudKeyName)) {
            return stored
        }

        let environment = ProcessInfo.processInfo.environment
        for name in ["QWEN_API_KEY", "BAILIAN_TOKEN_PLAN_API_KEY"] {
            if let value = self.trimmedNonempty(environment[name]), value.hasPrefix("sk-sp-") {
                return value
            }
        }

        let settingsURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".qwen")
            .appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: settingsURL) else { return nil }
        return self.qwenCloudTokenPlanAPIKey(fromSettings: data)
    }

    static func saveQwenCloudAPIKey(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("sk-sp-") else { return false }
        self.defaults.set(trimmed, forKey: self.qwenCloudKeyName)
        return true
    }

    static func clearQwenCloudAPIKey() {
        self.defaults.removeObject(forKey: self.qwenCloudKeyName)
    }

    static func qwenCloudTokenPlanAPIKey(fromSettings data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let environment = root["env"] as? [String: Any],
              let value = environment["BAILIAN_TOKEN_PLAN_API_KEY"] as? String,
              let trimmed = self.trimmedNonempty(value),
              trimmed.hasPrefix("sk-sp-")
        else {
            return nil
        }
        return trimmed
    }

    static func clearClaudeAuth() {
        self.setClaudeKeychainEnabled(false)
        self.deleteClaudeKeychainCredentials()

        let home = FileManager.default.homeDirectoryForCurrentUser
        let paths = [
            home.appendingPathComponent(".claude").appendingPathComponent(".credentials.json"),
            home.appendingPathComponent(".claude").appendingPathComponent("credentials.json"),
            home.appendingPathComponent(".config").appendingPathComponent("claude").appendingPathComponent("credentials.json"),
        ]
        for path in paths {
            self.removeFileIfPresent(path)
        }
    }

    static func clearCodexAuth() {
        self.removeFileIfPresent(LocalPaths.codexAuthPath())
    }

    static func clearGeminiAuth() {
        self.removeFileIfPresent(LocalPaths.geminiOAuthPath())
    }

    static func isProviderEnabled(_ provider: ProviderID) -> Bool {
        if self.defaults.object(forKey: self.providerEnabledKey(for: provider)) == nil {
            return true
        }
        return self.defaults.bool(forKey: self.providerEnabledKey(for: provider))
    }

    static func setProviderEnabled(_ provider: ProviderID, _ enabled: Bool) {
        self.defaults.set(enabled, forKey: self.providerEnabledKey(for: provider))
    }

    static func readClaudeTokenFromKeychainIfEnabled() -> String? {
        readClaudeKeychainCredentials(allowInteraction: false)?.accessToken
    }

    private static func deleteClaudeKeychainCredentials() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Claude Code-credentials",
        ]
        _ = SecItemDelete(query as CFDictionary)
    }

    private static func removeFileIfPresent(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private static func providerEnabledKey(for provider: ProviderID) -> String {
        "aiUsageMonitor.providerEnabled.\(provider.rawValue)"
    }

    private static func trimmedNonempty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, !trimmed.isEmpty else { return nil }
        return trimmed
    }

    static func readClaudeKeychainCredentials(allowInteraction: Bool) -> ClaudeKeychainCredentials? {
        guard self.isClaudeKeychainEnabled() else { return nil }

        let query = self.claudeKeychainQuery(allowInteraction: allowInteraction)

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess,
              let data = result as? Data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }

        if let nested = object["claudeAiOauth"] as? [String: Any] {
            let accessToken = nested["accessToken"] as? String
            let refreshToken = nested["refreshToken"] as? String
            let expiresAt = (nested["expiresAt"] as? Double).map { Date(timeIntervalSince1970: $0 / 1000.0) }
            let rateLimitTier = nested["rateLimitTier"] as? String
            if let token = accessToken, !token.isEmpty {
                return ClaudeKeychainCredentials(
                    accessToken: token,
                    refreshToken: refreshToken,
                    expiresAt: expiresAt,
                    rateLimitTier: rateLimitTier
                )
            }
        }
        if let token = object["accessToken"] as? String, !token.isEmpty {
            return ClaudeKeychainCredentials(accessToken: token, refreshToken: nil, expiresAt: nil, rateLimitTier: nil)
        }
        return nil
    }

    static func claudeKeychainQuery(allowInteraction: Bool) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "Claude Code-credentials",
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if !allowInteraction {
            let context = LAContext()
            context.interactionNotAllowed = true
            query[kSecUseAuthenticationContext as String] = context
        }
        return query
    }
}

struct ClaudeKeychainCredentials: Sendable, Equatable {
    let accessToken: String
    let refreshToken: String?
    let expiresAt: Date?
    let rateLimitTier: String?
}
