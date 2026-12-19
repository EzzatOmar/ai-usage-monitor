import Foundation

/// Reads the same account data as the Melious subscription page. Never calls a model.
struct MeliousClient: ProviderClient {
    let providerID: ProviderID = .melious
    private let loadCookies: @Sendable () async -> [HTTPCookie]
    private let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    init(
        loadCookies: @escaping @Sendable () async -> [HTTPCookie] = { await MeliousSessionStore.shared.cookies() },
        transport: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
            try await Self.http.data(for: $0)
        }
    ) {
        self.loadCookies = loadCookies
        self.transport = transport
    }

    func fetchUsage(now: Date, mode _: UsageRefreshMode) async -> ProviderUsageResult {
        do {
            let cookies = await self.loadCookies()
            let session = try await self.session(cookies: cookies, now: now)
            var plan: MeliousUsageCore.Plan?
            var estimate: Data?
            if session.hasSubscription {
                let data = try await self.get(.subscription, cookies: cookies)
                plan = try MeliousUsageCore.decodePlan(data, now: now)
                if plan?.isConcurrency == true {
                    estimate = try await self.get(.estimate, cookies: cookies)
                }
            }
            return try MeliousUsageCore.usage(session: session, plan: plan, estimate: estimate, now: now)
        } catch let error as ProviderErrorState {
            return ProviderUsageResult(provider: self.providerID, lastUpdated: now, errorState: error)
        } catch {
            return ProviderUsageResult(
                provider: self.providerID, lastUpdated: now,
                errorState: .networkError("Could not reach Melious. Check your connection and try again.")
            )
        }
    }

    func session(cookies: [HTTPCookie], now: Date) async throws -> MeliousUsageCore.Session {
        guard !cookies.isEmpty else { throw ProviderErrorState.authNeeded }
        let data = try await self.get(.session, cookies: cookies)
        return try MeliousUsageCore.decodeSession(data, now: now)
    }

    private enum Endpoint: String {
        case session = "auth/session/me"
        case subscription = "billing/subscription"
        case estimate = "billing/subscription/token-estimate"
    }

    private func get(_ endpoint: Endpoint, cookies: [HTTPCookie]) async throws -> Data {
        let headers = Self.cookieHeaders(cookies)
        // A user may disconnect or switch accounts while the previous GET is in flight.
        if endpoint != .session, Self.cookieHeaders(await self.loadCookies()) != headers {
            throw ProviderErrorState.authNeeded
        }
        let url = URL(string: "https://api.melious.ai/v1/")!.appendingPathComponent(endpoint.rawValue)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        request.allHTTPHeaderFields = headers
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("https://melious.ai", forHTTPHeaderField: "Origin")
        let (data, response) = try await self.transport(request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderErrorState.networkError("Melious returned no HTTP response.")
        }
        switch http.statusCode {
        case 200...299: return data
        case 401, 403: throw ProviderErrorState.tokenExpired
        case 404 where endpoint == .session: throw ProviderErrorState.authNeeded
        case 429:
            throw ProviderErrorState.rateLimited("Melious usage is rate limited.", retryAfter: http.retryAfterTimeInterval)
        default:
            throw ProviderErrorState.endpointError("Melious usage request failed (HTTP \(http.statusCode)).")
        }
    }

    private static func cookieHeaders(_ cookies: [HTTPCookie]) -> [String: String] {
        HTTPCookie.requestHeaderFields(with: cookies.sorted { $0.name < $1.name })
    }

    /// The Cookie header may only travel to the fixed dashboard endpoints above.
    private static let http: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
