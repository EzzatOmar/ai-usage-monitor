# 0006 - monitor Command Code subscription credits

- Date: 2026-09-19
- Status: Active
- Task: [A6](../tasks/a/A6.md)
- Supersedes: `None`

## Context

Command Code's official CLI fetches read-only alpha billing endpoints with the same API key used by its coding subscription. Its limits are 5-hour, weekly, and monthly, not daily. The API returns rolling-window caps and remaining monthly credits, but the CLI uses a versioned plan catalog for the monthly allowance. Purchased credits are exempt from subscription limits.

## Decision

We will fetch only `GET https://api.commandcode.ai/alpha/whoami`, `/alpha/billing/credits`, and `/alpha/billing/subscriptions`. Resolve the key from AuthStore, `COMMAND_CODE_API_KEY`, then the top-level `apiKey` in production `~/.commandcode/auth.json`. Scope both billing requests to `whoami.org.id` when present.

A pure `CommandCodeUsageCore` validates payloads and maps 5-hour/weekly/monthly to the existing three windows. Monthly usage is the known plan allowance minus remaining monthly credits, never total request spend or purchased/free balances. The tightest of these windows contributes to the menu title.

## Architectural constraints

- Use no inference, browser cookies, external processes, or estimated local token counts.
- Do not mutate discovered auth, read staging auth/BYOK keys, or expose response bodies or arbitrary transport errors.
- Monthly caps follow the pinned official CLI 1.58.0 catalog. Match exact normalized plan IDs, distinguishing legacy Pro from Pro v1; unknown/custom/pay-as-you-go plans require an explicit error, not a guessed percentage.
- Use server reset timestamps, with no fixed monthly duration. A not-yet-started rolling window may have no reset time.
- Keep purchased/free credits outside all displayed subscription percentages and label the result as subscription credits.
- Treat failed/incomplete quota retrieval as a provider failure so UsageStore preserves all three last-good windows as stale.

## Consequences

- Accurate monitoring for supported coding plans without consuming allowance.
- Dependency on alpha API stability and a plan catalog that needs review when upstream changes; unsupported plans fail visibly rather than silently showing wrong quota.
- Saved API keys follow the existing UserDefaults convention; discovered credentials remain read-only.

## Alternatives rejected

- Infer monthly allowance from total cost plus remaining balance: mixes purchased credits, model multipliers, and historical usage.
- One Pro cap for all plans: official CLI distinguishes legacy 30-credit Pro and current 80-credit Pro v1.
- Call the short window daily: contradicts the official API and usage-limit documentation.

## Evidence

- [A6 research, pinned distribution, and verification](../tasks/a/A6.md)
- [Official usage-limit docs](https://commandcode.ai/docs/resources/usage-limits)
- [Official CLI 1.58.0 package](https://registry.npmjs.org/command-code/-/command-code-1.58.0.tgz)
