# Mobile API contract and auth checklist

General engineering baseline for an APK's backend. Pair with `references/firebase.md` or
`references/supabase.md` when using a BaaS; use `networking` for TLS / reverse proxy / tunnel
setup.

## 1. Contract

- **Base path and version**: `/v1/...`; breaking changes go to `/v2`. Keep old clients working
  for the published deprecation window — mobile users update slowly.
- **Media type**: JSON UTF-8; dates ISO-8601 UTC; IDs opaque strings; money as integer minor
  units or decimal string, never float.
- **Error envelope**:

  ```json
  { "code": "RATE_LIMITED", "message": "Too many attempts", "details": { "retryAfter": 30 } }
  ```

  Clients switch on `code`; never parse human messages. Use consistent HTTP codes (400/401/
  403/404/409/422/429/5xx).
- **Pagination**: cursor-based (`?limit=&cursor=`) for mobile lists; return `nextCursor`.
- **Partial responses**: allow field selection or split list/detail endpoints; keep payloads
  small on mobile data.
- **Idempotency**: client-generated `Idempotency-Key` on POST creates/payments; server stores
  key → result for a replay window.
- **Caching**: `ETag` / `If-None-Match` for large stable resources; `Cache-Control` on public
  config.
- **Rate limiting**: per-token and per-IP buckets; return `429` with `Retry-After`; do not
  leak whether an email exists via timing/status (sign-in, password reset).
- **Realtime** (if needed): WebSocket / SSE with auth token, heartbeats, resubscribe on
  network change; never assume a long-lived socket survives backgrounding on Android.

## 2. Authentication and sessions

- **Preferred**: OAuth2/OIDC or Firebase/Supabase Auth; do not hand-roll password hashing.
- **Tokens**:
  - Access token: short-lived (minutes to 1 hour), JWT with `sub`, `aud`, `iss`, `exp`, `iat`,
    scopes/roles. Validate signature, algorithm allow-list, `aud`, `iss`, `exp` server-side.
  - Refresh token: long-lived, rotating with reuse detection; stored in Keystore/Keychain.
  - Server-side revocation: logout, password change, and account disable invalidate refresh
    tokens (and bump a token version claim if using stateless JWTs).
- **Authorization**: enforce per object on the server (`owner_id == token.sub`), never rely on
  UI hiding or client-sent `role`, `is_admin`, `price`, or `uid`. This is the BOLA/IDOR class —
  test by substituting another user's object id.
- **Mobile sign-in UX**: Google Sign-In recommended default for Firebase; add email/password
  or phone only when needed. Handle `unauthorized-domain` errors (redirect URI without port).
- **Biometric / device lock**: local gate on top of a valid session, not a replacement for
  server auth.

## 3. Client token handling (Android)

- Store in Android Keystore / EncryptedSharedPreferences; never plain SharedPreferences,
  logs, crash reports, or build config.
- Interceptor: on 401, attempt exactly one refresh, retry the original request, then force
  sign-out on failure. Single-flight refresh to avoid stampedes from parallel requests.
- Unregister push token and clear cached user data on sign-out / account switch.

## 4. Push notifications (FCM)

- Server sends via HTTP v1 API with service account credentials stored server-side only.
- Client: request permission at the moment it unlocks a feature; create notification channels
  on Android 8+; handle foreground, background, and terminated states.
- Token lifecycle: refresh on rotation, map `user_id ↔ token`, remove on logout.
- Tap handling: payload carries a route/id; navigation works from cold start.

## 5. Deep links / App Links

- Verified HTTPS App Links require `assetlinks.json` served at `/.well-known/assetlinks.json`
  with the release signing SHA-256 fingerprint.
- Every deep link route must work with no in-memory state (cold start, after process death).
- Do not accept raw URLs/params that redirect elsewhere (open redirect / intent hijack).

## 6. Security checklist (mobile API)

- [ ] Auth required on every non-public endpoint; per-object ownership enforced server-side.
- [ ] JWT validation: signature, alg allow-list, `aud`, `iss`, `exp`; short access expiry.
- [ ] Refresh rotation + revocation; logout clears device tokens and cached data.
- [ ] No secrets in APK (strings/config/Source/build.gradle); only public keys/ids.
- [ ] No sensitive data in logs, crash reports, analytics, or deep-link params.
- [ ] Input validation and size limits; 429 rate limits on auth and write endpoints.
- [ ] TLS only in release; certificate pinning only if you can handle rotation.
- [ ] BaaS security rules / RLS deployed from source and tested (see firebase/supabase refs).
- [ ] Backups/migrations tested; old app versions still work after schema change.
- [ ] Release build: `android:debuggable="false"`, no `usesCleartextTraffic`, minimal
      permissions.

## 7. Verification commands (examples)

```bash
# public endpoint should not leak data
curl -sS -i https://api.example.com/v1/me
# another user's object id should return 403/404, not 200
curl -sS -i -H "Authorization: Bearer $TOKEN" https://api.example.com/v1/items/<other-id>
# rate limit check
for i in $(seq 1 20); do curl -s -o /dev/null -w "%{http_code}\n" -X POST ...; done | sort | uniq -c
```

Quote the actual status codes and bodies; never report a control as working without the
response that proves it.
