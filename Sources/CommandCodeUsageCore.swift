import Foundation

/// Pure interpretation of Command Code's official CLI billing contract (command-code 1.58.0).
/// Monthly remaining credits are not total spend, and purchased/free credits are not plan quota.
enum CommandCodeUsageCore {
    static func decodeOrganizationID(_ data: Data) throws -> String? {
        let account: AccountResponse = try self.decode(data)
        if let org = account.org {
            guard let id = self.nonempty(org.id) else { throw self.invalidResponse }
            return id
        }
        guard let user = account.user,
              self.nonempty(user.id) != nil || self.nonempty(user.userName) != nil
        else { throw self.invalidResponse }
        return nil
    }

    static func decodeUsage(credits data: Data, subscription: Data, now: Date) throws -> ProviderUsageResult {
        let response: CreditsResponse = try self.decode(data)
        let envelope: SubscriptionResponse = try self.decode(subscription)
        guard let planSubscription = envelope.data, planSubscription.status == "active" else {
            throw ProviderErrorState.endpointError("An active Command Code coding subscription is required.")
        }
        guard let plan = self.plan(planSubscription.planId) else {
            throw ProviderErrorState.endpointError("Command Code plan allowance is unsupported. Check for an app update; custom and pay-as-you-go plans are not shown.")
        }
        // Some accounts have no rolling caps (for example custom enterprise pools).
        guard let limits = response.windowLimits, limits.limited else {
            throw ProviderErrorState.endpointError("Command Code did not provide capped coding-plan usage for this account.")
        }
        guard let fiveHour = limits.fiveHour, let weekly = limits.weekly,
              response.credits.monthlyCredits.isFinite,
              let monthlyReset = planSubscription.currentPeriodEnd?.date
        else { throw self.invalidResponse }
        if let creditPlan = response.credits.planId,
           self.normalizedPlanID(creditPlan) != self.normalizedPlanID(planSubscription.planId) {
            // Do not combine responses from different plans during an upgrade/downgrade.
            throw ProviderErrorState.endpointError("Command Code's plan is changing. Refresh usage again shortly.")
        }
        let monthlyUsed = min(100, max(0, (1 - response.credits.monthlyCredits / plan.credits) * 100))
        return try ProviderUsageResult(
            provider: .commandCode,
            primaryWindow: self.window(fiveHour, seconds: 18_000),
            secondaryWindow: self.window(weekly, seconds: 604_800),
            tertiaryWindow: UsageWindow(usedPercent: monthlyUsed, resetAt: monthlyReset, windowSeconds: nil),
            accountLabel: "\(plan.name) · subscription credits",
            lastUpdated: now
        )
    }

    static func selectAPIKey(stored: String?, environment: String?, authData: Data?) -> String? {
        for value in [stored, environment] {
            if let key = self.nonempty(value) { return key }
        }
        guard let authData, let auth = try? JSONDecoder().decode(AuthFile.self, from: authData) else { return nil }
        return self.nonempty(auth.apiKey)
    }

    private static func window(_ window: Window, seconds: Int) throws -> UsageWindow {
        guard window.used.isFinite, window.used >= 0, window.cap.isFinite, window.cap > 0 else {
            throw self.invalidResponse
        }
        return UsageWindow(
            usedPercent: min(100, (window.used / window.cap) * 100),
            resetAt: window.resetAt?.date, windowSeconds: seconds
        )
    }

    private static func normalizedPlanID(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().replacingOccurrences(of: "_", with: "-")
    }

    /// Exact IDs from the official CLI catalog. Never guess a new tier from a prefix.
    private static func plan(_ id: String) -> (name: String, credits: Double)? {
        switch self.normalizedPlanID(id) {
        case "individual-go": return ("Go", 10)
        case "individual-goat": return ("GOAT", 70)
        case "individual-pro": return ("Pro (legacy)", 30)
        case "individual-pro-v1": return ("Pro", 80)
        case "individual-max": return ("Max 10×", 150)
        case "individual-ultra": return ("Max 20×", 300)
        case "teams-pro": return ("Teams Pro", 40)
        default: return nil
        }
    }

    private static var invalidResponse: ProviderErrorState {
        .parseError("Command Code returned incomplete or invalid quota data.")
    }

    private static func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw self.invalidResponse }
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private struct AuthFile: Decodable { let apiKey: String? }
    private struct AccountResponse: Decodable {
        let user: User?
        let org: Organization?
        struct User: Decodable { let id: String?; let userName: String? }
        struct Organization: Decodable { let id: String }
    }
    private struct CreditsResponse: Decodable {
        let credits: Credits
        let windowLimits: Limits?
        struct Credits: Decodable { let monthlyCredits: Double; let planId: String? }
        struct Limits: Decodable { let limited: Bool; let fiveHour: Window?; let weekly: Window? }
    }
    private struct Window: Decodable {
        let used: Double
        let cap: Double
        let resetAt: Timestamp?
    }
    private struct SubscriptionResponse: Decodable {
        let data: Subscription?
        struct Subscription: Decodable {
            let planId: String
            let status: String
            let currentPeriodEnd: Timestamp?
        }
    }

    /// Rolling resets are Unix milliseconds; subscription dates may also be ISO8601.
    private struct Timestamp: Decodable {
        let date: Date?

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            let number: Double?
            if let numeric = try? value.decode(Double.self) {
                number = numeric
            } else {
                let text = try value.decode(String.self)
                if let numeric = Double(text) {
                    number = numeric
                } else {
                    let formatter = ISO8601DateFormatter()
                    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    var date = formatter.date(from: text)
                    if date == nil {
                        formatter.formatOptions = [.withInternetDateTime]
                        date = formatter.date(from: text)
                    }
                    guard let date else { throw CommandCodeUsageCore.invalidResponse }
                    self.date = date
                    return
                }
            }
            guard let number, number.isFinite, number >= 0 else { throw CommandCodeUsageCore.invalidResponse }
            let seconds = number >= 1_000_000_000_000 ? number / 1000 : number
            guard seconds <= 253_402_300_799 else { throw CommandCodeUsageCore.invalidResponse }
            // An unopened window may have null/zero reset time; never invent a countdown.
            self.date = seconds == 0 ? nil : Date(timeIntervalSince1970: seconds)
        }
    }
}
