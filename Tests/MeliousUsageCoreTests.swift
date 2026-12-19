import XCTest
@testable import AIUsageMonitor

final class MeliousUsageCoreTests: XCTestCase {
    // Synthetic fixtures following the Melious dashboard, evaluated at 2026-01-01 12:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_767_268_800)
    private let energy = """
    {"id":"session","subscription_status":"active","current_energy":"30.5","max_energy":122,
     "credits_balance":"999","last_energy_regen_at":"2026-01-01T10:00:00.250Z",
     "energy_regen_interval":"2700","energy_regen_rate":2}
    """
    private let energyPlan = #"{"id":"plan","status":"active","plan_category":"energy","plan_name":"secret"}"#
    private let concurrencyPlan = #"{"id":"plan","status":"active","plan_category":"concurrency"}"#
    private let estimate = """
    {"daily_requests_used":"20","max_daily_requests":100,"current_concurrent_requests":1,"max_concurrency":"3"}
    """

    func test_energyUsesActualBalanceAndNextIncrementalTick() throws {
        let result = try self.usage(self.energy, self.energyPlan)
        XCTAssertEqual(result.provider, .melious)
        XCTAssertEqual(result.menuRemainingPercent, 25)
        XCTAssertEqual(result.primaryWindow?.resetAt, self.now.addingTimeInterval(900.25))
        XCTAssertNil(result.primaryWindow?.windowSeconds)
        XCTAssertNil(result.secondaryWindow)
        XCTAssertEqual(result.accountLabel, "30.5 of 122 energy")
        XCTAssertEqual(result.lastUpdated, self.now)
        XCTAssertNil(result.errorState)
        XCTAssertFalse(result.isStale)
        let noCredits = self.energy.replacingOccurrences(of: "credits_balance", with: "absent")
        XCTAssertEqual(try self.usage(noCredits, self.energyPlan), result)
    }

    func test_fullOverchargedAndUnknownRefillsDoNotInventCountdowns() throws {
        let flagged = self.energy.replacingOccurrences(of: "{", with: #"{"is_overcharged":true,"#)
        let overcharged = try self.usage(flagged, self.energyPlan)
        XCTAssertEqual(overcharged.menuRemainingPercent, 100)
        XCTAssertNil(overcharged.primaryWindow?.resetAt)
        for value in ["122", "145"] {
            let session = self.energy.replacingOccurrences(of: "30.5", with: value)
            let result = try self.usage(session, self.energyPlan)
            XCTAssertEqual(result.menuRemainingPercent, 100)
            XCTAssertNil(result.primaryWindow?.resetAt)
        }
        for (key, value) in [("2700", "0"), ("regen_rate\":2", "regen_rate\":0"),
                             ("last_energy_regen_at", "absent"), ("10:00:00", "13:00:00")] {
            let session = self.energy.replacingOccurrences(of: key, with: value)
            let result = try self.usage(session, self.energyPlan)
            XCTAssertEqual(result.menuRemainingPercent, 25)
            XCTAssertNil(result.primaryWindow?.resetAt)
        }
        let empty = self.energy.replacingOccurrences(of: "30.5", with: "0")
            .replacingOccurrences(of: "10:00:00.250", with: "11:15:00")
        let result = try self.usage(empty, self.energyPlan)
        XCTAssertEqual(result.menuRemainingPercent, 0)
        XCTAssertEqual(result.primaryWindow?.resetAt, self.now.addingTimeInterval(2700))
    }

    func test_dailyRequestsResetAtUTCMidnightAndSlotsDoNotContribute() throws {
        let result = try self.usage(self.energy, self.concurrencyPlan, self.estimate)
        XCTAssertEqual(result.menuRemainingPercent, 80)
        XCTAssertEqual(result.primaryWindow?.windowSeconds, 86_400)
        XCTAssertEqual(result.primaryWindow?.resetAt, self.now.addingTimeInterval(43_200))
        XCTAssertNil(result.secondaryWindow)
        XCTAssertEqual(result.accountLabel, "80 of 100 requests left · 1 of 3 running")
        let over = self.estimate.replacingOccurrences(of: "20", with: "120")
        let exhausted = try self.usage(self.energy, self.concurrencyPlan, over)
        XCTAssertEqual(exhausted.menuRemainingPercent, 0)
        XCTAssertEqual(exhausted.accountLabel, "0 of 100 requests left · 1 of 3 running")
    }

    func test_concurrencyOnlyPlansShowActivityWithoutAPercentage() throws {
        for estimate in [self.estimate.replacingOccurrences(of: "100", with: "null"),
                         #"{"current_concurrent_requests":1,"max_concurrency":3}"#,
                         #"{"current_concurrent_requests":"1","max_concurrency":3,"max_daily_requests":null}"#] {
            let result = try self.usage(self.energy, self.concurrencyPlan, estimate)
            XCTAssertEqual(result.accountLabel, "1 of 3 running")
            XCTAssertNil(result.primaryWindow)
            XCTAssertNil(result.menuRemainingPercent)
        }
    }

    func test_concurrencyOnlyStillRequiresValidSlotsAndCappedPlansRequireUsage() {
        for estimate in [#"{"current_concurrent_requests":1,"max_concurrency":0}"#,
                         #"{"max_concurrency":3,"max_daily_requests":null}"#,
                         #"{"current_concurrent_requests":1,"max_concurrency":3,"daily_requests_used":0.5}"#,
                         self.estimate.replacingOccurrences(of: "daily_requests_used", with: "absent"),
                         self.estimate.replacingOccurrences(of: #""20""#, with: "null"),
                         self.estimate.replacingOccurrences(of: "100", with: "-1"),
                         self.estimate.replacingOccurrences(of: "100", with: "1.5")] {
            self.assertInvalid(self.energy, self.concurrencyPlan, estimate)
        }
    }

    func test_inactiveAndCreditOnlyAccountsHaveNoPercentage() throws {
        for session in [#"{"id":"s","credits_balance":0.5}"#,
                        #"{"id":"s","credits_balance":"0.5","subscription_status":"expired","current_energy":20}"#,
                        #"{"id":"s","credits_balance":0.5,"subscription_status":"canceled","plan_ends_at":"2026-01-01T12:00:00Z"}"#] {
            let result = try self.usage(session)
            XCTAssertNil(result.primaryWindow)
            XCTAssertNil(result.menuRemainingPercent)
            XCTAssertEqual(result.accountLabel, "€0.50 credits")
        }
        let expired = try self.usage(self.energy, #"{"id":"plan","status":"expired"}"#)
        XCTAssertNil(expired.menuRemainingPercent)
        XCTAssertEqual(expired.accountLabel, "€999.00 credits")
    }

    func test_pastDueAndCanceledBeforePeriodEndStillHaveAnAllowance() throws {
        let session = self.energy.replacingOccurrences(of: "active", with: "past_due")
        let plan = self.energyPlan.replacingOccurrences(of: "active", with: "past_due")
        XCTAssertEqual(try self.usage(session, plan).menuRemainingPercent, 25)
        let canceled = """
        {"id":"s","subscription_status":"canceled","plan_ends_at":"2026-01-02T00:00:00Z",
         "current_energy":10,"max_energy":"40","credits_balance":"0"}
        """
        let until = #"{"id":"p","plan_category":"energy","status":"canceled","current_period_end":"2026-01-02T00:00:00Z"}"#
        XCTAssertEqual(try self.usage(canceled, until).menuRemainingPercent, 25)
        let ended = until.replacingOccurrences(of: "2026-01-02", with: "2026-01-01")
        XCTAssertNil(try self.usage(canceled, ended).menuRemainingPercent)
    }

    func test_invalidSessionStopsBeforeAnyPlanRequest() {
        for session in ["{}", #"{"id":" "}"#, #"{"id":"s","is_anonymous":true}"#, #"{"id":"s","requires_2fa":true}"#] {
            XCTAssertThrowsError(try MeliousUsageCore.decodeSession(Data(session.utf8), now: self.now)) {
                XCTAssertEqual($0 as? ProviderErrorState, .authNeeded)
            }
        }
        let expired = Data(#"{"id":"s","expires_at":"2025-12-31T23:59:59Z"}"#.utf8)
        XCTAssertThrowsError(try MeliousUsageCore.decodeSession(expired, now: self.now)) {
            XCTAssertEqual($0 as? ProviderErrorState, .tokenExpired)
        }
    }

    func test_badDataCannotBecomeFreeQuotaOrLeakDetails() {
        for value in ["-1", "null", "true", #""NaN""#, #""inf""#, #""secret""#, "1e999"] {
            self.assertInvalid(self.energy.replacingOccurrences(of: #""30.5""#, with: value), self.energyPlan)
        }
        self.assertInvalid(self.energy.replacingOccurrences(of: "122", with: "0"), self.energyPlan)
        self.assertInvalid(self.energy.replacingOccurrences(of: "10:00:00.250", with: "secret"), self.energyPlan)
        self.assertInvalid(#"{"id":"s"}"#)
        self.assertInvalid(self.energy)
        self.assertInvalid(self.energy, self.energyPlan.replacingOccurrences(of: "energy", with: "secret"))
        self.assertInvalid(self.energy, self.energyPlan.replacingOccurrences(of: "active", with: "secret"))
        for estimate in [nil, "{}", "secret", self.estimate.replacingOccurrences(of: "100", with: "0"),
                         self.estimate.replacingOccurrences(of: "20", with: "1.5"),
                         self.estimate.replacingOccurrences(of: "20", with: "-1"),
                         self.estimate.replacingOccurrences(of: "max_concurrency", with: "secret")] {
            self.assertInvalid(self.energy, self.concurrencyPlan, estimate)
        }
    }

    private func usage(_ account: String, _ plan: String? = nil, _ estimate: String? = nil) throws -> ProviderUsageResult {
        let session = try MeliousUsageCore.decodeSession(Data(account.utf8), now: self.now)
        let subscription = try plan.map { try MeliousUsageCore.decodePlan(Data($0.utf8), now: self.now) }
        return try MeliousUsageCore.usage(
            session: session, plan: subscription, estimate: estimate.map { Data($0.utf8) }, now: self.now
        )
    }

    private func assertInvalid(_ session: String, _ plan: String? = nil, _ estimate: String? = nil,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try self.usage(session, plan, estimate), file: file, line: line) { error in
            guard case .parseError(let detail) = error as? ProviderErrorState else {
                return XCTFail("Expected a safe parse error", file: file, line: line)
            }
            XCTAssertFalse(detail.contains("secret"), file: file, line: line)
        }
    }
}
