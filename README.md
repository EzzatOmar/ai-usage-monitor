# AI Usage Monitor

A native SwiftUI macOS menu bar app that shows remaining subscription usage for your AI coding tools in one place:

- Claude
- Gemini
- Codex
- Cerebras
- Kimi
- Minimax
- Z.AI
- QwenCloud
- Cursor
- OpenCode Go
- Command Code
- Melious

Tiny footprint: ~27 MB RAM, refreshes every 5 minutes.

![Screenshot](docs/screenshot.png)

| CPU | Memory |
|-----|--------|
| ![CPU Usage](docs/cpu-usage.png) | ![Memory Usage](docs/mem-usage.png) |

## Install

Download the latest `.dmg` from [Releases](../../releases/latest), open it, and drag **AI Usage Monitor** to Applications. No build or clone required.

> **Note:** The app is not code-signed. macOS will block it on first launch.
>
> ![macOS security warning](docs/security.png)
>
> To allow it, go to **System Settings > Privacy & Security** and click **Open Anyway**.
>
> ![Open Anyway in Privacy & Security settings](docs/security-permission.png)

## What it does

- Runs as a `MenuBarExtra` app with a compact SwiftUI panel.
- Shows only activated providers in the usage panel; provider toggles, API keys, and update checks live in Settings.
- Polls every 5 minutes.
- Uses direct provider APIs as the primary path (no interactive CLI scraping).
- Shows remaining quota %, reset timing, and provider-specific error badges.
- Reuses the default OpenAI/Codex auth context from `$CODEX_HOME` or `~/.codex`, and local Gemini auth where available.
- Supports multiple named OpenAI accounts; additional browser logins are isolated in app-managed auth folders.
- Supports Claude auth from the macOS keychain, local credential files,
  `CLAUDE_CODE_OAUTH_TOKEN`, or legacy `CLAUDE_ACCESS_TOKEN`.
- Includes Z.AI provider support via a pasted API key or env keys (`ZAI_API_KEY`, `ZAI_KEY`, `ZHIPU_API_KEY`, `ZHIPUAI_API_KEY`).
- Includes Kimi Code provider support via a pasted API key, `KIMI_KEY`, `KIMI_API_KEY`, `KIMI_CODE_API_KEY`, or `ANTHROPIC_API_KEY` (when `ANTHROPIC_BASE_URL` points to `api.kimi.com/coding`).
- Includes Minimax provider support via a pasted API key.
- Includes QwenCloud Token Plan Individual API-key support via pasted `sk-sp-*` credentials, `QWEN_API_KEY`, `BAILIAN_TOKEN_PLAN_API_KEY`, or `~/.qwen/settings.json`.
- Validates QwenCloud Individual keys with the free `/models` endpoint. QwenCloud currently exposes no API-key-authenticated endpoint for its 5-hour/7-day quota values.
- Includes Cursor Individual usage by reusing the session already stored by the signed-in Cursor app. `CURSOR_SESSION_TOKEN` is available as a manual override.
- Reads Cursor's dashboard usage endpoints without making model requests or requiring an Admin API key.
- Includes OpenCode Go's 5-hour, weekly, and monthly quotas via its read-only usage API. Uses a pasted key, `OPENCODE_GO_API_KEY`, or existing local OpenCode Go auth.
- Includes Command Code's 5-hour, weekly, and monthly subscription credits via its read-only billing APIs. Uses a pasted key, `COMMAND_CODE_API_KEY`, or the local Command Code login.
- Shows Melious energy and the next refill, concurrent requests and any daily allowance, or a pay-as-you-go credit balance.

## Build

```bash
swift build
```

## Run

```bash
swift run AIUsageMonitor
```

## Tests

```bash
swift test
```

## DMG packaging

```bash
./Scripts/build_dmg.sh
```

This produces `dist/AIUsageMonitor-<version>.dmg` and an identical
`dist/AIUsageMonitor.dmg` alias. The release workflow publishes both; the website
uses GitHub's `/releases/latest/download/AIUsageMonitor.dmg` URL so downloads
follow the latest release automatically, without a website version update.

## Notes

- Endpoints used are not all public/stable and may evolve.
- When local credentials are missing or expired, the app reports `Auth needed` or `Token expired` without launching intrusive auth flows.
- Claude reads auth from the native macOS keychain. Make sure you have already authenticated with Claude Code (`claude` in Terminal) before using this app.
- The first OpenAI account uses the normal Codex auth path. Add and name more OpenAI accounts in Settings, then click Login for each one.
- Additional OpenAI OAuth files live under `~/Library/Application Support/AIUsageMonitor/OpenAIAccounts/`; refresh is automatic, while invalidated credentials require an explicit Login again.
- When Z.AI shows `Auth needed`, open Settings, click `Set key`, and paste your API key.
- Z.AI uses quota/usage monitor endpoints on `api.z.ai` to show usage when key auth is valid.
- When QwenCloud shows `Auth needed`, open Settings and click `Set key` to add the subscription's `sk-sp-*` key. The app can also discover `BAILIAN_TOKEN_PLAN_API_KEY` from `~/.qwen/settings.json`.
- QwenCloud API-key validation uses only `GET /compatible-mode/v1/models` and consumes no inference credits. Since QwenCloud provides no API-key-authenticated quota endpoint, the app reports that limitation instead of making an inference request or showing fabricated quota data.
- Cursor reads `cursorAuth/accessToken` from the local read-only `state.vscdb` used by Cursor and Cursor Nightly, with Cursor Agent `auth.json` files as fallbacks. The token is never copied into app storage or logged.
- Cursor shows the monthly API pool as its primary window and Auto/Composer as its secondary window. It first calls `/api/dashboard/get-current-period-usage`, then falls back to `/api/usage-summary`.
- Cursor's dashboard endpoints are undocumented and may change. A rejected or expired session is surfaced with instructions to sign into Cursor again.
- For OpenCode Go, open **Settings → OpenCode Go → Set key** and paste the API key associated with your Go subscription. Alternatively, connect Go in OpenCode; the app reads the `opencode-go` API entry in `$XDG_DATA_HOME/opencode/auth.json` (default `~/.local/share/opencode/auth.json`) without modifying it.
- OpenCode Go uses `GET https://opencode.ai/zen/go/v1/usage` with bearer-key authentication; it never makes inference requests. All three reset timestamps come from the server, including the subscription-month reset. The tightest of Go's three windows contributes to the menu-bar percentage.
- Removing the saved Go key falls back to environment/local credentials. Disable the provider to stop polling. A Zen-only key without an active Go subscription cannot return Go usage.
- For Command Code, open **Settings → Command Code → Set key**, or sign in with `cmd auth login` so the app can read the top-level `apiKey` from `~/.commandcode/auth.json`. `COMMAND_CODE_API_KEY` is also supported. Local auth is never modified; removing a saved key falls back to environment/local auth.
- Command Code uses bearer-authenticated `GET /alpha/whoami`, `/alpha/billing/credits`, and `/alpha/billing/subscriptions` on `api.commandcode.ai`, scoped to the key's organization when applicable. It never calls an inference endpoint. The short window is **5 hours, not daily**; reset dates come from the server, and the tightest of the three windows contributes to the menu-bar percentage.
- Command Code percentages cover **included subscription credits only**. Extra purchased/free credits can allow continued use even when a subscription window is exhausted. Monthly allowances follow the official CLI 1.58.0 catalog (Go, GOAT, legacy/current Pro, Max 10×/20×, Teams Pro); unknown/custom/pay-as-you-go or inactive plans display an explicit error instead of a guessed percentage. These alpha endpoints and plan allowances may change upstream.
- For [Melious](https://melious.ai/), go to **Settings → Melious → Sign in**, complete sign-in in the app, then choose **Connect**. If the identity provider blocks embedded sign-in, try Melious’s email link option. The app saves the Melious session in its own WebKit store. The trash button disconnects it locally and clears cached usage. Turning off the toggle just stops polling.
- Melious checks the same read-only endpoints as the [subscription dashboard](https://melious.ai/account/subscription). These endpoints are undocumented and may change. The app never sends a model request. The [Melious CLI removed usage reporting](https://melious.ai/docs/cli/migration).
- [Energy](https://melious.ai/docs/concepts/energy) refills in steps. The countdown shows the next refill. On concurrency plans, the row shows running requests at the last poll and any daily quota, which resets at midnight UTC. Only energy and daily allowances contribute a percentage to the menu title. Accounts without a subscription show available euro credits.
