import Foundation

enum ProviderID: String, CaseIterable, Sendable {
    case claude = "Claude"
    case codex = "Codex"
    case gemini = "Gemini"
    case zai = "Z.AI"
    case cerebras = "Cerebras"
    case kimi = "Kimi"
    case minimax = "Minimax"
    case qwenCloud = "QwenCloud"
    case cursor = "Cursor"
    case openCodeGo = "OpenCode Go"
    case commandCode = "Command Code"
    case melious = "Melious"
}

struct ProviderClientID: Hashable, Sendable {
    let provider: ProviderID
    let accountID: String?

    init(provider: ProviderID, accountID: String? = nil) {
        self.provider = provider
        self.accountID = accountID
    }
}

enum ProviderErrorState: Error, Sendable, Equatable {
    case authNeeded
    case tokenExpired
    case rateLimited(String, retryAfter: TimeInterval?)
    case endpointError(String)
    case parseError(String)
    case networkError(String)

    var badgeText: String {
        switch self {
        case .authNeeded: return "Auth needed"
        case .tokenExpired: return "Token expired"
        case .rateLimited: return "Rate limited"
        case .endpointError(let message):
            let lowered = message.lowercased()
            if lowered.contains("401") || lowered.contains("403") || lowered.contains("rejected") || lowered.contains("invalid") {
                return "Auth needed"
            }
            return "API error"
        case .parseError: return "Parse error"
        case .networkError: return "Network error"
        }
    }

    var detailText: String? {
        switch self {
        case .authNeeded:
            return "Add credentials to fetch usage"
        case .tokenExpired:
            return "Token expired, refresh provider authentication"
        case .rateLimited(let message, _):
            return message
        case .endpointError(let message):
            return message
        case .parseError(let message):
            return message
        case .networkError(let message):
            return message
        }
    }

    var isRateLimited: Bool {
        if case .rateLimited = self {
            return true
        }
        return false
    }

    var retryAfter: TimeInterval? {
        if case .rateLimited(_, let retryAfter) = self {
            return retryAfter
        }
        return nil
    }
}

struct UsageWindow: Sendable, Equatable {
    let usedPercent: Double
    let resetAt: Date?
    let windowSeconds: Int?

    var remainingPercent: Double {
        max(0, min(100, 100 - self.usedPercent))
    }
}

struct ModelUsageWindow: Sendable, Equatable {
    let modelId: String
    let window: UsageWindow
}

struct ProviderUsageResult: Sendable, Equatable, Identifiable {
    let provider: ProviderID
    let accountID: String?
    let primaryWindow: UsageWindow?
    let secondaryWindow: UsageWindow?
    let tertiaryWindow: UsageWindow?
    let modelWindows: [ModelUsageWindow]
    let accountLabel: String?
    let lastUpdated: Date
    let errorState: ProviderErrorState?
    let isStale: Bool

    init(
        provider: ProviderID,
        accountID: String? = nil,
        primaryWindow: UsageWindow? = nil,
        secondaryWindow: UsageWindow? = nil,
        tertiaryWindow: UsageWindow? = nil,
        modelWindows: [ModelUsageWindow] = [],
        accountLabel: String? = nil,
        lastUpdated: Date,
        errorState: ProviderErrorState? = nil,
        isStale: Bool = false
    ) {
        self.provider = provider
        self.accountID = accountID
        self.primaryWindow = primaryWindow
        self.secondaryWindow = secondaryWindow
        self.tertiaryWindow = tertiaryWindow
        self.modelWindows = modelWindows
        self.accountLabel = accountLabel
        self.lastUpdated = lastUpdated
        self.errorState = errorState
        self.isStale = isStale
    }

    var id: ProviderClientID {
        ProviderClientID(provider: self.provider, accountID: self.accountID)
    }

    /// Three-window coding plans use their tightest included allowance, excluding purchased credits.
    var menuRemainingPercent: Double? {
        guard self.provider == .openCodeGo || self.provider == .commandCode else {
            return self.primaryWindow?.remainingPercent
        }
        return [self.primaryWindow, self.secondaryWindow, self.tertiaryWindow]
            .compactMap { $0?.remainingPercent }.min()
    }
}

struct UsageSnapshot: Sendable, Equatable {
    var results: [ProviderUsageResult]
    var lastUpdated: Date?
    var isRefreshing: Bool

    static let empty = UsageSnapshot(results: [], lastUpdated: nil, isRefreshing: false)

    var minimumRemainingPercent: Double? {
        self.results.compactMap { $0.menuRemainingPercent }.min()
    }
}

/// Pure selection rules shared by the menu title and provider list.
enum ProviderSelection {
    static func activeProviders(providerEnabled: [ProviderID: Bool]) -> [ProviderID] {
        ProviderID.allCases.filter { providerEnabled[$0] ?? true }
    }

    static func minimumRemainingPercent(
        results: [ProviderUsageResult],
        providerEnabled: [ProviderID: Bool]
    ) -> Double? {
        let activeProviders = Set(self.activeProviders(providerEnabled: providerEnabled))
        return results
            .filter { activeProviders.contains($0.provider) }
            .compactMap { $0.menuRemainingPercent }
            .min()
    }

    static func minimumRemainingPercent(
        results: [ProviderUsageResult],
        activeClientIDs: Set<ProviderClientID>
    ) -> Double? {
        results
            .filter { activeClientIDs.contains($0.id) }
            .compactMap { $0.menuRemainingPercent }
            .min()
    }
}

enum RelativeTimeFormatter {
    private static let formatter: DateComponentsFormatter = {
        let f = DateComponentsFormatter()
        f.unitsStyle = .abbreviated
        f.allowedUnits = [.day, .hour, .minute]
        f.maximumUnitCount = 2
        return f
    }()

    static func resetText(_ date: Date?) -> String {
        guard let date else { return "Reset unknown" }
        if date <= Date() { return "Resets soon" }
        let value = self.formatter.string(from: Date(), to: date) ?? "soon"
        return "Resets in \(value)"
    }

    static func lastUpdatedText(_ date: Date?) -> String {
        guard let date else { return "Never" }
        let value = self.formatter.string(from: date, to: Date()) ?? "just now"
        return "\(value) ago"
    }
}
