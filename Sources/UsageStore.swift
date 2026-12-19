import Foundation

protocol ProviderClient: Sendable {
    var providerID: ProviderID { get }
    var clientID: ProviderClientID { get }
    func fetchUsage(now: Date, mode: UsageRefreshMode) async -> ProviderUsageResult
}

extension ProviderClient {
    var clientID: ProviderClientID {
        ProviderClientID(provider: self.providerID)
    }
}

enum UsageRefreshMode: Sendable {
    case scheduled
    case manual
    case credentialAuthorization(ProviderID)

    func allowsCredentialInteraction(for provider: ProviderID) -> Bool {
        if case .credentialAuthorization(let authorizedProvider) = self {
            return authorizedProvider == provider
        }
        return false
    }

    var isScheduled: Bool {
        if case .scheduled = self {
            return true
        }
        return false
    }
}

actor UsageStore {
    private let clients: [any ProviderClient]
    private let dynamicClients: @Sendable () -> [any ProviderClient]
    private let pollIntervalSeconds: UInt64
    private let retrySleep: @Sendable (UInt64) async -> Void
    private var pollTask: Task<Void, Never>?
    private var snapshot: UsageSnapshot = .empty
    private var continuations: [UUID: AsyncStream<UsageSnapshot>.Continuation] = [:]
    private var lastGood: [ProviderClientID: ProviderUsageResult] = [:]
    private var sessionVersions: [ProviderID: UInt] = [:]
    private var activeRefreshes = 0

    init(
        clients: [any ProviderClient],
        dynamicClients: @escaping @Sendable () -> [any ProviderClient] = { [] },
        pollIntervalSeconds: UInt64 = 300,
        retrySleep: @escaping @Sendable (UInt64) async -> Void = { nanoseconds in
            try? await Task.sleep(nanoseconds: nanoseconds)
        }
    ) {
        self.clients = clients
        self.dynamicClients = dynamicClients
        self.pollIntervalSeconds = pollIntervalSeconds
        self.retrySleep = retrySleep
    }

    deinit {
        self.pollTask?.cancel()
    }

    func updates() -> AsyncStream<UsageSnapshot> {
        AsyncStream { continuation in
            let id = UUID()
            self.continuations[id] = continuation
            continuation.yield(self.snapshot)
            continuation.onTermination = { [weak self] _ in
                let actor = self
                Task { await actor?.removeContinuation(id: id) }
            }
        }
    }

    func start() {
        guard self.pollTask == nil else { return }
        self.pollTask = Task {
            await self.refresh(mode: .scheduled)
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: self.pollIntervalSeconds * 1_000_000_000)
                await self.refresh(mode: .scheduled)
            }
        }
    }

    func stop() {
        self.pollTask?.cancel()
        self.pollTask = nil
    }

    func refreshNow() async {
        await self.refresh(mode: .manual)
    }

    func authorizeCredentials(for provider: ProviderID) async {
        await self.refresh(mode: .credentialAuthorization(provider))
    }

    /// A disconnected or replaced session must never inherit another account's stale usage.
    func sessionChanged(for provider: ProviderID) async {
        self.sessionVersions[provider, default: 0] += 1
        self.lastGood = self.lastGood.filter { $0.key.provider != provider }
        self.snapshot.results.removeAll { $0.provider == provider }
        await self.refresh(mode: .manual, only: provider)
    }

    private func removeContinuation(id: UUID) {
        self.continuations.removeValue(forKey: id)
    }

    private func refresh(mode: UsageRefreshMode, only provider: ProviderID? = nil) async {
        let versions = self.sessionVersions
        self.activeRefreshes += 1
        self.snapshot.isRefreshing = true
        self.publish()

        let now = Date()
        let availableClients = self.clients + self.dynamicClients()
        let activeClients = availableClients.filter { client in
            client.providerID == .codex || AuthStore.isProviderEnabled(client.providerID)
        }
        let activeCodexIDs = Set(
            activeClients
                .filter { $0.providerID == .codex }
                .map(\.clientID)
        )
        self.lastGood = self.lastGood.filter {
            $0.key.provider != .codex || activeCodexIDs.contains($0.key)
        }
        self.snapshot.results = self.snapshot.results.filter {
            $0.provider != .codex || activeCodexIDs.contains($0.id)
        }

        await withTaskGroup(of: ProviderUsageResult.self) { group in
            for client in activeClients where provider == nil || client.providerID == provider {
                group.addTask {
                    await self.fetchUsageWithRetry(for: client, now: now, mode: mode)
                }
            }
            
            for await result in group {
                guard versions[result.provider] == self.sessionVersions[result.provider] else { continue }
                // Determine the final result for this provider (fresh or stale fallback)
                let finalResult: ProviderUsageResult
                
                if result.errorState == nil {
                    self.lastGood[result.id] = result
                    finalResult = result
                } else if let cached = self.lastGood[result.id] {
                    finalResult = ProviderUsageResult(
                        provider: cached.provider,
                        accountID: cached.accountID,
                        primaryWindow: cached.primaryWindow,
                        secondaryWindow: cached.secondaryWindow,
                        tertiaryWindow: cached.tertiaryWindow,
                        modelWindows: cached.modelWindows,
                        accountLabel: cached.accountLabel,
                        lastUpdated: cached.lastUpdated,
                        errorState: result.errorState,
                        isStale: true
                    )
                } else {
                    finalResult = result
                }
                
                // Merge into the live snapshot so overlapping polls cannot restore a removed session.
                if let index = self.snapshot.results.firstIndex(where: { $0.id == finalResult.id }) {
                    self.snapshot.results[index] = finalResult
                } else {
                    self.snapshot.results.append(finalResult)
                }

                self.snapshot.lastUpdated = max(self.snapshot.lastUpdated ?? now, now)
                self.publish()
            }
        }

        self.activeRefreshes -= 1
        self.snapshot.isRefreshing = self.activeRefreshes > 0
        self.snapshot.lastUpdated = max(self.snapshot.lastUpdated ?? now, now)
        self.publish()
    }

    private func publish() {
        for continuation in self.continuations.values {
            continuation.yield(self.snapshot)
        }
    }

    private func fetchUsageWithRetry(for client: any ProviderClient, now: Date, mode: UsageRefreshMode) async -> ProviderUsageResult {
        let maxAttempts = mode.isScheduled ? 3 : 1
        var attempt = 0
        var lastResult = await client.fetchUsage(now: now, mode: mode)

        while attempt + 1 < maxAttempts,
              let errorState = lastResult.errorState,
              errorState.isRateLimited,
              mode.isScheduled
        {
            let backoffSeconds = errorState.retryAfter ?? min(pow(2.0, Double(attempt)), 8)
            guard backoffSeconds.isFinite, backoffSeconds < Double(UInt64.max) / 1_000_000_000 else { break }
            let nanoseconds = UInt64(max(0.25, backoffSeconds) * 1_000_000_000)
            await self.retrySleep(nanoseconds)
            attempt += 1
            lastResult = await client.fetchUsage(now: now, mode: mode)
        }

        return lastResult
    }
}
