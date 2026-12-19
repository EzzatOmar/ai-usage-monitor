import Foundation

/// Interprets Melious dashboard data without treating purchased credits or busy slots as quota.
enum MeliousUsageCore {
    struct Session: Sendable {
        let hasSubscription: Bool
        fileprivate let credits: Double?
        fileprivate let energy: Double?
        fileprivate let energyCap: Double?
        fileprivate let isOvercharged: Bool
        fileprivate let nextRefill: Date?
    }

    enum Plan: Sendable {
        case energy, concurrency, inactive

        var isConcurrency: Bool { self == .concurrency }
    }

    static func decodeSession(_ data: Data, now: Date) throws -> Session {
        let account: Account = try self.decode(data)
        guard let id = account.id, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              account.isAnonymous != true, account.requires2FA != true else {
            throw ProviderErrorState.authNeeded
        }
        if let expires = account.expiresAt, expires <= now { throw ProviderErrorState.tokenExpired }
        return try Session(
            hasSubscription: self.isActive(account.subscriptionStatus, until: account.planEndsAt, now: now),
            credits: account.creditsBalance?.value,
            energy: account.currentEnergy?.value,
            energyCap: account.maxEnergy?.value,
            isOvercharged: account.isOvercharged == true,
            nextRefill: self.nextRefill(account, now: now)
        )
    }

    static func decodePlan(_ data: Data, now: Date) throws -> Plan {
        let plan: Subscription = try self.decode(data)
        guard !plan.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw self.invalidResponse }
        guard try self.isActive(plan.status, until: plan.currentPeriodEnd, now: now) else { return .inactive }
        switch plan.planCategory {
        case "energy": return .energy
        case "concurrency": return .concurrency
        default: throw self.invalidResponse
        }
    }

    static func usage(session: Session, plan: Plan?, estimate: Data?, now: Date) throws -> ProviderUsageResult {
        guard session.hasSubscription == (plan != nil) else { throw self.invalidResponse }
        let window: UsageWindow?
        let label: String
        switch plan {
        case .energy:
            guard let remaining = session.energy, let cap = session.energyCap, cap > 0 else {
                throw self.invalidResponse
            }
            window = UsageWindow(
                usedPercent: session.isOvercharged ? 0 : 100 - min(1, remaining / cap) * 100,
                resetAt: session.nextRefill, windowSeconds: nil
            )
            label = "\(self.amount(remaining)) of \(self.amount(cap)) energy"
        case .concurrency:
            guard let estimate else { throw self.invalidResponse }
            let counts: Estimate = try self.decode(estimate)
            guard let running = counts.currentConcurrentRequests.count, let slots = counts.maxConcurrency.count,
                  slots > 0 else { throw self.invalidResponse }
            let activity = "\(running) of \(slots) running"
            if let limit = counts.maxDailyRequests {
                guard let cap = limit.count, cap > 0, let used = counts.dailyRequestsUsed?.count else {
                    throw self.invalidResponse
                }
                let midnight = (floor(now.timeIntervalSince1970 / 86_400) + 1) * 86_400
                window = UsageWindow(
                    usedPercent: min(1, Double(used) / Double(cap)) * 100,
                    resetAt: Date(timeIntervalSince1970: midnight), windowSeconds: 86_400
                )
                label = "\(max(0, cap - used)) of \(cap) requests left · \(activity)"
            } else {
                // Unlimited plans can have a parallel request limit without a daily allowance.
                if let used = counts.dailyRequestsUsed, used.count == nil { throw self.invalidResponse }
                window = nil
                label = activity
            }
        case .inactive, nil:
            guard let credits = session.credits else { throw self.invalidResponse }
            window = nil
            label = "€\(self.amount(credits, minimumDigits: 2)) credits"
        }
        return ProviderUsageResult(provider: .melious, primaryWindow: window, accountLabel: label, lastUpdated: now)
    }

    private static func isActive(_ status: String?, until end: Date?, now: Date) throws -> Bool {
        switch status {
        case "active", "past_due": return true
        case "canceled":
            guard let end else { throw self.invalidResponse }
            return end > now
        case "expired", nil: return false
        default: throw self.invalidResponse
        }
    }

    /// The dashboard counts to the next tick, even when the last reported tick is several intervals old.
    private static func nextRefill(_ account: Account, now: Date) -> Date? {
        guard let current = account.currentEnergy?.value, let cap = account.maxEnergy?.value,
              current < cap, account.isOvercharged != true,
              let last = account.lastEnergyRegenAt, last <= now,
              let seconds = account.energyRegenInterval?.count, seconds > 0,
              let rate = account.energyRegenRate?.value, rate > 0 else { return nil }
        let interval = Double(seconds)
        let elapsed = now.timeIntervalSince(last).truncatingRemainder(dividingBy: interval)
        return now.addingTimeInterval(interval - elapsed)
    }

    private static func amount(_ value: Double, minimumDigits: Int = 0) -> String {
        value.formatted(.number.locale(Locale(identifier: "en_US")).precision(.fractionLength(minimumDigits...6)))
    }

    private static var invalidResponse: ProviderErrorState {
        .parseError("Melious returned incomplete or invalid usage data.")
    }

    private static func decode<T: Decodable>(_ data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = formatter.date(from: text) { return date }
            formatter.formatOptions = [.withInternetDateTime]
            guard let date = formatter.date(from: text) else { throw self.invalidResponse }
            return date
        }
        do { return try decoder.decode(T.self, from: data) }
        catch { throw self.invalidResponse }
    }

    private struct Amount: Decodable {
        let value: Double
        var count: Int? { Int(exactly: self.value) }

        init(from decoder: Decoder) throws {
            let field = try decoder.singleValueContainer()
            let number = (try? field.decode(Double.self)) ?? (try? field.decode(String.self)).flatMap(Double.init)
            guard let number, number.isFinite, number >= 0 else { throw MeliousUsageCore.invalidResponse }
            self.value = number
        }
    }

    private struct Account: Decodable {
        let id: String?
        let isAnonymous: Bool?
        let requires2FA: Bool?
        let expiresAt: Date?
        let subscriptionStatus: String?
        let planEndsAt: Date?
        let creditsBalance: Amount?
        let currentEnergy: Amount?
        let maxEnergy: Amount?
        let isOvercharged: Bool?
        let lastEnergyRegenAt: Date?
        let energyRegenInterval: Amount?
        let energyRegenRate: Amount?

        enum CodingKeys: String, CodingKey {
            case id
            case isAnonymous = "is_anonymous"
            case requires2FA = "requires_2fa"
            case expiresAt = "expires_at"
            case subscriptionStatus = "subscription_status"
            case planEndsAt = "plan_ends_at"
            case creditsBalance = "credits_balance"
            case currentEnergy = "current_energy"
            case maxEnergy = "max_energy"
            case isOvercharged = "is_overcharged"
            case lastEnergyRegenAt = "last_energy_regen_at"
            case energyRegenInterval = "energy_regen_interval"
            case energyRegenRate = "energy_regen_rate"
        }
    }

    private struct Subscription: Decodable {
        let id: String
        let status: String
        let planCategory: String?
        let currentPeriodEnd: Date?

        enum CodingKeys: String, CodingKey {
            case id, status
            case planCategory = "plan_category"
            case currentPeriodEnd = "current_period_end"
        }
    }

    private struct Estimate: Decodable {
        let dailyRequestsUsed: Amount?
        let maxDailyRequests: Amount?
        let currentConcurrentRequests: Amount
        let maxConcurrency: Amount

        enum CodingKeys: String, CodingKey {
            case dailyRequestsUsed = "daily_requests_used"
            case maxDailyRequests = "max_daily_requests"
            case currentConcurrentRequests = "current_concurrent_requests"
            case maxConcurrency = "max_concurrency"
        }
    }
}
