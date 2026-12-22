---
name: mobile-backend
description: 'Wire a mobile APK to its backend: REST/GraphQL API, auth/JWT, offline-first sync, Room/Retrofit/OkHttp, Firebase, Supabase, push, security rules and crash reporting. Triggers: mobile api, app backend, firebase, supabase.'
---

# Mobile Backend

VPN-persona skill for the server side and data layer behind a mobile APK. Pairs with
`mobile-frontend` (UI client and build) and `mobile-ui-ux` (states, onboarding, error UX).
Sources and licenses: `references/SOURCES.md`.

## When to use

- Choose or wire the backend for a mobile app: Firebase, Supabase, or a self-hosted API.
- Define the API contract, auth/token handling, offline-first sync, push notifications.
- Review security rules, RLS policies, token storage, or the Android data/network layer.
- Debug "app works on Wi-Fi but not offline", "token expires and nothing refreshes", or
  "any user can read another user's data".

## Backend choice matrix

| Need | Default | Read first |
|---|---|---|
| Fastest serverless app backend: auth, synced document/relational DB, push, crash reports, remote flags | **Firebase** (Auth, Firestore or SQL Connect, FCM, Crashlytics, Remote Config, App Check) | `references/firebase.md` |
| Relational Postgres with SQL, RLS, storage, realtime, edge functions, self-hostable | **Supabase** (Postgres + Auth + Storage + Edge Functions + CLI/MCP) | `references/supabase.md` |
| Full control, existing services, custom protocol, strict data residency | **Self-hosted API** (REST/GraphQL behind TLS reverse proxy) | `references/mobile-api-contract.md`, `networking` skill |
| Existing app code | Detect from the repo (`google-services.json`, `firebase.json`, `supabase/`, `openapi.*`, Retrofit interfaces) | never assume |

## Mobile API contract (non-negotiable basics)

1. **Version and shape**: `/v1/...` prefix, stable JSON envelope, typed errors
   (`{ code, message, details }`) — client switches on `code`, never parses message text.
2. **Auth**: short-lived access token (JWT) + rotating refresh token; server validates
   signature, audience, issuer, expiry, and scopes. Never trust client-supplied role/uid/price.
3. **Token storage on device**: Android Keystore / EncryptedSharedPreferences (iOS Keychain);
   never plain SharedPreferences, logs, or config files. Logout revokes refresh tokens and
   clears cached user data.
4. **Secrets**: API secrets and service keys never ship inside the APK; client config only
   contains public identifiers (project id, public/publishable key, App Check).
5. **Pagination, retries, idempotency**: cursor pagination, timeout + exponential backoff with
   jitter, idempotency key for create/pay operations, ETag/If-None-Match where useful.
6. **Push and deep links**: FCM token lifecycle (refresh + logout unregister), notification
   channels, verified App Links (`assetlinks.json`), cold-start routing from payload.
7. **Security baseline**: server-side authorization on every object (BOLA/IDOR is the #1 API
   risk), rate limiting, input validation, no secrets in logs, rules/RLS tests. See
   `offensive-linux-privesc`/`recon` only for authorized testing of your own endpoints.

## Client data layer (Android)

- Repository = single source of truth: expose `Flow` from Room, refresh from network into the
  DB, UI reads only the DB (or repository state).
- **Offline-first**: local read immediately, background refresh ("stale-while-revalidate");
  writes go to a local outbox marked unsynced and are pushed with WorkManager (retry,
  backoff, idempotent).
- **Room**: `@Entity` models, DAO returning `Flow<T>`, versioned migrations tested on a real
  old DB.
- **Retrofit/OkHttp**: `suspend` functions, auth interceptor that refreshes once and retries
  once, logging interceptor debug-only, timeouts, error mapping to typed failures.
- **Local-first rules**: stable IDs at creation, coupled writes in one transaction, schema
  changes via versioned migration, conflicts/tombstones defined for sync, test in airplane
  mode / after relaunch / after upgrade.

## Firebase workflow (short)

- Enable providers and deploy auth config via `npx -y firebase-tools@latest` (add
  `firebase.json` auth block; `localhost` redirect has no port).
- Always configure and deploy `firestore.rules` (referenced in `firebase.json`) even when
  using Admin SDK; audit rules for the create-vs-update bypass, authority source, type/size
  limits, and ownership checks (`references/firebase.md`).
- Firebase ID token is short-lived (1 h); refresh token is long-lived. Verify ID tokens on
  your own backend, not just in the client.
- Crashlytics / Remote Config / App Check: provision per app, keep config changes out of
  releases via Remote Config, block abusive clients with App Check.

## Supabase workflow (short)

- Verify current behavior against `https://supabase.com/changelog.md` and docs before coding —
  the API changes frequently. Append `.md` to docs URLs to fetch clean markdown.
- Enable RLS on every table in exposed schemas; policies use `TO authenticated` plus an
  ownership predicate (`(select auth.uid()) = user_id`), UPDATE needs both `USING` and `WITH
  CHECK`, views use `security_invoker = true`, never trust `user_metadata` in auth decisions,
  never expose `service_role`/secret keys in clients (`references/supabase.md`).
- Schema changes: use the project's chosen workflow (declarative schemas or `supabase
  migration new <name>` imperative migrations); never invent migration filenames.
- Verify every fix with a test query; after 2–3 failed attempts, change approach instead of
  looping.

## Verification loop

1. Rules/RLS or schema deployed and the deploy output quoted.
2. Test as anonymous, as a normal user, and as another user's record (expect deny).
3. Test offline: airplane mode, force-quit, relaunch, upgrade from an older DB.
4. Test token expiry: force-expire access token, confirm one refresh + retry, no infinite loop.
5. Quote raw output (HTTP status/body, CLI output, test result); mark unverified claims as
   unverified.

## References

| Need | File |
|---|---|
| API contract, auth, push, security checklist | `references/mobile-api-contract.md` |
| Firebase (official skill condensed + rules audit) | `references/firebase.md` |
| Supabase (official skills condensed, RLS traps) | `references/supabase.md` |
| Android Room/Retrofit/offline-first layer | `references/android-networking-data.md` |
| Source repos, stars, licenses | `references/SOURCES.md` |

## Related skills

`mobile-frontend`, `mobile-ui-ux`, `networking` (TLS/reverse proxy), `vpn-config-builder` (only
when the app carries VPN profiles), `security-reporting` (write up confirmed issues).
