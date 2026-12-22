# Firebase backend guide (condensed)

Condensed from [firebase/agent-skills](https://github.com/firebase/agent-skills) (Apache-2.0,
Google LLC): `firebase-auth-basics`, `firebase-firestore`, `firebase-security-rules-auditor`,
`firebase-data-connect-basics`, `firebase-crashlytics`, `firebase-remote-config-basics`.
CLI in this repo's upstream skills: `npx -y firebase-tools@latest`.

## 1. Authentication

- A user is identified by a unique `uid` across providers; properties include `uid`, `email`,
  provider info.
- Providers: email/password, federated (Google, Apple, GitHub, Microsoft, ...), phone, anonymous
  (link to permanent account later), custom auth. Google Sign-In is a good secure default.
- Tokens:
  - **ID Token**: short-lived (1 hour), JWT proving identity, used against Firebase services
    and your own backend.
  - **Refresh Token**: long-lived; exchange for new ID tokens.
- Provision via `firebase.json` `auth.providers` block and deploy; only Google Sign-In,
  anonymous, and email/password can be toggled via CLI, others via console.
- `authorizedRedirectUris`: include `http://localhost` **without a port** for local dev;
  console authorized domains use `localhost` with no scheme/port. A port causes
  `INVALID_AUTHORIZED_DOMAIN` on `firebase deploy --only auth`.
- Verify ID tokens on your own backend (signature, audience, issuer, expiry); never trust
  client claims alone for privileged actions.

## 2. Cloud Firestore

- Detect the database edition first: **Standard** vs **Enterprise / Native Mode** — their
  provisioning, SDK setup, and indexes differ.
- For any Firestore-backed app or rule change: configure `"firestore": { "rules":
  "firestore.rules" }` in `firebase.json` and deploy rules (`firebase deploy --only
  firestore:rules`), **even when server routes use the Admin SDK**.
- Authoring rules: if a rules-author helper/subagent is available, use it; otherwise follow
  the create/update validation checklist below.
- Read the platform-specific SDK usage reference before writing code (Android, iOS, Flutter,
  Web).
- Use the official docs markdown trick: append `.md` to a Firebase docs URL; index at
  `https://firebase.google.com/docs/firestore/llms.txt`.

### Security rules audit checklist (red-team pass)

1. **Update bypass**: compare `create` and `update`. Can a user create a valid doc and then
   update it into an invalid/malicious state (role change, size overflow, type corruption)?
2. **Authority source**: is a sensitive field (`role`, `isAdmin`, `ownerId`) trusted from
   `request.resource.data` (user-controlled)? It must come from `request.auth` / server state.
3. **Business logic fit**: do the rules support the app purpose without forcing insecure
   workarounds?
4. **Resource exhaustion**: string length and array size limits present?
5. **Type safety**: fields checked with `is string`, `is int`, `is timestamp`, etc.
6. **Field-level vs identity-level**: `hasOnly()` / `diff()` restrict *which* fields, not
   *who* — ownership check (`resource.data.uid == request.auth.uid`) is still required.
7. **Admin bootstrap**: a hardcoded admin email is acceptable only with
   `email_verified == true` and no self-escalation path.

Scoring 1–5 (1 critical leak/escalation/validation bypass → 5 secure comprehensive
validation). Return `{ score, summary, findings[] }` with severity and fix per finding.

## 3. SQL Connect (formerly Data Connect)

- Managed PostgreSQL with GraphQL schema, auto-generated queries/mutations, type-safe SDKs.
- Project layout: `dataconnect/dataconnect.yaml`, `schema/schema.gql` (types with `@table`),
  `connector/queries.gql` and `mutations.gql` (authorized operations).
- Validate with the Firebase CLI/SDK tools; deploy schema/connectors before client SDK tests.
- Data Connect was renamed **Firebase SQL Connect**; instructions using the old name apply.

## 4. Crashlytics

- Requires a Firebase project + an app (Android/iOS/Web). Provision via the CLI/console,
  add the Crashlytics SDK, record non-fatal errors alongside crashes.
- Read reports with the Firebase CLI (`crashlytics:reports:list`, `crashlytics:issues:get`,
  etc.) or the Firebase MCP server.

## 5. Remote Config

- Cloud template changes behavior/appearance without a store release; Android/iOS SDKs.
- Fetch strategies: fetch-and-activate on start vs next-launch, minimum fetch interval,
  real-time listener when needed.
- Manage templates via CLI (`remoteconfig:get`/`:deploy` style flows — discover with
  `firebase --help`); keep keys/values versioned and documented; never put secrets in
  Remote Config (it is readable by clients).

## 6. Client principles

- Use App Check to reduce abusive clients; do not treat it as a replacement for rules.
- Keep Firebase config files (`google-services.json`, `GoogleService-Info.plist`) as public
  project identifiers — but never commit service-account JSON or server secrets.
- Test rules with the Firebase emulator or a dedicated test project before shipping.
