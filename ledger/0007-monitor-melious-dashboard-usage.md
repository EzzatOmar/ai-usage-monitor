# 0007 - monitor Melious through an isolated dashboard session

- Date: 2026-12-19
- Status: Active
- Task: [A7](../tasks/a/A7.md)
- Supersedes: `None`

## Context

The public Melious API documents inference and model discovery. Melious removed CLI usage reporting in v0.2.0. Its subscription dashboard uses a web session and distinguishes incremental energy refills from concurrency limits. A daily request allowance is optional on concurrency plans.

## Decision

We will connect Melious only through an explicit Settings action. The sign-in sheet uses a temporary WebKit store. Connect validates the session, then retains only eligible Melious API cookies in a separate app-owned WebKit store. UserDefaults holds a connection flag.

We will read `GET /v1/auth/session/me` on `api.melious.ai`, then `GET /v1/billing/subscription` for subscribers and `GET /v1/billing/subscription/token-estimate` only for concurrency plans. A pure core maps energy or a daily request allowance into a primary window. Concurrent request counts and euro balances appear as text only.

## Architectural constraints

- Never import a browser profile, request an inference, log credentials or expose arbitrary server errors. Send cookies only over HTTPS to the fixed API host and refuse redirects.
- Keep sign-in separate from refresh. A canceled or rejected sign-in preserves the current connection. Disconnect removes this app's copy of the session.
- A session change invalidates both visible and cached results. Ignore late responses from the previous session. Transient errors within a session retain last-good data.
- Use server balances and caps. Show the next energy increment separately from a full reset. Daily request limits reset at midnight UTC.

## Consequences

- Users can monitor a subscription without spending model quota. Web sign-in grants broader account access than a dedicated usage credential would.
- These endpoints are undocumented and may change. Embedded sign-in may restrict identity providers. Users can choose email sign-in or reconnect after expiry.

## Alternatives rejected

- A CLI API key has no verified account usage contract.
- Model discovery reports per-path throttling. Local token counts cannot recover the current energy balance or active requests.

## Evidence

- [A7 research and verification](../tasks/a/A7.md)
- [Melious CLI migration](https://melious.ai/docs/cli/migration)
- [Energy](https://melious.ai/docs/concepts/energy) and [rate limits](https://melious.ai/docs/concepts/rate-limits)
- [First-party subscription client](https://cdn.melious.ai/_app-frontend/immutable/nodes/46.DfA4GbIF.js)
