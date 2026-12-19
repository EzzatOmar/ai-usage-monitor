import XCTest
@testable import AIUsageMonitor

private struct StubClient: ProviderClient {
    let providerID: ProviderID
    let responses: [ProviderUsageResult]
    let onFetch: (@Sendable () async -> Void)?

    init(providerID: ProviderID, responses: [ProviderUsageResult], onFetch: (@Sendable () async -> Void)? = nil) {
        self.providerID = providerID
        self.responses = responses
        self.onFetch = onFetch
    }

    var clientID: ProviderClientID {
        self.responses.first?.id ?? ProviderClientID(provider: self.providerID)
    }

    func fetchUsage(now: Date, mode _: UsageRefreshMode) async -> ProviderUsageResult {
        await self.onFetch?()
        if self.responses.count <= 1 {
            return self.responses.first ?? ProviderUsageResult(provider: self.providerID, lastUpdated: now)
        }

        let index = min(FetchCounter.nextIndex(for: self.providerID), self.responses.count - 1)
        return self.responses[index]
    }
}

private enum FetchCounter {
    static let lock = NSLock()
    static var values: [ProviderID: Int] = [:]

    static func nextIndex(for providerID: ProviderID) -> Int {
        self.lock.lock()
        defer { self.lock.unlock() }
        let current = self.values[providerID, default: 0]
        self.values[providerID] = current + 1
        return current
    }

    static func reset() {
        self.lock.lock()
        self.values = [:]
        self.lock.unlock()
    }
}

final class UsageStoreTests: XCTestCase {
    override func setUp() {
        super.setUp()
        FetchCounter.reset()
    }

    func test_storePublishesResultsForAllProviders() async {
        let now = Date()
        let store = UsageStore(clients: [
            StubClient(providerID: .claude, responses: [ProviderUsageResult(provider: .claude, primaryWindow: UsageWindow(usedPercent: 10, resetAt: now, windowSeconds: 18000), secondaryWindow: nil, accountLabel: nil, lastUpdated: now, errorState: nil, isStale: false)]),
            StubClient(providerID: .codex, responses: [ProviderUsageResult(provider: .codex, primaryWindow: UsageWindow(usedPercent: 20, resetAt: now, windowSeconds: 18000), secondaryWindow: nil, accountLabel: nil, lastUpdated: now, errorState: nil, isStale: false)]),
            StubClient(providerID: .gemini, responses: [ProviderUsageResult(provider: .gemini, primaryWindow: UsageWindow(usedPercent: 30, resetAt: now, windowSeconds: 86400), secondaryWindow: nil, accountLabel: nil, lastUpdated: now, errorState: nil, isStale: false)]),
        ], pollIntervalSeconds: 3600)

        await store.refreshNow()
        let stream = await store.updates()
        var latest: UsageSnapshot?
        for await value in stream {
            latest = value
            break
        }
        XCTAssertEqual(latest?.results.count, 3)
    }

    func test_storeRetriesScheduledRefreshOnRateLimit() async {
        let now = Date()
        let fetches = LockedInt()
        let sleeps = LockedInt()
        let store = UsageStore(
            clients: [
                StubClient(providerID: .codex, responses: [
                    ProviderUsageResult(provider: .codex, lastUpdated: now, errorState: .rateLimited("HTTP 429", retryAfter: 1), isStale: false),
                    ProviderUsageResult(provider: .codex, primaryWindow: UsageWindow(usedPercent: 25, resetAt: now, windowSeconds: 18000), lastUpdated: now, errorState: nil, isStale: false),
                ], onFetch: { fetches.increment() }),
            ],
            pollIntervalSeconds: 3600,
            retrySleep: { _ in sleeps.increment() }
        )

        await store.start()
        try? await Task.sleep(nanoseconds: 50_000_000)
        await store.stop()
        let snapshot = await firstSnapshot(from: store)

        XCTAssertEqual(fetches.value, 2)
        XCTAssertEqual(sleeps.value, 1)
        XCTAssertNil(snapshot.results.first?.errorState)
    }

    func test_manualRefreshDoesNotRetryOnRateLimit() async {
        let now = Date()
        let fetches = LockedInt()
        let sleeps = LockedInt()
        let store = UsageStore(
            clients: [
                StubClient(providerID: .codex, responses: [
                    ProviderUsageResult(provider: .codex, lastUpdated: now, errorState: .rateLimited("HTTP 429", retryAfter: 1), isStale: false),
                    ProviderUsageResult(provider: .codex, primaryWindow: UsageWindow(usedPercent: 25, resetAt: now, windowSeconds: 18000), lastUpdated: now, errorState: nil, isStale: false),
                ], onFetch: { fetches.increment() }),
            ],
            pollIntervalSeconds: 3600,
            retrySleep: { _ in sleeps.increment() }
        )

        await store.refreshNow()
        let snapshot = await firstSnapshot(from: store)

        XCTAssertEqual(fetches.value, 1)
        XCTAssertEqual(sleeps.value, 0)
        XCTAssertTrue(snapshot.results.first?.errorState?.isRateLimited == true)
    }

    func test_dynamicOpenAIClientsPublishAndPruneIndependentAccountResults() async {
        let now = Date()
        let personal = StubClient(
            providerID: .codex,
            responses: [ProviderUsageResult(
                provider: .codex,
                accountID: "personal",
                primaryWindow: UsageWindow(usedPercent: 10, resetAt: nil, windowSeconds: 18_000),
                lastUpdated: now
            )]
        )
        let work = StubClient(
            providerID: .codex,
            responses: [ProviderUsageResult(
                provider: .codex,
                accountID: "work",
                primaryWindow: UsageWindow(usedPercent: 20, resetAt: nil, windowSeconds: 18_000),
                lastUpdated: now
            )]
        )
        let holder = DynamicClientHolder([personal, work])
        let store = UsageStore(
            clients: [],
            dynamicClients: { holder.clients },
            pollIntervalSeconds: 3_600
        )

        await store.refreshNow()
        var snapshot = await firstSnapshot(from: store)
        XCTAssertEqual(Set(snapshot.results.map(\.accountID)), Set(["personal", "work"]))

        holder.clients = [work]
        await store.refreshNow()
        snapshot = await firstSnapshot(from: store)
        XCTAssertEqual(snapshot.results.map(\.accountID), ["work"])
    }

    func test_qwenCloudUsesLastKnownWindowsWhenAuthenticationFails() async {
        let now = Date()
        let primary = UsageWindow(usedPercent: 20, resetAt: now.addingTimeInterval(3600), windowSeconds: 18_000)
        let secondary = UsageWindow(usedPercent: 40, resetAt: now.addingTimeInterval(86_400), windowSeconds: 604_800)
        let store = UsageStore(
            clients: [
                StubClient(providerID: .qwenCloud, responses: [
                    ProviderUsageResult(
                        provider: .qwenCloud,
                        primaryWindow: primary,
                        secondaryWindow: secondary,
                        lastUpdated: now
                    ),
                    ProviderUsageResult(
                        provider: .qwenCloud,
                        lastUpdated: now.addingTimeInterval(60),
                        errorState: .authNeeded
                    ),
                ]),
            ],
            pollIntervalSeconds: 3600
        )

        await store.refreshNow()
        await store.refreshNow()
        let snapshot = await firstSnapshot(from: store)
        let result = snapshot.results.first

        XCTAssertEqual(result?.primaryWindow, primary)
        XCTAssertEqual(result?.secondaryWindow, secondary)
        XCTAssertEqual(result?.errorState, .authNeeded)
        XCTAssertTrue(result?.isStale == true)
    }

    func test_meliousFailureKeepsStaleUsageUntilDisconnectRefreshesOnlyMelious() async {
        self.enableMeliousForTest()
        let now = Date()
        let energy = UsageWindow(usedPercent: 70, resetAt: now.addingTimeInterval(300), windowSeconds: nil)
        let good = ProviderUsageResult(provider: .melious, primaryWindow: energy, accountLabel: "30 / 100 energy", lastUpdated: now)
        let failure = ProviderUsageResult(provider: .melious, lastUpdated: now.addingTimeInterval(60), errorState: .networkError("Offline"))
        let disconnected = ProviderUsageResult(provider: .melious, lastUpdated: now.addingTimeInterval(90), errorState: .authNeeded)
        let other = ProviderUsageResult(provider: .codex, accountID: "work", lastUpdated: now)
        let otherFetches = LockedInt()
        let store = UsageStore(clients: [
            StubClient(providerID: .melious, responses: [good, failure, disconnected]),
            StubClient(providerID: .codex, responses: [other], onFetch: { otherFetches.increment() }),
        ])

        await store.refreshNow()
        await store.refreshNow()
        var updates = await store.updates().makeAsyncIterator()
        let stale = await updates.next()?.results.first { $0.provider == .melious }
        XCTAssertEqual(stale?.primaryWindow, energy)
        XCTAssertEqual(stale?.accountLabel, good.accountLabel)
        XCTAssertEqual(stale?.lastUpdated, now)
        XCTAssertEqual(stale?.errorState, failure.errorState)
        XCTAssertEqual(stale?.isStale, true)

        await store.sessionChanged(for: .melious)
        let cleared = await updates.next()
        XCTAssertEqual(cleared?.results, [other])
        let final = await firstSnapshot(from: store)
        XCTAssertEqual(final.results.first { $0.provider == .melious }, disconnected)
        XCTAssertEqual(final.results.first { $0.provider == .codex }, other)
        XCTAssertEqual(otherFetches.value, 2)
    }

    func test_replacedMeliousSessionIgnoresOldInFlightResponse() async {
        self.enableMeliousForTest()
        let started = expectation(description: "Old session fetch started")
        let gate = AsyncStream<Void>.makeStream()
        let old = ProviderUsageResult(provider: .melious, accountLabel: "Old credits", lastUpdated: Date())
        let replacement = ProviderUsageResult(provider: .melious, accountLabel: "New credits", lastUpdated: Date())
        let holder = DynamicClientHolder([StubClient(providerID: .melious, responses: [old], onFetch: {
            started.fulfill()
            for await _ in gate.stream {}
        })])
        let store = UsageStore(clients: [], dynamicClients: { holder.clients })
        async let previousFetch: Void = store.refreshNow()
        await fulfillment(of: [started], timeout: 3)
        let failure = ProviderUsageResult(provider: .melious, lastUpdated: Date(), errorState: .networkError("Offline"))
        holder.clients = [StubClient(providerID: .melious, responses: [replacement, failure])]
        await store.sessionChanged(for: .melious)
        var updates = await store.updates().makeAsyncIterator()
        let pending = await updates.next()
        XCTAssertEqual(pending?.results, [replacement])
        XCTAssertEqual(pending?.isRefreshing, true)

        gate.continuation.finish()
        await previousFetch
        let completed = await updates.next()
        XCTAssertEqual(completed?.results, [replacement])
        XCTAssertEqual(completed?.isRefreshing, false)

        await store.refreshNow()
        let stale = await firstSnapshot(from: store).results.first
        XCTAssertEqual(stale?.accountLabel, replacement.accountLabel)
        XCTAssertEqual(stale?.isStale, true)
    }

    private func enableMeliousForTest() {
        guard !AuthStore.isProviderEnabled(.melious) else { return }
        AuthStore.setProviderEnabled(.melious, true)
        addTeardownBlock { AuthStore.setProviderEnabled(.melious, false) }
    }

    func test_openCodeGoPreservesAllThreeWindowsOnFailureAndRecovers() async {
        await self.verifyThreeWindowRecovery(provider: .openCodeGo)
    }

    func test_commandCodePreservesAllThreeWindowsOnFailureAndRecovers() async {
        await self.verifyThreeWindowRecovery(provider: .commandCode)
    }

    private func verifyThreeWindowRecovery(provider: ProviderID) async {
        let enabled = AuthStore.isProviderEnabled(provider)
        AuthStore.setProviderEnabled(provider, true)
        defer { AuthStore.setProviderEnabled(provider, enabled) }
        let now = Date()
        let good = ProviderUsageResult(
            provider: provider,
            primaryWindow: UsageWindow(usedPercent: 10, resetAt: now, windowSeconds: 18_000),
            secondaryWindow: UsageWindow(usedPercent: 20, resetAt: now, windowSeconds: 604_800),
            tertiaryWindow: UsageWindow(usedPercent: 80, resetAt: now, windowSeconds: nil),
            lastUpdated: now
        )
        let store = UsageStore(clients: [StubClient(providerID: provider, responses: [
            good,
            ProviderUsageResult(provider: provider, lastUpdated: now.addingTimeInterval(60), errorState: .tokenExpired),
            good,
        ])])
        await store.refreshNow()
        await store.refreshNow()
        let stale = await firstSnapshot(from: store).results.first
        XCTAssertEqual(stale?.primaryWindow, good.primaryWindow)
        XCTAssertEqual(stale?.secondaryWindow, good.secondaryWindow)
        XCTAssertEqual(stale?.tertiaryWindow, good.tertiaryWindow)
        XCTAssertEqual(stale?.lastUpdated, now)
        XCTAssertEqual(stale?.errorState, .tokenExpired)
        XCTAssertEqual(stale?.isStale, true)
        await store.refreshNow()
        let recovered = await firstSnapshot(from: store).results.first
        XCTAssertEqual(recovered, good)
    }

    private func firstSnapshot(from store: UsageStore) async -> UsageSnapshot {
        let stream = await store.updates()
        for await value in stream {
            if !value.isRefreshing {
                return value
            }
        }
        return .empty
    }
}

private final class DynamicClientHolder: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [any ProviderClient]

    init(_ clients: [any ProviderClient]) {
        self.storage = clients
    }

    var clients: [any ProviderClient] {
        get {
            self.lock.lock()
            defer { self.lock.unlock() }
            return self.storage
        }
        set {
            self.lock.lock()
            self.storage = newValue
            self.lock.unlock()
        }
    }
}

private final class LockedInt: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0

    var value: Int {
        self.lock.lock()
        defer { self.lock.unlock() }
        return self.storage
    }

    func increment() {
        self.lock.lock()
        self.storage += 1
        self.lock.unlock()
    }
}
