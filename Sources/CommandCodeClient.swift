import Foundation

/// Effectful shell for Command Code's read-only CLI billing endpoints. No inference requests.
struct CommandCodeClient: ProviderClient {
    let providerID: ProviderID = .commandCode
    private let loadAPIKey: @Sendable () -> String?
    private let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)

    init(
        loadAPIKey: @escaping @Sendable () -> String? = { Self.discoverAPIKey() },
        transport: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
            try await URLSession.shared.data(for: $0)
        }
    ) {
        self.loadAPIKey = loadAPIKey
        self.transport = transport
    }

    func fetchUsage(now: Date, mode _: UsageRefreshMode) async -> ProviderUsageResult {
        guard let key = self.loadAPIKey()?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else {
            return ProviderUsageResult(provider: self.providerID, lastUpdated: now, errorState: .authNeeded)
        }
        do {
            let account = try await self.request(path: "/alpha/whoami", key: key)
            let orgID = try CommandCodeUsageCore.decodeOrganizationID(account)
            async let credits = self.request(path: "/alpha/billing/credits", key: key, orgID: orgID)
            async let subscription = self.request(path: "/alpha/billing/subscriptions", key: key, orgID: orgID)
            return try await CommandCodeUsageCore.decodeUsage(credits: credits, subscription: subscription, now: now)
        } catch let error as ProviderErrorState {
            return ProviderUsageResult(provider: self.providerID, lastUpdated: now, errorState: error)
        } catch {
            return ProviderUsageResult(
                provider: self.providerID, lastUpdated: now,
                errorState: .networkError("Could not reach Command Code. Check your connection and try again.")
            )
        }
    }

    private func request(path: String, key: String, orgID: String? = nil) async throws -> Data {
        var url = URLComponents(string: "https://api.commandcode.ai")!
        url.path = path
        if let orgID { url.queryItems = [URLQueryItem(name: "orgId", value: orgID)] }
        var request = URLRequest(url: url.url!)
        request.httpMethod = "GET"
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("AIUsageMonitor", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await self.transport(request)
        guard let http = response as? HTTPURLResponse else {
            throw ProviderErrorState.networkError("Command Code returned no HTTP response.")
        }
        switch http.statusCode {
        case 200...299: return data
        case 401, 403: throw ProviderErrorState.tokenExpired
        case 429:
            throw ProviderErrorState.rateLimited("Command Code usage API is rate limited.", retryAfter: http.retryAfterTimeInterval)
        default:
            throw ProviderErrorState.endpointError("Command Code usage request failed (HTTP \(http.statusCode)).")
        }
    }

    static func discoverAPIKey() -> String? {
        let environment = ProcessInfo.processInfo.environment
        if let key = CommandCodeUsageCore.selectAPIKey(
            stored: AuthStore.loadCommandCodeAPIKey(), environment: environment["COMMAND_CODE_API_KEY"], authData: nil
        ) { return key }
        return CommandCodeUsageCore.selectAPIKey(
            stored: nil, environment: nil, authData: try? Data(contentsOf: LocalPaths.commandCodeAuthPath())
        )
    }
}
