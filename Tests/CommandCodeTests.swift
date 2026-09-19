import XCTest
@testable import AIUsageMonitor

final class CommandCodeTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    // Contract fixtures based on the official command-code 1.58.0 CLI, not a captured user account.
    static let credits = Data("""
    {"credits":{"monthlyCredits":56,"purchasedCredits":500,"freeCredits":10,"planId":"individual-goat"},
     "windowLimits":{"limited":true,
       "fiveHour":{"used":3.5,"cap":14,"resetAt":1790006400123},
       "weekly":{"used":21,"cap":35,"resetAt":1790604800000}}}
    """.utf8)
    static let subscription = Data("""
    {"data":{"planId":"individual-goat","status":"active","currentPeriodEnd":"2026-10-19T10:30:00.123Z"}}
    """.utf8)
    static let account = Data(#"{"user":{"id":"user-test","userName":"test"},"org":null}"#.utf8)

    func test_threeWindowsUseSubscriptionCreditsOnlyAndServerResets() throws {
        let result = try self.decode()
        XCTAssertEqual(result.provider, .commandCode)
        XCTAssertEqual(result.primaryWindow?.usedPercent, 25)
        XCTAssertEqual(result.secondaryWindow?.usedPercent, 60)
        XCTAssertEqual(try XCTUnwrap(result.tertiaryWindow).usedPercent, 20, accuracy: 0.00001)
        XCTAssertEqual(result.primaryWindow?.windowSeconds, 18_000, "The short window is 5 hours, not daily")
        XCTAssertEqual(result.secondaryWindow?.windowSeconds, 604_800)
        XCTAssertNil(result.tertiaryWindow?.windowSeconds)
        XCTAssertEqual(result.primaryWindow?.resetAt, Date(timeIntervalSince1970: 1_790_006_400.123))
        XCTAssertEqual(result.secondaryWindow?.resetAt, Date(timeIntervalSince1970: 1_790_604_800))
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        XCTAssertEqual(result.tertiaryWindow?.resetAt, iso.date(from: "2026-10-19T10:30:00.123Z"))
        XCTAssertEqual(result.accountLabel, "GOAT · subscription credits")
        XCTAssertEqual(result.lastUpdated, self.now)
        XCTAssertNil(result.errorState)
        XCTAssertFalse(result.isStale)
        let noExtras = self.replacing(Self.credits, "\"purchasedCredits\":500,\"freeCredits\":10,", "")
        XCTAssertEqual(try self.decode(credits: noExtras), result, "Purchased/free balances must not dilute subscription usage")
    }

    func test_knownPlanCapsDistinguishLegacyAndCurrentPro() throws {
        for (id, cap) in [("individual-go", 10.0), ("individual-goat", 70), ("individual-pro", 30),
                          ("individual-pro-v1", 80), ("individual-max", 150), ("individual-ultra", 300), ("teams-pro", 40)] {
            var credits = self.replacing(Self.credits, "individual-goat", id)
            credits = self.replacing(credits, "\"monthlyCredits\":56", "\"monthlyCredits\":\(cap / 2)")
            let subscription = self.replacing(Self.subscription, "individual-goat", id)
            XCTAssertEqual(try self.decode(credits: credits, subscription: subscription).tertiaryWindow?.usedPercent, 50)
        }
        XCTAssertEqual(try self.decode(
            credits: self.replacing(Self.credits, "individual-goat", "INDIVIDUAL_GOAT"),
            subscription: self.replacing(Self.subscription, "individual-goat", "individual_goat")
        ).accountLabel, "GOAT · subscription credits")
    }

    func test_unknownInactiveUncappedAndMismatchedPlansFailSafely() {
        for id in ["individual-provider", "enterprise", "individual-pro-v2", "individual-goat-new", "secret"] {
            self.assertProviderError(credits: self.replacing(Self.credits, "individual-goat", id),
                                     subscription: self.replacing(Self.subscription, "individual-goat", id), parse: false)
        }
        for status in ["canceled", "past_due", "trialing", "incomplete"] {
            self.assertProviderError(subscription: self.replacing(Self.subscription, "active", status), parse: false)
        }
        self.assertProviderError(subscription: Data(#"{"data":null}"#.utf8), parse: false)
        self.assertProviderError(credits: self.replacing(Self.credits, "\"limited\":true", "\"limited\":false"), parse: false)
        self.assertProviderError(credits: self.replacing(Self.credits, "individual-goat", "individual-go"), parse: false)
    }

    func test_missingMalformedAndInvalidNumbersDoNotBecomeUnusedQuota() {
        for data in [Data("bad secret".utf8), Data("{}".utf8), Data("<html>secret</html>".utf8),
                     self.replacing(Self.credits, "\"monthlyCredits\":56", "\"monthlyCredits\":null"),
                     self.replacing(Self.credits, "\"used\":3.5", "\"used\":-1"),
                     self.replacing(Self.credits, "\"used\":3.5", "\"used\":\"3.5\""),
                     self.replacing(Self.credits, "\"cap\":14", "\"cap\":0"),
                     self.replacing(Self.credits, "\"cap\":14", "\"cap\":-10"),
                     self.replacing(Self.credits, "\"cap\":14", "\"cap\":1e999"),
                     self.replacing(Self.credits, "\"fiveHour\"", "\"daily\""),
                     self.replacing(Self.credits, "1790006400123", "\"secret\""),
                     self.replacing(Self.credits, "1790006400123", "-1")] {
            self.assertProviderError(credits: data, parse: true)
        }
        for value in ["null", "0", "\"secret\"", "1e300"] {
            self.assertProviderError(subscription: self.replacing(Self.subscription, "\"2026-10-19T10:30:00.123Z\"", value), parse: true)
        }
    }

    func test_idleExhaustedAndOverdrawnWindowsAndTimestampFormats() throws {
        var idle = self.replacing(Self.credits, "\"used\":3.5", "\"used\":0")
        idle = self.replacing(idle, "1790006400123", "null")
        let result = try self.decode(credits: idle)
        XCTAssertEqual(result.primaryWindow?.remainingPercent, 100)
        XCTAssertNil(result.primaryWindow?.resetAt)
        XCTAssertNil(try self.decode(credits: self.replacing(idle, "\"resetAt\":null", "\"resetAt\":0")).primaryWindow?.resetAt)
        var exhausted = self.replacing(Self.credits, "\"used\":3.5", "\"used\":140")
        exhausted = self.replacing(exhausted, "\"monthlyCredits\":56", "\"monthlyCredits\":-2")
        let depleted = try self.decode(credits: exhausted)
        XCTAssertEqual(depleted.primaryWindow?.usedPercent, 100)
        XCTAssertEqual(depleted.tertiaryWindow?.remainingPercent, 0)
        XCTAssertNil(depleted.errorState, "Exhaustion is valid quota, not a retryable HTTP failure")
        XCTAssertEqual(try self.decode(credits: self.replacing(Self.credits, "\"monthlyCredits\":56", "\"monthlyCredits\":100")).tertiaryWindow?.remainingPercent, 100)
        for value in ["1790006400", "\"1790006400000\"", "\"2026-09-21T16:00:00Z\""] {
            let window = try self.decode(credits: self.replacing(Self.credits, "1790006400123", value)).primaryWindow
            XCTAssertEqual(window?.resetAt, Date(timeIntervalSince1970: 1_790_006_400))
            let monthly = try self.decode(subscription: self.replacing(Self.subscription, "\"2026-10-19T10:30:00.123Z\"", value)).tertiaryWindow
            XCTAssertEqual(monthly?.resetAt, Date(timeIntervalSince1970: 1_790_006_400))
        }
    }

    func test_credentialPrecedenceAndProductionAuthFileIsolation() {
        let file = Data(#"{"apiKey":" local-key\n","providers":{"other":{"apiKey":"wrong"}}}"#.utf8)
        XCTAssertEqual(CommandCodeUsageCore.selectAPIKey(stored: " saved ", environment: "env", authData: file), "saved")
        XCTAssertEqual(CommandCodeUsageCore.selectAPIKey(stored: " ", environment: " env\n", authData: file), "env")
        XCTAssertEqual(CommandCodeUsageCore.selectAPIKey(stored: nil, environment: " ", authData: file), "local-key")
        for json in ["{}", "invalid", #"{"apiKey":" "}"#, #"{"providers":{"commandcode":{"apiKey":"wrong"}}}"#] {
            XCTAssertNil(CommandCodeUsageCore.selectAPIKey(stored: nil, environment: nil, authData: Data(json.utf8)))
        }
        XCTAssertEqual(LocalPaths.commandCodeAuthPath(home: URL(fileURLWithPath: "/test/home")).path, "/test/home/.commandcode/auth.json")
    }

    func test_personalAndOrganizationRequestsUseOnlyReadOnlyBillingRoutes() async {
        for org: String? in [nil, "org & test/?"] {
            let requests = RequestLog()
            let client = CommandCodeClient(loadAPIKey: { " secret\n" }, transport: { request in
                await requests.append(request)
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertNil(request.httpBody)
                XCTAssertEqual(request.url?.host, "api.commandcode.ai")
                XCTAssertEqual(request.url?.scheme, "https")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer secret")
                XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
                XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                let body: Data
                switch request.url?.path {
                case "/alpha/whoami":
                    XCTAssertNil(request.url?.query)
                    body = org.map { Data("{\"org\":{\"id\":\"\($0)\"}}".utf8) } ?? Self.account
                case "/alpha/billing/credits": body = Self.credits
                case "/alpha/billing/subscriptions": body = Self.subscription
                default: XCTFail("Unexpected endpoint"); body = Data()
                }
                if request.url?.path != "/alpha/whoami" {
                    let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
                    XCTAssertEqual(query, org.map { [URLQueryItem(name: "orgId", value: $0)] })
                }
                return (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
            let result = await client.fetchUsage(now: self.now, mode: .manual)
            XCTAssertNil(result.errorState)
            XCTAssertEqual(result.primaryWindow?.usedPercent, 25)
            let recorded = await requests.values
            XCTAssertEqual(recorded.count, 3)
            XCTAssertEqual(recorded.first?.url?.path, "/alpha/whoami")
        }
    }

    func test_missingKeyAndInvalidAccountStopBeforeBilling() async {
        for key: String? in [nil, "", " \n"] {
            let client = CommandCodeClient(loadAPIKey: { key }, transport: { _ in
                XCTFail("No request without a key"); throw URLError(.badURL)
            })
            let result = await client.fetchUsage(now: self.now, mode: .manual)
            XCTAssertEqual(result.errorState, .authNeeded)
        }
        for body in ["{}", "{\"org\":{\"id\":\" \"}}", "{\"user\":{}}", "secret"] {
            let client = CommandCodeClient(loadAPIKey: { "secret" }, transport: { request in
                XCTAssertEqual(request.url?.path, "/alpha/whoami", "Invalid identity must not silently query personal billing")
                return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
            })
            let result = await client.fetchUsage(now: self.now, mode: .manual)
            guard case .parseError = result.errorState else { return XCTFail("Expected safe parse error") }
        }
    }

    func test_httpAndNetworkFailuresAreClassifiedAndRedacted() async {
        for path in ["/alpha/whoami", "/alpha/billing/credits", "/alpha/billing/subscriptions"] {
            for status in [401, 403, 429, 500, 404, 200] {
                let client = CommandCodeClient(loadAPIKey: { "secret" }, transport: { request in
                    let failing = request.url?.path == path
                    let validBody = request.url?.path == "/alpha/whoami" ? Self.account :
                        (request.url?.path == "/alpha/billing/credits" ? Self.credits : Self.subscription)
                    let body = failing ? Data("secret".utf8) : validBody
                    return (body, HTTPURLResponse(url: request.url!, statusCode: failing ? status : 200, httpVersion: nil, headerFields: ["Retry-After":"30"])!)
                })
                let result = await client.fetchUsage(now: self.now, mode: .manual)
                XCTAssertNotNil(result.errorState)
                XCTAssertNil(result.primaryWindow)
                XCTAssertNil(result.tertiaryWindow)
                XCTAssertFalse(result.errorState?.detailText?.contains("secret") ?? true)
                if status == 401 || status == 403 { XCTAssertEqual(result.errorState, .tokenExpired) }
                if status == 429 { XCTAssertEqual(result.errorState, .rateLimited("Command Code usage API is rate limited.", retryAfter: 30)) }
            }
        }
        let client = CommandCodeClient(loadAPIKey: { "secret" }, transport: { _ in
            throw NSError(domain: "secret", code: 1, userInfo: [NSLocalizedDescriptionKey: "secret"])
        })
        let result = await client.fetchUsage(now: self.now, mode: .manual)
        XCTAssertEqual(result.errorState, .networkError("Could not reach Command Code. Check your connection and try again."))
        let noHTTP = CommandCodeClient(loadAPIKey: { "secret" }, transport: { request in
            (Data(), URLResponse(url: request.url!, mimeType: nil, expectedContentLength: 0, textEncodingName: nil))
        })
        let noHTTPResult = await noHTTP.fetchUsage(now: self.now, mode: .manual)
        XCTAssertEqual(noHTTPResult.errorState, .networkError("Command Code returned no HTTP response."))
    }

    func test_tightestWindowOnlyContributesWhenCommandCodeIsEnabled() throws {
        let result = try self.decode()
        XCTAssertEqual(result.menuRemainingPercent, 40)
        XCTAssertEqual(ProviderSelection.minimumRemainingPercent(results: [result], activeClientIDs: [result.id]), 40)
        XCTAssertNil(ProviderSelection.minimumRemainingPercent(results: [result], providerEnabled: [.commandCode: false]))
        for (short, weekly, monthly) in [(99.0, 10.0, 20.0), (10, 99, 20), (10, 20, 99)] {
            let value = ProviderUsageResult(provider: .commandCode,
                primaryWindow: UsageWindow(usedPercent: short, resetAt: nil, windowSeconds: nil),
                secondaryWindow: UsageWindow(usedPercent: weekly, resetAt: nil, windowSeconds: nil),
                tertiaryWindow: UsageWindow(usedPercent: monthly, resetAt: nil, windowSeconds: nil), lastUpdated: self.now)
            XCTAssertEqual(value.menuRemainingPercent, 1)
        }
    }

    private func decode(credits: Data = CommandCodeTests.credits, subscription: Data = CommandCodeTests.subscription) throws -> ProviderUsageResult {
        try CommandCodeUsageCore.decodeUsage(credits: credits, subscription: subscription, now: self.now)
    }

    private func replacing(_ data: Data, _ old: String, _ new: String) -> Data {
        Data(String(decoding: data, as: UTF8.self).replacingOccurrences(of: old, with: new).utf8)
    }

    private func assertProviderError(credits: Data = CommandCodeTests.credits, subscription: Data = CommandCodeTests.subscription, parse: Bool,
                                     file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try self.decode(credits: credits, subscription: subscription), file: file, line: line) { error in
            guard let state = error as? ProviderErrorState else { return XCTFail("Expected safe provider error", file: file, line: line) }
            if parse { guard case .parseError = state else { return XCTFail("Expected parse error", file: file, line: line) } }
            else { guard case .endpointError = state else { return XCTFail("Expected endpoint error", file: file, line: line) } }
            XCTAssertFalse(state.detailText?.contains("secret") ?? true, file: file, line: line)
        }
    }
}

private actor RequestLog {
    var values: [URLRequest] = []
    func append(_ request: URLRequest) { self.values.append(request) }
}
