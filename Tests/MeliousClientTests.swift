import WebKit
import XCTest
@testable import AIUsageMonitor

final class MeliousClientTests: XCTestCase {
    private static let api = URL(string: "https://api.melious.ai/v1/auth/session/me")!
    private static let cookie = HTTPCookie.cookies(withResponseHeaderFields: [
        "Set-Cookie": "example=fixture; Domain=.melious.ai; Path=/; Secure; HttpOnly"
    ], for: api)[0]

    func test_onlyRequestedPlanDataIsRead() async {
        for category in ["energy", "concurrency", "credits"] {
            let client = MeliousClient(loadCookies: { [Self.cookie] }) { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.scheme, "https")
                XCTAssertEqual(url.host, "api.melious.ai")
                XCTAssertNil(url.query)
                XCTAssertEqual(request.httpMethod, "GET")
                XCTAssertNil(request.httpBody)
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "example=fixture")
                XCTAssertFalse(request.httpShouldHandleCookies)
                let json: String
                switch url.path {
                case "/v1/auth/session/me":
                    json = category == "credits" ? #"{"id":"s","credits_balance":8}"#
                        : #"{"id":"s","subscription_status":"active","current_energy":6,"max_energy":8}"#
                case "/v1/billing/subscription":
                    XCTAssertNotEqual(category, "credits")
                    json = #"{"id":"p","status":"active","plan_category":"\#(category)"}"#
                case "/v1/billing/subscription/token-estimate":
                    XCTAssertEqual(category, "concurrency")
                    json = """
                    {"current_concurrent_requests":3,"max_concurrency":3,"daily_requests_used":2,"max_daily_requests":5}
                    """
                default:
                    XCTFail("Unexpected request")
                    throw URLError(.badURL)
                }
                return Self.response(json, status: 200, url: url)
            }
            let result = await client.fetchUsage(now: Date(), mode: .scheduled)
            XCTAssertNil(result.errorState)
            switch category {
            case "credits":
                XCTAssertEqual(result.accountLabel, "€8.00 credits")
                XCTAssertNil(result.menuRemainingPercent)
            case "energy": XCTAssertEqual(result.menuRemainingPercent, 75)
            default: XCTAssertEqual(result.menuRemainingPercent, 60)
            }
        }
    }

    func test_noSessionNeverRequestsLoginOrUsage() async {
        let client = MeliousClient(loadCookies: { [] }) { _ in
            XCTFail("No network request without a session")
            throw URLError(.badURL)
        }
        for mode in [UsageRefreshMode.scheduled, .manual, .credentialAuthorization(.melious)] {
            let result = await client.fetchUsage(now: Date(), mode: mode)
            XCTAssertEqual(result.errorState, .authNeeded)
        }
    }

    func test_failuresAreSafeAndRateLimitsCarryRetryAfter() async {
        for status in [200, 302, 401, 403, 404, 429, 500, -1] {
            let client = MeliousClient(loadCookies: { [Self.cookie] }) { _ in
                if status < 0 { throw NSError(domain: "secret", code: 1) }
                return Self.response("secret", status: status)
            }
            let result = await client.fetchUsage(now: Date(), mode: .manual)
            XCTAssertNil(result.primaryWindow)
            XCTAssertFalse(result.errorState?.detailText?.contains("secret") ?? true)
            switch (status, result.errorState) {
            case (401, .tokenExpired), (403, .tokenExpired), (404, .authNeeded), (200, .parseError),
                 (302, .endpointError), (500, .endpointError), (-1, .networkError): break
            case (429, .rateLimited(_, let delay)): XCTAssertEqual(delay, 30)
            default: XCTFail("Incorrect response handling for \(status)")
            }
        }
    }

    func test_disconnectDuringSessionCheckStopsBillingRequests() async {
        actor Login {
            var cookies = [MeliousClientTests.cookie]
            func disconnect() { self.cookies = [] }
        }
        let login = Login()
        let client = MeliousClient(loadCookies: { await login.cookies }) { request in
            XCTAssertEqual(request.url, Self.api, "No further GET after disconnect")
            await login.disconnect()
            return Self.response(#"{"id":"s","subscription_status":"active"}"#, status: 200)
        }
        let result = await client.fetchUsage(now: Date(), mode: .scheduled)
        XCTAssertEqual(result.errorState, .authNeeded)
    }

    @MainActor
    func test_explicitConnectionScopesCookiesAndDisconnectClearsOnlyThisApp() async throws {
        let original = AuthStore.meliousConnected
        defer { AuthStore.meliousConnected = original }
        AuthStore.meliousConnected = false
        let browser = WKWebsiteDataStore.nonPersistent()
        let saved = WKWebsiteDataStore.nonPersistent()
        let store = MeliousSessionStore(storage: saved)
        let login = browser.httpCookieStore
        for (domain, name, path, flags) in [
            ("example.org", "other", "/", "Secure; HttpOnly"),
            ("api.melious.ai", "unrelated", "/other", "Secure; HttpOnly"),
            ("api.melious.ai", "analytics", "/", "Secure"),
            ("api.melious.ai", "melious_vault", "/", "Secure; HttpOnly")
        ] {
            let url = URL(string: "https://\(domain)/")!
            let cookie = try XCTUnwrap(HTTPCookie.cookies(withResponseHeaderFields: [
                "Set-Cookie": "\(name)=excluded; Path=\(path); \(flags)"
            ], for: url).first)
            await login.setCookie(cookie)
        }
        await login.setCookie(Self.cookie)
        let client = MeliousClient(transport: { request in
            XCTAssertEqual(request.url, Self.api)
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "example=fixture")
            return Self.response(#"{"id":"s","credits_balance":1}"#, status: 200)
        })
        try await store.connect(from: browser, client: client)
        XCTAssertTrue(AuthStore.meliousConnected)
        let retained = await saved.httpCookieStore.allCookies()
        XCTAssertEqual(retained.map(\.name), ["example"])
        do {
            try await store.connect(from: browser, client: MeliousClient(transport: { _ in Self.response("", status: 401) }))
            XCTFail("A rejected login cannot replace the saved session")
        } catch ProviderErrorState.tokenExpired {}
        let afterRejection = await store.cookies()
        XCTAssertEqual(afterRejection.map(\.name), ["example"])

        await store.disconnect()
        XCTAssertFalse(AuthStore.meliousConnected)
        let cleared = await saved.httpCookieStore.allCookies()
        let untouched = await login.allCookies()
        XCTAssertTrue(cleared.isEmpty)
        XCTAssertEqual(untouched.count, 5)
    }

    private static func response(_ text: String, status: Int, url: URL = api) -> (Data, URLResponse) {
        (Data(text.utf8), HTTPURLResponse(url: url, statusCode: status,
                                         httpVersion: nil, headerFields: ["Retry-After": "30"])!)
    }
}
