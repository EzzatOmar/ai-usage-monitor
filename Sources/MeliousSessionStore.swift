import Foundation
import WebKit

/// The login sheet is ephemeral. Only validated Melious API cookies enter this app's dedicated store.
@MainActor
final class MeliousSessionStore {
    static let shared = MeliousSessionStore()

    private lazy var storage = WKWebsiteDataStore(
        forIdentifier: UUID(uuidString: "576C7C66-36D0-4D78-BC9C-84A3D2B9E793")!
    )

    init(storage: WKWebsiteDataStore? = nil) {
        if let storage { self.storage = storage }
    }

    func cookies() async -> [HTTPCookie] {
        guard AuthStore.meliousConnected else { return [] }
        let cookies = await self.storedCookies()
        guard AuthStore.meliousConnected else { return [] }
        return Self.apiCookies(cookies, now: Date())
    }

    func connect(from login: WKWebsiteDataStore, client: MeliousClient = MeliousClient()) async throws {
        let cookies = Self.apiCookies(await login.httpCookieStore.allCookies(), now: Date())
        _ = try await client.session(cookies: cookies, now: Date())
        try Task.checkCancellation()
        await self.disconnect()
        for cookie in cookies {
            await self.storage.httpCookieStore.setCookie(cookie)
        }
        AuthStore.meliousConnected = true
    }

    func disconnect() async {
        AuthStore.meliousConnected = false
        for cookie in await self.storedCookies() {
            await self.storage.httpCookieStore.deleteCookie(cookie)
        }
    }

    /// With no web view attached, WebKit can return an empty in-memory jar on cold start.
    private func storedCookies() async -> [HTTPCookie] {
        _ = await self.storage.dataRecords(ofTypes: [WKWebsiteDataTypeCookies])
        return await self.storage.httpCookieStore.allCookies()
    }

    /// Exclude identity-provider cookies and anything outside the common path of all three GETs.
    nonisolated static func apiCookies(_ cookies: [HTTPCookie], now: Date) -> [HTTPCookie] {
        cookies.filter {
            [".melious.ai", "api.melious.ai", ".api.melious.ai"].contains($0.domain.lowercased())
                && ["/", "/v1", "/v1/"].contains($0.path)
                && $0.isSecure && $0.isHTTPOnly && $0.name != "melious_vault"
                && ($0.expiresDate ?? .distantFuture) > now
                && !$0.value.isEmpty
        }
    }
}
