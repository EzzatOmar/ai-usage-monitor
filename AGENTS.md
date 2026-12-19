# AI Usage Monitor - Agent Guidelines

## Build / Test Commands

```bash
swift build
swift test
swift test --filter <testName>
swift run AIUsageMonitor
./Scripts/build_dmg.sh
```

## Project Overview

Native macOS menu bar app (Swift 5.10, macOS 14+) monitoring API quota for AI providers. Polls every 5 minutes via direct APIs, reuses local auth (~/.claude, ~/.codex, ~/.gemini). See Modules/ directory for detailed guidelines.

## Module Structure

**Modules/Domain.md** - Core types (ProviderID, ProviderErrorState, UsageWindow, ProviderUsageResult, UsageSnapshot)
**Modules/Providers.md** - Provider clients implementing ProviderClient protocol
**Modules/Core.md** - UsageStore (actor), AuthStore (persistence), utilities
**Modules/UI.md** - SwiftUI views with MenuBarViewModel (MVVM pattern)
**Modules/Testing.md** - XCTest tests, stub client pattern

## Quick Reference

### Provider Client Pattern
```swift
struct XxxClient: ProviderClient {
    let providerID: ProviderID = .xxx
    func fetchUsage(now: Date) async -> ProviderUsageResult {
        do {
            let usage = try await Self.fetchUsage()
            return ProviderUsageResult(provider: .xxx, ..., errorState: nil, isStale: false)
        } catch let error as ProviderErrorState {
            return ProviderUsageResult(provider: .xxx, ..., errorState: error, isStale: false)
        } catch {
            return ProviderUsageResult(provider: .xxx, ..., errorState: .networkError(...), isStale: false)
        }
    }
}
```

### Error Handling
- Use ProviderErrorState: authNeeded, tokenExpired (401/403), endpointError, parseError, networkError
- Provider clients never throw to callers; wrap in ProviderUsageResult
- Stale results: UsageStore caches lastGood, returns with isStale=true on failure

### Async/Concurrency
- Providers: async/await with URLSession
- State: actor UsageStore for thread-safety
- UI: @MainActor with @Observable
- Parallel: withTaskGroup for concurrent provider fetching

### Date Parsing
- ISO8601: ISO8601DateFormatter with .withInternetDateTime, .withFractionalSeconds
- Fallback: .withInternetDateTime (no fractional seconds)
- Unix: Date(timeIntervalSince1970: seconds/1000.0)

### Authentication Priorities
1. Stored in AuthStore (UserDefaults/Keychain)
2. Environment variables
3. Local auth files (~/.claude, ~/.codex, ~/.gemini)
- Always trim: .trimmingCharacters(in: .whitespacesAndNewlines)
- Return nil on empty/missing

### Testing Pattern
```swift
private struct StubClient: ProviderClient {
    let providerID: ProviderID
    let response: ProviderUsageResult
    func fetchUsage(now: Date) async -> ProviderUsageResult { self.response }
}
let store = UsageStore(clients: [StubClient(...)])
```

### Adding New Provider
1. Add case to ProviderID enum (Domain.swift)
2. Create XxxClient conforming to ProviderClient (pattern above)
3. Implement fetchUsage with private nested response types
4. Add to UsageStore.clients (AIUsageMonitorApp.swift)
5. Add UI in ProviderRow (MenuBarView.swift)

### Security
- Never log tokens/keys; use Redaction.sanitize() for bearer tokens
- Keychain only via explicit opt-in (Claude)
- Validate: check exists and not empty before use

### Environment Variables
- Claude: CLAUDE_ACCESS_TOKEN
- Codex: CODEX_HOME (custom path)
- Z.AI: ZAI_API_KEY, ZAI_KEY, ZHIPU_API_KEY, ZHIPUAI_API_KEY
- Cerebras: CEREBRAS_API_KEY
- Cursor: CURSOR_SESSION_TOKEN (optional override; normally discovered from local Cursor auth)
- OpenCode Go: OPENCODE_GO_API_KEY (or local `opencode-go` API entry in `$XDG_DATA_HOME/opencode/auth.json`)
- Command Code: COMMAND_CODE_API_KEY (or top-level `apiKey` in `~/.commandcode/auth.json`)
- Access: ProcessInfo.processInfo.environment

### Provider-Specific Notes
- **Claude**: Keychain-only auth (opt-in). Token auto-expires; user must run `claude` CLI to refresh.
- **Codex/OpenAI**: Has primary (5h) and secondary (weekly) windows from `/wham/usage`. The first named account uses the default Codex path; additional named accounts use isolated app-managed OAuth folders. Refresh must persist rotated tokens, and permanent auth failure must require explicit re-login.
- **Gemini**: Uses `loadCodeAssist` + `retrieveUserQuota` APIs with OAuth refresh.
- **Z.AI**: API key stored in UserDefaults; quota from `/api/monitor/usage/quota/limit`.
- **Cerebras**: API key auth; rate limits parsed from response headers.
- **QwenCloud**: **Blocked for now.** Do not continue Token Plan Individual quota work until QwenCloud adds an API-key-authenticated usage endpoint. See `Modules/Providers.md` under “QwenCloudClient” for findings and restart criteria.
- **Cursor**: Reuse the local Cursor session from read-only `state.vscdb` or Cursor Agent `auth.json`. Query undocumented dashboard usage endpoints only, never persist/log the session, and never call an inference endpoint.
- **Command Code**: Read-only alpha whoami/credits/subscriptions APIs; 5-hour (not daily), weekly, and monthly subscription credits only. Monthly cap follows the official CLI catalog; distinguish legacy Pro from Pro v1 and never guess unknown/custom/PAYG caps. See Modules/Providers.md and ledger 0006.
- **Melious**: Explicit in-app dashboard sign-in only. Use read-only session, subscription and concurrency GETs. Keep session cookies isolated in WebKit. Energy refills incrementally. Never infer a daily cap from active slots or convert credits to a quota percentage. See Modules/Providers.md and ledger 0007.

### Debug (#if DEBUG)
- Add static decodeUsageResponse() methods for testing
- Keep internal, for manual data parsing only

### SwiftUI Conventions
- @Bindable with @Observable view models
- @MainActor for all ViewModel mutations
- ForEach(ProviderID.allCases, id: \.self) for iteration
- SecureField for credential inputs
- .controlSize(.small), .frame(width: 340), .padding(12)
- Conditional views: if model.show*Editor

### File Paths
- Home: FileManager.default.homeDirectoryForCurrentUser
- Build via LocalPaths enum static methods
- URL.appendingPathComponent() for path construction

## BASED task and decision workflow

Read `tasks/BASED.md` before making repository changes. If the user names a
BASED task, read its leaf before acting and keep that leaf current as scope,
decisions, TODOs, and verification results change. Create task leaves from
`tasks/TEMPLATE.md`; keep detailed context out of the index.

Record meaningful decisions, discoveries, blockers, scope changes, and
verification results. Do not log routine file reads or every shell command. Do
not mark acceptance criteria complete without evidence.

Read `ledger/README.md` and search `ledger/` before making or revising a
material architectural decision. Task logs record execution; ledger entries
record enduring architecture. Create accepted decisions from
`ledger/DECISION_TEMPLATE.md`, use the next permanent four-digit ID, and
supersede old decisions instead of rewriting their rationale. Compact decisions
only as explicit, reviewable work using `ledger/COMPACTION_TEMPLATE.md`.

After changing tasks or the ledger, run
`python3 scripts/validate_based.py`.
