# Android networking and offline-first data layer

Condensed from [new-silvermoon/awesome-android-agent-skills](https://github.com/new-silvermoon/awesome-android-agent-skills)
(Apache-2.0: `android-data-layer`, `android-retrofit`) and
[Code-with-Beto/skills](https://github.com/Code-with-Beto/skills) (MIT: `cwb-local-first`).

## 1. Repository = single source of truth

The repository decides whether to return cached data or fetch fresh data. UI reads from the
repository, never directly from Retrofit or Room.

```kotlin
class NewsRepository @Inject constructor(
    private val newsDao: NewsDao,
    private val newsApi: NewsApi
) {
    // Local DB is the source of truth the UI observes.
    val newsStream: Flow<List<News>> = newsDao.getAllNews()

    // Pull remote and write it into the DB.
    suspend fun refreshNews() {
        val remoteNews = newsApi.fetchLatest()
        newsDao.insertAll(remoteNews)
    }
}
```

## 2. Room (local persistence)

- `@Entity` data classes; `@Dao` with `Flow<T>` for observable reads.
- Database changes use versioned migrations; test on a representative old DB.
- Write coupled changes in one transaction; stable IDs from creation.
- Only the data layer touches Room types; map to domain models at the boundary.

## 3. Retrofit / OkHttp (remote)

- `suspend` functions in the API interface; `Result`/typed wrapper for errors such as
  `NoInternet`, 401, 404 — do not leak `IOException` strings to the UI.
- Dynamic URLs: `@Path`, `@Query`, `@QueryMap`; bodies with `@Body`, forms with `@FormUrlEncoded`
  / `@Field`; headers with `@Header`/`@HeaderMap` or an OkHttp interceptor.
- Hilt + serialization (kotlinx.serialization or Moshi/Gson per project) configured once.
- OkHttp interceptors: auth (single-flight refresh on 401, retry once), logging (debug only),
  timeouts (connect/read/write).
- Error mapping in the repository; UI receives typed failures.

## 4. Synchronization patterns

- **Read — stale-while-revalidate**: show local data immediately, trigger background refresh,
  keep stale content visible during refresh instead of replacing it with a spinner.
- **Write — outbox pattern**: save the local change immediately with an `unsynced` flag; use
  WorkManager (network constraint + backoff) to push it; mark synced on success; idempotent
  server writes so retries are safe.
- **Conflicts**: define a policy per entity (last-write-wins with timestamp, server-wins,
  merge); record tombstones for deletions; test duplicate delivery and edits from two
  devices.
- **WorkManager**: unique work name per entity/queue, retry/backoff, constraints (network),
  foreground notification for long uploads.

## 5. Local-first review checklist

- [ ] One real workflow defined for airplane mode, after force-quit, and after upgrade.
- [ ] Storage choice matches data: preferences for small settings, structured DB for related
      records/queries, files for large media.
- [ ] Replaceable vs user-owned data identified; user data survives schema migrations.
- [ ] Sync responsibilities named: who owns what, when an edit counts as saved, retry and
      conflict behavior.
- [ ] Duplicate delivery, deletion (tombstone), and two-device edits tested where supported.
- [ ] Core flow verified with no network, after relaunch, and after upgrading an existing
      install.
- [ ] Time-zone/day-boundary logic covered (midnight, time-zone change) when the app groups by
      calendar day.
