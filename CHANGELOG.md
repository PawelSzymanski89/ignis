# Changelog

## 0.5.6 — 2026-11-29

### Changed

- ⚠ `Orm.save` of an existing row with Redis down (refused, timeout) goes ahead without the per-entity lock
  instead of throwing, as the docs already said; a failed unlock after the write is swallowed (the 5 s TTL frees the
  key), so it no longer rolls back a request whose UPDATE succeeded. Logged to stderr at most once a minute per
  process. A `@Cached` entity still needs Redis for the cache invalidation (IGNIS-056.1).

### Fixed

- Redis client: a connection whose `AUTH` fails (`-WRONGPASS`) or times out is closed, and so is one that completes
  after the connect limit — before, every next command opened a new socket and left the old one open, so a node
  with a wrong password filled `maxclients` of the shared Redis (IGNIS-056.2).

## 0.5.5 — 2026-11-29

Hardening after six external static reviews of 0.5.4. Every claim was checked against the code first; what was
confirmed is fixed below, what is a deliberate trade-off is now written down in SECURITY.md ("Known gaps",
"Notes for app authors").

### Changed

- ⚠ The CSRF token counts only from the request body: `csrf` in the URL query (or passed as an internal extra
  parameter) is dropped before the body is read, so any state-changing non-API request (`POST`, `PUT`, `PATCH`,
  `DELETE`) that carries the token only in the URL is 403 — this includes a body-less `DELETE`, e.g. htmx 2
  `hx-delete`, which sends its values in the query; send the token in the body instead. Side effect: on every route,
  GET and API included, `?csrf=` no longer reaches the page parameters (IGNIS-055.1).
- ⚠ `extraCsp`: `script-src*` directives also refuse scheme-only sources (`data:`, `blob:`, `https:`, `http:`) and a
  bare `*` host, with or without a port and a path (`*`, `*:443`, `https://*`, `https://*/`, `*/js/`) — the node
  stops at start-up with `ArgumentError`. Named hosts (also with a path), `*.example.com` and `localhost:*` are still
  accepted (IGNIS-055.1).
- ⚠ `/files` serves SVG with `Content-Disposition: attachment` (type `image/svg+xml` and
  `Content-Security-Policy: sandbox` unchanged): a direct link to an `.svg`, including the open-in-new-tab link in
  the file manager, downloads instead of displaying uploaded markup under the service domain. Responses already
  cached keep the old headers for up to 24 h (IGNIS-055.2).
- ⚠ `Signing.textValue` throws `StateError` without a usable `IGNIS_KEY` (same rule as `Crypto.available`) instead
  of signing with the empty-string key; scripts, workers and tests that sign outside `Ignis.start` must set
  `IGNIS_KEY`. The signing key no longer depends on the hex letter case of `IGNIS_KEY`: signatures made with a
  lower-case key are unchanged, a key written in upper or mixed case gets new signatures (pending flash messages and
  app-signed links from before the upgrade stop verifying) (IGNIS-055.3).
- ⚠ An `IGNIS_TRUSTED_PROXIES` entry that is an IPv4-mapped CIDR in hex form (e.g. `::ffff:0:0/96`) is refused at
  start with "invalid prefix length", like the dotted form already was — write the IPv4 CIDR instead (IGNIS-055.3).
- ⚠ `CustomerAccounts.setPassword` returns `Enter a valid e-mail address.` for a malformed e-mail (was a Polish
  literal) (IGNIS-055.3).
- The customer per-address rate-limit keys `rl:clogin:ip:*` and `rl:reset:ip:*` hold a SHA-256 digest instead of the
  raw address, like the panel keys; the in-flight counters restart once on upgrade (IGNIS-055.3).
- ⚠ The code that confirms TOTP enrolment is recorded as the last accepted counter (`2fa-last:<login>`), so it
  cannot pass sign-in again within its ±1 step window; an account that enrols and signs in again within about 90 s
  must wait for the next code (IGNIS-055.4).
- ⚠ `Orm.insertSql` / `upsertSql` / `updateSql` return SQL with quoted identifiers. Lower-case names hit the same
  tables and columns as before. On a hand-made table (`IGNIS_SCHEMA=none`) a mixed-case or schema-qualified table
  name, or a camelCase field whose column was created unquoted (`createdAt` → `createdat`), no longer accepts ORM
  writes — rename to the exact name (`ALTER TABLE … RENAME COLUMN createdat TO "createdAt"`); reads of such a field
  never worked (IGNIS-055.6).
- ⚠ Start-up indexes chosen by column name (`service`, `hash`, `message_id`, `path`, `action`, `target`, `actor`)
  are created on an application table only when the auto-schema creates that table; an application table that
  already exists no longer gets `CREATE INDEX` at start-up (it would block writes on a large table). Core tables keep
  exactly the same indexes, also on an existing database (IGNIS-055.6).
- ⚠ Minimum Dart SDK is 3.13 (`sdk: ^3.13.0`). The dependencies (jinja 0.7, analyzer 14) already required it — nothing
  resolved on 3.11 / 3.12; the constraint, the README and the comments now say so (IGNIS-055.7).

### Added

- `Ignis.start(secretFields: [...])` — exact form field names (any case) the application adds to the secret-name
  heuristic: their values are stored as `(hidden)` in the audit log and are not echoed back in the 422 form
  (IGNIS-055.1).
- `IGNIS_REDIS_USER` — Redis 6+ ACL user, sent as `AUTH user pass`; unset keeps `AUTH pass` (the `default` user).
  Ignored when `IGNIS_REDIS_PASS` is empty (IGNIS-055.2).
- An unreadable ciphertext (wrong `IGNIS_KEY`, corrupted value, another field's ciphertext) is reported on stderr
  once per field context per process — `Ignis crypto: ciphertext unreadable (<context>)`; the value still reads as
  empty and is never logged (IGNIS-055.3).
- `Permissions.dropSettings(service)` — drops the settings cache of a service and bumps its generation; `bin/rekey`
  and `bin/purge` use it (IGNIS-055.5).

### Fixed

- A request header sent as two lines (`Accept-Language`, `X-Forwarded-For`, `Origin`,
  `Access-Control-Request-Headers`, `Content-Encoding`, `HX-Request`, `X-Ignis-Live`, and `If-None-Match` /
  `Accept-Encoding` on static files) no longer throws: the values are read joined with `, `. Two `Accept-Language`
  lines used to end in an empty `200` with two stack traces in the log — without signing in — and a proxy chain
  adding `X-Forwarded-For` as a second line got a 500 on every request (IGNIS-055.1).
- ⚠ On a tenant's own domain the front-to-panel redirect takes only `/admin` and `/admin/…`; front paths such as
  `/administracja`, `/admin-foo` or `/admin.txt` are no longer redirected to `admin.<domain>` (IGNIS-055.1).
- `serveMount` checks the path for `..` / empty before touching the file system — a `%2e%2e` path used to be stat-ed
  outside the mount directory before the 404 (nothing was disclosed) (IGNIS-055.1).
- ⚠ Audit log search treats `%`, `_` and `\` in the phrase as literal characters (they were ILIKE wildcards; a
  phrase ending in `\` was an invalid pattern) (IGNIS-055.1).
- ⚠ `IGNIS_PORT`, `IGNIS_DB_PORT`, `IGNIS_DB_POOL`, `IGNIS_REDIS_PORT` and `IGNIS_S3_PORT` are validated by
  `Engine.parseEnvInt` like the other integer variables: a typo or a value below 1 (below 0 for `IGNIS_PORT`) stops
  with an error that names the variable — before: an anonymous `FormatException`, and pool 0 / negative failed
  inside the driver. A blank value now means the default. `IGNIS_REDIS_PORT` is checked at start
  (IGNIS-055.1, IGNIS-055.2).
- ⚠ `Storage.read` waits for the object at most `IGNIS_S3_TIMEOUT_S` (like upload and deleteFile) — a storage that
  accepted the connection and never answered pinned an in-flight slot per `/files` request until the node answered
  503 to everything. The slot is now freed after the deadline and the node recovers by itself. With the defaults the
  client still sees a dropped connection at the 15 s short request deadline (60 s storage deadline); `/files` answers
  404 only when `IGNIS_S3_TIMEOUT_S` is shorter than that. Application code calling `Storage.read` can now get a
  `TimeoutException`. The body stream after the headers is not covered (the request deadline ends it) (IGNIS-055.2).
- A trusted proxy written as an IPv4-mapped address in upper case or hex (`::FFFF:10.0.0.2`, `::ffff:a00:2`) is
  recognised, both in `X-Forwarded-For` and in `IGNIS_TRUSTED_PROXIES`; before, such an XFF entry was returned as the
  client and such a config entry passed validation but never matched (IGNIS-055.3).
- `CustomerAccounts.resetToken` performs the same Redis write for an unknown address as for an existing account, so
  response time no longer differs by one Redis round trip; the decoy token is never returned and cannot be redeemed
  (it keeps the typed address in Redis for one hour, bounded by the reset limits) (IGNIS-055.3).
- Panel sign-in, step two: the code step repeats the "account belongs to the service of this domain" check before
  the attempt counters — a half-token of another service's account no longer yields a session or a `login_2fa ok`
  audit entry on the platform host, and no longer burns the account's `2fa-fail:` counter from a foreign host
  (IGNIS-055.4).
- Settings: the `section` parameter is URL-encoded in the redirect after `file_delete` (IGNIS-055.4).
- The settings cache (`settings:<service>`) can no longer be refilled with old values: `saveSetting` bumps a
  generation (`{settings:<service>}:gen`, same Redis Cluster hash slot) together with the drop, and `settings()`
  writes the cache only while that generation is unchanged — before, a read that started before a save could put the
  old settings back for the 60 s TTL on every node. A retried drop bumps the generation too (IGNIS-055.5).
- ⚠ `Permissions.settings()` inside a transaction that has called `saveSetting` (or written a `@Cached` entity)
  reads the database and leaves Redis alone: it returns the transaction's own value (before, a cache hit returned
  the old one) and an uncommitted value never reaches the cache — correct values, a few extra queries on such
  requests (IGNIS-055.5).
- The ORM (`Orm.save` / `insert` / `upsert` / `read` / `readAll` / `delete`) quotes table and column names the same
  way the auto-schema DDL does, so an entity whose table or field is a reserved word (`order`, `limit`) or camelCase
  (`createdAt`) works; the table-existence check of the auto-schema quotes the name too, so a mixed-case table is no
  longer created a second time (or reported missing in `validate`) (IGNIS-055.6).
- Docs follow the code: SECURITY.md no longer says `Orm.readAll` / `CustomerAccounts.list` have no `LIMIT`; stale
  jinja 0.6 comments; `Orm.pick` doc states that `sql` is a literal from code and every request value goes through
  `params`; the node's HSTS header has no `includeSubDomains` on purpose; new "Known gaps" rows (`/files` without a
  per-address limit, sign-in counter not cleared on success) and "Notes for app authors" (a system domain is the
  platform context for every page; CORS preflight) (IGNIS-055.7).

## 0.5.4 — 2026-11-27

### Changed

- `requires: ''` on an `AdminPage` means "deliberately every signed-in panel account": the start-up warning about
  `AdminPage` routes without `requires` (0.5.3) now lists only `requires == null`. `AccountPage` declares
  `requires: ''`, so the core itself starts without the warning. Access is unchanged — `allows('')` is true, as
  for `null` (IGNIS-054.4).
- `Schema.checkRls` also refuses to start when the database role is a **member** (also `NOINHERIT`, also through
  other roles) of a `SUPERUSER` or `BYPASSRLS` role — injected SQL could `SET ROLE` to it and leave RLS. The
  ownership check behind `IGNIS_REQUIRE_RUNTIME_ROLE=1` (and the start-up warning) counts membership in the owner
  role (`pg_has_role(…, 'MEMBER')` instead of `'USAGE'`), so a `NOINHERIT` member of the owner is refused too.
  ⚠ A node whose role has such a membership no longer starts; check before upgrading (SECURITY.md, "Runtime
  database role") (IGNIS-054.6).

### Added

- `Orm.readAll<T>({int? limit, int offset = 0})` and `CustomerAccounts.list(service, {int? limit, int offset = 0})`:
  one page ordered by the key, as before; without `limit` every row, as before (IGNIS-054.9).
- One stderr warning per process when `CustomerAccounts.loginWithPassword` / `resetToken` are called without `ip:`
  — every client then shares one rate-limit bucket. The API is unchanged (IGNIS-054.7).
- CI: the generated `lib/ignis_registry.g.dart` must match `build_runner build`, and `tool/aot_smoke.sh` runs after
  the PostgreSQL tests (IGNIS-054.12).

### Fixed

- `permissions_invalidation_retry_test`: the fake Redis destroys each accepted socket when the child's side ends;
  ~1000 half-open connections kept the test alive until the CI timeout (IGNIS-054.1).
- `Redis.cmd` keeps the connection on an error reply from the server (`RedisError`: `-ERR`, `-NOAUTH` …) and rethrows
  it; only a timeout or a socket error drops the connection. Before, every refused command opened a new TCP
  connection (IGNIS-054.2).
- `Permissions.saveSetting`: a failed drop of `settings:<service>` after COMMIT goes to the same retry queue as the
  permission cache (the queue holds full Redis keys now) instead of only being logged (IGNIS-054.3).
- `PageEngine.allowOrigin` and the CORS preflight add `Origin` to `Vary` instead of replacing a `Vary` set before
  (IGNIS-054.5).
- `Storage.deleteFile` commits the request transaction before deleting the object from S3 and limits the delete to
  `Storage.transferDeadline`, like `upload` — a hanging S3 held a pool connection without a limit. Order and errors
  are unchanged: object first; an S3 error (also the timeout) leaves the row and reaches the caller. ⚠ Writes of the
  request before `deleteFile` are committed at that point (IGNIS-054.8).
- `orm.dart` docs: the per-entity Redis lock of `Orm.save` is fail-open and only makes collisions rarer; protection
  against a lost update is `only:` / `ifUnchanged:` (IGNIS-054.10).
- Render: a test pins that objects with markup in `toString()` never print raw through jinja's String filters
  (jinja 0.7.2 refuses them with a `TypeError`), and every default jinja filter must be listed as wrapped or
  deliberately allowed, so a jinja upgrade forces a review (IGNIS-054.11).
- `tool/aot_smoke.sh` runs with `IGNIS_REQUIRE_PLATFORM_2FA=0`; since 0.5.0 every panel page redirected its
  password-only admin to `/admin/account` and the smoke failed (IGNIS-054.12).

## 0.5.3 — 2026-11-27

### Changed

- ⚠ Behaviour change: `Orm.save` of an existing entity (UPDATE without `ifUnchanged:`) throws `StaleEntity` when
  the UPDATE matched no row — the row was deleted meanwhile, or it belongs to another tenant/service and RLS hides
  it from the current context. Before, such a save silently wrote nothing and reported success. A save that changes
  no value still succeeds (PostgreSQL counts matched rows). `Orm.delete<T>(id)` now returns `Future<bool>`: true
  when a row was deleted, false when there was none (no exception) (IGNIS-053.4).
- `IGNIS_SCHEMA` accepts only unset/empty (= `update`), `update`, `validate` and `none`; anything else stops the
  start with a `StateError`. Before, a typo (`valdate`) or an empty value ran the DDL of `update` but skipped the
  data migrations (IGNIS-053.8).

### Added

- `IGNIS_REQUIRE_BACKEND_TLS=1` (opt-in) refuses to start while any backend TLS warning applies (PostgreSQL, Redis
  or S3 outside loopback without TLS, `IGNIS_DB_SSL=require` on a remote host). Unset/empty: warnings only, as
  before; any other value refuses to start (IGNIS-053.9).
- Start-up warning listing `AdminPage` routes without `@Page(requires:)` — every signed-in panel account can open
  them. In the core only `/admin/account` is listed (deliberately open: own password and 2FA) (IGNIS-053.6).
- Start-up warning when a `@Page(cors: true)` route exists and `Engine.preflightOrigin` is not set — the preflight
  then lets every Origin through and only each page's `allowOrigin` decides (IGNIS-053.7).

### Fixed

- `Permissions.saveSetting` drops the settings cache (`settings:<service>`) after COMMIT. Before, it dropped the
  wrong key (`perm:{settings:<service>}`), so a changed setting stayed invisible for up to 60 s on every node; a
  failed Redis delete is logged (IGNIS-053.1).
- `/assets/` and `Mount` paths with an empty segment (`//`, a leading or trailing `/`), `\` or `%2F` get 400. Before,
  every such alias of one file added its own `assetVersions` / gzip cache entry — unbounded memory growth
  (IGNIS-053.2).
- Staff sign-in (and password confirmation) never accepts an account with an empty `pass_hash`. Before, the empty
  hash was replaced by `Db.emptyHash` and the result of that comparison was accepted, so the (public) password
  behind `emptyHash` signed in. bcrypt still runs on `emptyHash` (timing). Staff and customer accounts share
  `Db.passwordMatches` (IGNIS-053.3).
- `Permissions.changePassword` without `all` does nothing for an account outside the service (`ours`). Before,
  the UPDATE was scoped, but `Sessions.destroyAll` still deleted the other account's session tokens (IGNIS-053.5).
- `folders.created_at` is written in UTC (`…Z`), like `files.uploaded_at`. Existing rows keep their local
  time (IGNIS-053.10).
- The CSRF double-submit check compares the form token with the cookie in constant time (`Signing.equal`)
  (IGNIS-053.11).

## 0.5.2 — 2026-11-26

### Fixed

- `IGNIS_UPLOAD_BUDGET_MB`, `IGNIS_TIMEOUT_S`, `IGNIS_SHORT_TIMEOUT_S`, `IGNIS_BCRYPT_THREADS` and `IGNIS_S3_TIMEOUT_S`
  are validated in `Ignis.start` by one `Engine.parseEnvInt` (trimmed; unset or blank → default; anything but an
  integer ≥ 1 stops the node). Before, a typo such as `12O` silently fell back to the default (IGNIS-052.1).
- `/files` sends `Content-Length` with the object length reported by S3 (the same as `files.size`, written at
  upload) and fails the stream when it ends with a different byte count, so a transfer cut mid-way drops the
  connection instead of a truncated body under 200 that a browser or CDN may keep for 24 h (IGNIS-052.2).
- Multipart `Content-Disposition` parameters are matched as tokens (at the start or after `;`), with `\"` escapes
  unescaped. Before, `name=` also matched the tail of `filename="…"`, so a part sending `filename` before `name`
  got the file name as its field name (IGNIS-052.3).
- HTML responses (pages and the error page) send `Cross-Origin-Resource-Policy: same-origin`, so another origin
  cannot load a panel page as a subresource. A page may override it with its own header; `/files`, static assets
  and API/JSON responses do not get it (IGNIS-052.4).
- New S3 object keys take the year/month (`t<service>/YYYY/MM/…`) from UTC, not the node's local time zone. Keys
  already written are kept (the key is stored in `files`). `audit_log.occurred_at` stays in local time: it is a
  `text` column without an offset, so mixing UTC rows with existing local ones would shift the displayed time
  and the search/retention boundaries (IGNIS-052.5).
- Permission cache: a read that started before a package/grant change no longer writes the old permissions back
  for 15 min after the invalidation. Invalidation bumps a per-user generation (`permgen:{login}`, TTL = cache TTL)
  and deletes the entry in one Lua script; the cache write is a Lua compare-and-set on that generation; the retry
  queue now retries the whole invalidation per login. The cache key is now `perm:{login}` (hash tag: both keys in one
  Redis Cluster slot); old `perm:<login>` entries are no longer read and expire on their own (IGNIS-052.6).
- `bin/purge.dart` drops the permission cache of the purged accounts through `Permissions.invalidateMany`
  (`perm:{login}` + generation bump). Since IGNIS-052.6 it still deleted the old `perm:<login>` key, so the
  new entries stayed until their TTL (IGNIS-052.7).

### Tests

- Three timing-sensitive tests made stable (IGNIS-052.8). `api_body_budget_test` reads the answer while it is
  still writing the body and records what the server answered: a body over the budget must get 503 + `Retry-After`
  from the server, and a client-side connection reset (the server closes mid-body) is accepted only for a request
  the server did answer with that 503. `permissions_invalidation_retry_test` waits for a retry round for `retryMax`
  + 15 s (a whole backoff plus the round itself) instead of ~30 s (the `≤ 10000` bound is unchanged). `key_rotation_test` compiles
  itself to kernel once instead of compiling `package:ignis` from source in each of its 14 child processes
  (~45 s → ~6 s), which ran into the test timeout on a loaded machine.
- `api_body_budget_test`: the hanging-body check also goes through the server-side 503 record, with a 4 s deadline
  (IGNIS-052.9).
- `run_exclusive_pg_test`: after losing the lease (paused longer than the TTL, B took over and did its stage) a run
  that checks `stillOwner()` starts no further stage; the resource ends as `[A1, B1]` (IGNIS-052.10).

### Docs

- `Redis.runExclusive` / README: the contract is at-least-once, not exactly-once, and there is no fencing token —
  effects need deterministic ids (idempotency key, ledger with a unique key, dedup at read) (IGNIS-052.10).

## 0.5.1 — 2026-11-26

### Fixed

- Permission-cache invalidation retry: a failed `DEL` no longer starts its own background loop (every 2 s, up to
  900 s) per call — failed keys go to one shared, deduplicated queue (at most 10000 keys, overflow logged) worked by
  a single loop with exponential backoff + jitter (1 s → 30 s); a key is dropped, with a log line, once the cache TTL
  (900 s) since its last failure has passed. `Permissions.retryEvery` is now the initial backoff (1 s);
  `retryMax` / `retryMaxKeys` added.

### Tests

- Lease invariants on a real Redis (`run_exclusive_pg_test.dart`): after A's lease expires and B takes over,
  A's renew, release, `releaseLocks(A)` and `confirmExclusive` leave B's key (value and TTL) untouched, and
  A's `stillOwner()` / `confirmExclusive` are false.

### Documentation

- `Redis.runExclusive` / `Ignis.every`: the docstring sits on `runExclusive` again (it was above `lockNode`)
  and states the contract — a lease (TTL + keep-alive), `maxRun` is not a timeout, `stillOwner()` /
  `confirmExclusive` give no check-then-write atomicity (use idempotent or conditional writes), only the owner
  renews or releases. Same in README, *One job per cluster*.

## 0.5.0 — 2026-11-26

### Documentation

- README env table: `IGNIS_REQUIRE_PLATFORM_2FA`, `IGNIS_REQUIRE_STAFF_2FA`, `IGNIS_ALLOW_STALE_REGISTRY` added;
  the `IGNIS_NODE` row describes `Redis.lockNode` (random per-process lock owner when unset).
- SECURITY.md: enabling TOTP describes what the account page shows (secret as text + `otpauth://` link, no QR);
  the runtime-role section spells out RLS vs runtime role vs parameterised queries and recommends
  `IGNIS_SCHEMA=validate` + `IGNIS_REQUIRE_RUNTIME_ROLE=1` on serving nodes with a separate migration step.
- SECURITY.md / QUALITY.md: Jinja notes re-checked on 0.7.2 (no autoescape, slicing, `import` with `extends`,
  positional macro arguments, `.get()` — all unchanged).

### Added

- `Redis.runExclusive(..., maxRun:)` / `Ignis.every(..., maxRun:)` (default null = no limit): after `maxRun` the
  run's `stillOwner()` turns false and the keep-alive stops extending the lock (it expires after `ttl`), with a
  warning — a hung body no longer holds a job forever.
- `Redis.lockNode`: the owner prefix of lock values — `IGNIS_NODE`, or, when unset/empty, a random per-process id
  (`hostname-pid-random`). Nodes without `IGNIS_NODE` no longer all use the prefix `node`, so `releaseLocks` on one
  node's shutdown no longer deletes the locks of the others. Used by `runExclusive`, the audit-log lock and shutdown;
  the displayed node name (log, `/health`, panel) is unchanged.
- Test `test/seed_many_nodes_pg_test.dart`: the real `Ignis.start(seed:)` on two processes — seed callbacks never
  overlap, every node runs its own, the HTTP port opens only after the start-up lock; a throwing seed exits the
  node with an error and the other node starts. README (Schema with many nodes): the seed is not exactly-once.
- Background jobs: `Redis.runExclusive(name, ttl, body)` — `lock:<name>` with a per-run token, keep-alive every
  ttl/3, owner-only release; `body` gets `stillOwner()` (false once the lock is lost). `Ignis.every(name, interval, ttl,
  body)` runs it on a timer (errors logged, no overlap); `Ignis.stopJobs()` runs at node shutdown.
  `Redis.confirmExclusive(name)` checks ownership in Redis right now (for long runs, before each batch).
  `Redis.abandonExclusive({wait})` turns `stillOwner()` false for active runs, waits for them and returns the tokens
  of runs still going; node shutdown passes them to `Redis.releaseLocks(node, keep: ...)`, so a run still going keeps
  its lock (TTL frees it) instead of being doubled by another node.
- RLS by an app tenant column: `@Entity(..., tenantColumn: 'tenant')` (text or int) and `Db.asTenant(tenant, body)`
  (`ignis.tenant`, local to one transaction). No tenant = 0 rows; only the system context sees all; `Schema.checkRls`
  covers the new tables. `EntityMeta` gains an optional `tenantColumn` (regenerate the registry). Entities without it
  are unchanged.
- `Db.bindTenant(tenant)` binds an app tenant to the current request transaction after authentication (request pages
  run inside `Db.inContext`, where `Db.asTenant` throws); one-way, survives `Db.release`/`commit`.

### Changed (breaking)

- Required second factor for platform accounts (service 0), enforced in `AdminPage.isAbleToSee`, not in the UI: a
  platform account without TOTP gets a restricted session, like `must_change_password` — only `/admin/account`
  (actions `password`, `totp_start`, `totp_enable`) and sign-out; every other page and action redirects to
  `/admin/account`. With `must_change_password` too, the password comes first. Enabling TOTP lifts it at once. The
  account cannot disable its own required factor (only `dart run ignis:account disable-2fa <login>` or another
  administrator in the permissions panel). **Migration:** enable TOTP on every platform account (sign in → "My account"
  → second factor) before upgrading, or set `IGNIS_REQUIRE_PLATFORM_2FA=0` to keep the old behaviour.
  `IGNIS_REQUIRE_STAFF_2FA=1` applies the same to every staff account. `Db.account` returns a fifth field (has TOTP);
  `AdminPage` gains `mustEnableTotp`, `restricted`, `totpRequired(service)`. Test runners (`tool/pg_test.sh`) default
  to `IGNIS_REQUIRE_PLATFORM_2FA=0`.
- A stale `lib/ignis_registry.g.dart` (lib/ changed since the last `build_runner build`) now stops a JIT start with a
  `StateError` instead of one warning. `IGNIS_ALLOW_STALE_REGISTRY=1` restores the old warning-only behaviour. AOT
  binaries are unchanged (no sources, no check). `Ignis.resolveRegistry` gains an optional `env`.

### Fixed

- `rateLimitAddress`: one client → one attempt-limit key in every spelling. IPv4-mapped IPv6 (`::ffff:10.0.0.1`,
  `::ffff:a00:1` — what a dual-stack socket reports for IPv4 clients) now counts as plain IPv4; before, the hex form
  collapsed ALL mapped clients into one shared `::/64` key, and the dotted form keyed apart from `10.0.0.1`. Zone
  (`%eth0`), `[…]` and a port (`1.2.3.4:5678`, `[::1]:443` in X-Forwarded-For) are dropped. Existing counters re-key.

- A failed permission/settings cache invalidation (Redis blip) is logged and retried in the background until it goes
  through, instead of leaving a revoked permission cached for up to 15 min. Other swallowed Redis errors in
  `Permissions` are logged to stderr (at most once a minute per kind).
- `/health` writes its `health:<node>` probe with a 60 s TTL instead of a key that never expires.

## 0.4.4 — 2026-11-26

### Fixed

- The application seed (`Ignis.start(seed: ...)`) now runs **inside** the start-up advisory lock, together with
  `Schema.sync()` and the engine seed. Before, N nodes starting at once ran it concurrently (index builds, data
  migrations), and a node could serve traffic before another node's app seed finished.
- Customer password reset: the per-IP limit (`rl:reset:ip:…`) is keyed by `rateLimitAddress` (IPv6 /64), like every
  other limit — rotating addresses within one /64 no longer gets around it.

### Documentation

- SECURITY.md → [Second factor](SECURITY.md#second-factor): how to enable TOTP for the platform administrator, what to
  do after the first start (`IGNIS_ADMIN_PASS` is used only when the `users` table is empty — remove it from the env
  file afterwards) and how to recover a lost phone from the console.

## 0.4.3 — 2026-11-25

- `timezone` ^0.11.2 (tzdata 2026e); `TimeZone.offset` is now a `Duration` — ignis API unchanged.
- Dependencies: `postgres` ^3.6.0 (3.7.0 locked), `jinja` ^0.7.2, `crypto` ^3.0.8, `mime` ^2.1.0; CI: `actions/checkout` v7.0.1, `actions/setup-node` v7.1.0.

## 0.4.2 — 2026-11-25

### Added

- `Orm.save(entity, only: [...], ifUnchanged: stamp)` and `Orm.upsert(..., only: [...], ifUnchanged: stamp)`: optimistic
  lock for edits of the same row from two stale copies (two users, the same form). `Orm.stamp(entity, only)` (`''` for
  "no row") goes into a hidden form field; the save locks just that row (`SELECT … FOR UPDATE`) and throws
  `StaleEntity` without writing when the [only] columns changed, the row was deleted, or (`''`) someone created it
  meanwhile. Columns outside `only:` (counters, worker state) are not part of the stamp.

## 0.4.1 — 2026-11-25

### Added

- `Redis.delIfEqual(key, value)` and `Redis.expireIfEqual(key, value, seconds)`: compare-and-delete /
  compare-and-expire, so a job lock whose TTL ran out and was taken by another node is not dropped or prolonged by
  the late first owner. Use a value unique per run (node + random token). `releaseLocks(node)` also clears
  `node:<token>` values.
- `Orm.save(entity, only: [...])` and `Orm.upsert(entity, only: [...])` write just the listed columns, so a copy
  read before long work does not overwrite columns another writer changed meanwhile (an unknown column throws
  `ArgumentError`; `upsert` still inserts a new row whole).

### Documentation

- README → [Running a cluster](README.md#-running-a-cluster): topology, per-node settings, schema, rolling deploy,
  proxy, checklist.

## 0.4.0 — 2026-11-24

Security hardening round SEC-040 (details in [SECURITY.md → 0.4.0](SECURITY.md#040)).

### Breaking

- **`api: true` routes no longer receive session/CSRF cookies or the `Cookie` header**: `cookie()` returns null
  for `__Host-ignis_session`, `__Host-ignis_customer` and `__Host-ignis_csrf`, and `requestHeader('cookie')` is
  null. Authenticate API routes by a token in a header.
- **`Storage.read(key, service)` requires the service**: a key without the `t<service>/` prefix throws
  `StorageException`. `ServeFilePage.allowed` moved to `Storage.allowed`.
- A session or 2FA value in the 0.2.0 plain-login (non-JSON) format is no longer accepted.

### Changed

- An elevated block whose context restore fails leaves the transaction fail-closed (later queries throw).
- `/assets/` sends `immutable` only when `?v=` matches the served file's digest, otherwise `no-cache`.
- Start-up warns when `IGNIS_NODE` is unset or a remote Redis has an empty `IGNIS_REDIS_PASS`; session Redis
  failures are logged.
- `tool/runtime_role.sql` takes passwords from psql variables (`-v owner_pass=… -v rt_pass=…`).
- CI also runs weekly (Monday 06:00 UTC), so the `scan` job catches new advisories.

## 0.3.0 — 2026-11-20

Pages and entities now come from a registry generated at build time by a builder that ships in `ignis`, instead
of a runtime scan — so a node runs under `dart run` and as one native binary (`dart compile exe`). Why:
`dart:mirrors` is deprecated in Dart 3.14 and unavailable to AOT and Flutter — details in
[README → Why no `dart:mirrors`](README.md#why-no-dartmirrors).

### Breaking

- **`Ignis.start(registry:)` is required.** Without it the node stops at start-up with a `StateError` that
  lists the three upgrade steps below.
- Every page and entity class must live under `lib/` (the generator reads every `lib/**.dart`; `bin/` and
  `test/` are not scanned) and have an unnamed constructor without required parameters — the build fails
  with file, line and class otherwise.
- Column defaults must be constant expressions; a non-constant one gives a build warning and no column
  default. Private classes and fields are not registered.
- In templates `{{ obj.field }}` works on `@Page` / `@Entity` objects (generated getters) and on Maps; on any
  other object it renders empty.
- Minimum Dart SDK 3.11 (the generator's `analyzer` / `source_gen`).

### Upgrading from 0.2.x

1. Add `build_runner` to `dev_dependencies` — nothing else; the generator is part of `ignis`.
2. Run `dart run build_runner build` (or keep `dart run build_runner watch` running) and commit the generated
   `lib/ignis_registry.g.dart`.
3. `import 'package:<your_app>/ignis_registry.g.dart';` and pass `registry: ignisRegistry` to `Ignis.start`.

For a compiled binary also set `IGNIS_PACKAGE_ROOT` to a copy of the ignis package directory (`templates/`,
`i18n/`, `web/`) — a binary has no package config.

### Added

- Registry builder `ignis|registry` (`package:ignis/builder.dart`, `build.yaml` in the package root): an
  aggregating builder, `auto_apply: dependents`, `build_to: source` — writes `lib/ignis_registry.g.dart` with
  `ignisRegistry` (entities, fields with getter/setter closures and const defaults, pages, `@Action` methods,
  synced fields, per-class template getters, and a source fingerprint). Deterministic output; no `build.yaml`
  or stub file in the app. The core's own registry ships generated in the `ignis` package (a `targets` entry
  in `build.yaml`). `analyzer`, `build` and `source_gen` are dependencies of `ignis`, imported only by the
  builder — not by `package:ignis/ignis.dart`, so not in the binary.
- The separate `ignis_builder` package (0.3.0 development builds only) was merged into ignis — drop it from
  `dev_dependencies`.
- `Ignis.start(registry:)` and `Ignis.resolveRegistry`; metadata types `IgnisRegistry`, `EntityMeta`,
  `FieldMeta`, `PageMeta`, `SyncedMeta`, `Fingerprint`.
- Stale-registry warning: the registry carries a `Fingerprint` (sha256 of the sorted `lib/**.dart` sources).
  Under `dart run`, when the sources are on disk, Ignis recomputes it and on a mismatch prints ONE warning
  (`dart run build_runner build` / `watch`) before running on the registry as generated. A binary has no
  sources and skips the check.
- `IGNIS_PACKAGE_ROOT` (AOT), `tool/aot_smoke.sh` (compiled binary vs `dart run`: health, sign-in, panel
  pages, CRUD round-trip, identical HTML).

### Removed

- `dart:mirrors` entirely: the runtime scan (`lib/engine/mirrors_scan.dart`), the mirrors attribute reader
  (`lib/engine/attribute_mirrors.dart`), their stubs, the JIT fallback and the `IGNIS_LEGACY_MIRRORS` switch.

### Changed

- Engine, ORM and schema read metadata through the registry closures only.
- The dashboard passes permission packages to its template as Maps.
- No change to SQL, multi-tenancy, RLS, authentication, sessions, templates or i18n; annotation signatures
  (`@Entity`, `@Cached`, `@Page`, `@Action`, …) are unchanged.

## 0.2.2 — 2026-11-19

### Changed

- `dart:mirrors` imports carry a targeted `// ignore: deprecated_member_use`: since Dart 3.14 the library is
  deprecated (dart-lang/sdk#44489), which failed `dart analyze --fatal-infos`. No global suppression.
- README: Ignis stays on `dart:mirrors` (Dart VM / JIT); if the library is removed, Ignis will switch to explicit
  registration of pages and entities (no code generation).
- No behaviour change.

## 0.2.1 — 2026-11-19

Hardening follow-up to 0.2.0 (HARD-L.13). Details in `SECURITY.md`.

### Upgrade notes

- **Customers sign in again.** Customer sessions stored by 0.2.0 carry no epoch and are rejected. Panel 2FA
  half-sessions (password entered, code not yet) written by 0.2.0 are still accepted, with the current epoch.
- **Rolling restart 0.2.0 → 0.2.1.** In a mixed window customer sessions created on one node version are
  rejected by the other (0.2.0 wants no epoch, 0.2.1 requires it), so without sticky sessions customers are
  signed out repeatedly while the window lasts; a 2FA half-session started on a 0.2.1 node fails its code step
  on a 0.2.0 node. A 0.2.0 node does not bump the epoch on a customer password change. Switch all nodes at once,
  or accept customers being signed out during the window; the epoch protection holds only after the full
  rollout.
- **No schema migration.** `users.session_epoch` exists since 0.2.0 (`Schema.sync` already created it); it now
  also guards customer sessions. Nodes on `IGNIS_SCHEMA=validate` start without a migration step.
- **New `503`:** `api: true` bodies above the node budget `IGNIS_API_BODY_BUDGET_MB` (64 MB) get `503` with
  `Retry-After`.
- **New `StateError`:** at start-up for `@Page(api: true)` / `@Page(cors: true)` on an `AdminPage` /
  `CustomerPage` subclass, and with `IGNIS_REQUIRE_RUNTIME_ROLE=1` when the role owns engine tables; at run
  time for a request query issued concurrently with an elevated block (`Db.asSystem` / `Db.asPlatform`) from
  outside it — `await` the block first.

### Security

- Customer sessions carry `users.session_epoch`, read together with the password hash at sign-in, and
  `CustomerAccounts.session()` compares it with the database. A customer password change (admin or reset link)
  bumps the epoch in the same statement and cleans Redis up after the transaction ends, so a session
  created with the old password in parallel, or one whose Redis key survived, is rejected. Customer sessions
  stored before this change have no epoch and are rejected — customers sign in again.
- The `striptags` template filter no longer unescapes its result: Jinja's version turned an escaped
  `<script>` from the model back into raw markup. Entities stay escaped; trusted `Html` still loses its tags
  (HTML comments too, also multi-line ones), and a `<` `>` `"` `'` left over is escaped, so the result is safe
  in an attribute value.
- A request query that runs while an elevated block (`Db.asSystem` / `Db.asPlatform`) of the same transaction
  holds its context, from outside that block (`Future.wait`, an un-awaited future), throws `StateError`
  instead of running with the elevated context and seeing every tenant.
- A customer password-reset token is consumed atomically (GET+DEL in one Redis script): of parallel resets with
  one link exactly one sets the password. A password rejected by the length rule does not use the link up; a
  database error after the consumption leaves it used.
- A panel sign-in stores the `session_epoch` read in the same query as the password hash
  (`Db.checkLoginWithEpoch`), and the 2FA half-session keeps the epoch of its password step: "sign out
  everywhere" or a password change committed while bcrypt runs, or while the code is being typed, leaves the new
  session with the old epoch, which the panel rejects. `Sessions.create` / `Sessions.halfSession` take an
  optional `epoch`. The code step compares the half-session's epoch with the database before creating the
  session, so a stale one gets "sign-in expired" instead of a cookie the panel rejects.

### Breaking

- `@Page(api: true)` or `@Page(cors: true)` on an `AdminPage` / `CustomerPage` subclass stops the node at
  start-up (`StateError` listing the routes): such routes skip CSRF while the session cookie authenticates them.
  Extend `PageEngine` and authenticate by a header token, or drop `api`/`cors` and keep CSRF.

### Added

- `IGNIS_API_BODY_BUDGET_MB` (64 MB by default): bodies of `api: true` routes share one node budget, counted
  as they are read on the wire and again as gzip inflates them, released when the request ends (also on a
  dropped connection or when the request deadline ends a hanging body). Over the budget the route answers `503`
  with `Retry-After`. A value other than an integer ≥ 1 stops the node at start-up.
- `IGNIS_REQUIRE_RUNTIME_ROLE=1` (opt-in): a node whose database role owns any engine table refuses to start
  instead of only warning — checked before the schema sync, so a refused node runs no DDL; any value other than
  empty or `1` also refuses to start. `tool/runtime_role.sql` holds the owner + runtime role recipe from `SECURITY.md`.
- CI `scan` job: `gitleaks` on the pushed / PR commits and `osv-scanner` on `pubspec.lock` (actions pinned by
  SHA); exception policy in `SECURITY.md`, "CI scans". gitleaks false positives are allowed by path in
  `.gitleaks.toml` (test fixtures), not by SHA-bound fingerprints.

### Documentation

- `SECURITY.md`: a "Supported versions" table (latest 0.2.x only); "Notes for app authors" on template output
  limits (`~`, `replace`, functions in the model) and on `Orm.readAll` / `CustomerAccounts.list` without
  `LIMIT`; the backend TLS profile added to the open owner decisions.

### Fixed

- `Redis.delMany` sends one `DEL` per key: a multi-key `DEL` across hash slots failed with `CROSSSLOT` on
  Redis Cluster, and the session / permission cache cleanup after a password change quietly did nothing.
- A customer password reset checks the password fingerprint on the token value its script consumed, not on an
  earlier read: a password change committed between the two now ends the link as well.
- The elevated-block guard checks the query in the same synchronous step that sends it (after the `await` that
  opens the request transaction, and again after `runTx`'s `SAVEPOINT`), and the block counts as raised before
  its `set_config` is sent: a query issued just before the block, while the transaction was still opening, could
  pass the check and then run with the elevated context. A refused un-awaited query ends its request with `500`
  (the `Engine.guarded` zone), not the process.

## 0.2.0 — 2026-11-19

Hardening release after an external review and its follow-up. Details in `SECURITY.md`.

### Security

- Elevated blocks (`Db.asSystem` / `Db.asPlatform`) inside a request restore the request's own context
  instead of a value read back from the database. The zone carries the block itself (with an `active` flag),
  so a Future that outlives its block no longer runs on the parent's elevated path; parallel blocks of one
  request — top-level or nested — are serialized, each restoring its parent's (or the request's) context.
  A block waiting over 30 s for its turn (e.g. a nested block awaited by its parent's sibling) gets a
  `StateError` instead of hanging. Tests cover overlapping, un-awaited and outliving blocks.
- `@Cached` mirror is invalidate-on-write and read-through: writes only delete the Redis key (right away and
  again after the transaction ends, commit or rollback), a session with uncommitted writes reads past the
  mirror and never fills it, and a reader fills it under a `SET NX` lease, so an older value read in
  parallel with a write is not stored. Mirrored `DateTime` values are UTC; an unparsable entry is a miss.
  `@Cached` is refused on every table under row-level security.
- Template rendering escapes a `MapEntry` in the model (`map.entries.toList()`) and every interpolated value
  that is not a string, number, bool or `Html` (objects with their own `toString()`, exceptions,
  records), also inside printed collections and in the `string` / `join` filters. Macros and `Html` are
  unchanged; the `~` operator is not covered (`SECURITY.md`).
- Start-up warning when a backend host (PostgreSQL, Redis, S3) is outside loopback while its TLS is off, and
  for a remote PostgreSQL with `IGNIS_DB_SSL=require` (certificate not verified).
- `IGNIS_TRUSTED_PROXIES` entries must be IPs or CIDRs: a host name, garbage or a `/0` prefix stops the node;
  `none` is accepted in any case.
- Start-up warning when the database role owns the engine tables while `IGNIS_SCHEMA` is not `update`;
  `SECURITY.md` has ready SQL for an owner (migrations) + runtime role (DML grants, `IGNIS_SCHEMA=validate`).

### Breaking

- `IGNIS_TRUSTED_PROXIES` is required: unset or empty, the node refuses to start with a message saying what
  to set. Behind a reverse proxy set the proxy's IPs/CIDRs; with clients connecting directly set
  `IGNIS_TRUSTED_PROXIES=none` (the previous default behaviour).

### Changed

- `Db.release()` / `Db.commit()` inside an elevated block throw `StateError`, and so does an elevated block
  that waits too long for its turn; an error in the block body is no longer masked by the context reset.
- `@Cached` on an entity whose table is under row-level security stops the node (`StateError`).
- `@Cached` writes invalidate the mirror instead of writing it; the next read refills it.
- `{{ x }}` with `x == null` prints an empty string (it used to print `null`).
- The default platform tenant is named `Platform`; the login page title has its own i18n key
  (`ignis.login.title`) instead of the submit button label.
- `IGNIS_MAX_INFLIGHT` other than an integer ≥ 1 stops the node (it used to fall back to 512 silently).
- `Schema.sync` and `Seed.seed` take the start-up lock with `pg_try_advisory_lock` in a loop: a wait is
  logged ("waiting for start-up lock") and gives up after 5 minutes; `Ignis.start` holds one lock around both.
- `pubspec.yaml` description is in English.

### Added

- Key rotation: `IGNIS_KEY_PREVIOUS` (decryption tries the current key, then the previous one) and
  `bin/rekey.dart`, which re-encrypts settings secrets and TOTP seeds under the current key — idempotent,
  reports the number of records, exits with 1 when a value is readable with neither key. The ciphertext
  format is unchanged. A malformed `IGNIS_KEY_PREVIOUS` stops the node.
- Backpressure: `IGNIS_MAX_INFLIGHT` (512 by default) — requests above it get `503` with `Retry-After`
  before routing (logged like other requests, at most one line a second); a request that cannot get a pool
  connection in time also gets `503` instead of `500`. This is a coarse limit, not a per-client quota.
- `bin/rekey.dart` counts only rows it actually updated (a value changed meanwhile is reported, not counted)
  and writes an audit log entry for each run.
- CI: GitHub Actions running `dart analyze`, the tests without a database and `tool/pg_test.sh`, each test
  file under a 300 s timeout; actions pinned to commit SHAs; Dependabot for `pub` and `github-actions`.
- Destructive PostgreSQL tests run only with `IGNIS_PG_TEST=1` (set by `tool/pg_test.sh`) against a database
  whose name contains `test`; otherwise they skip with a message, so a shared database is never touched.

### Fixed

- Nodes starting at the same time on a fresh database no longer race on `CREATE TABLE` / `ADD COLUMN`
  and the initial admin account: `Schema.sync` and `Seed.seed` run under one start-up advisory lock; an
  error in them is no longer masked by a failed unlock.
- `DateTime` fields read from the `@Cached` mirror come back as `DateTime`, not strings.
- Runtime messages and comments in `lib/` are in English; the empty partial-index hook in `schema.dart` is
  gone.
- Documentation: `SECURITY.md` covers PostgreSQL ≤ 14 (`REVOKE CREATE ON SCHEMA public`), the rolling-restart
  window of key rotation and the `~` template operator; it matches the code on the `users` policy, the README says which tests skip
  themselves without a database or Redis, the `@SessionSynced` Redis key is described correctly.

## 0.1.1 — 2026-11-18

### Added

- Configurable Content-Security-Policy: `Ignis.start(extraCsp: {...})` adds sources per directive to the
  base policy (e.g. an image host, `font-src`, `'wasm-unsafe-eval'` in `script-src`, `worker-src blob:`).
  Unknown directives, malformed sources and `'unsafe-inline'`/`'unsafe-eval'` in script directives abort
  start-up. Without it the policy is unchanged.
- The page header, error pages, static `.html` files and the `<meta>` in the package layouts all use the
  same computed policy (`Engine.csp`).

## 0.1.0 — 2026-11-18

First public release, after the security and performance review. Details in `SECURITY.md`.

### Security

- Tenant isolation: row-level security is required at startup, policies are checked by fingerprint and
  the read policy on `users` no longer exposes platform accounts to tenant contexts.
- The per-request transaction is lazy and system/platform context is transaction-local (safe behind a
  transaction-mode connection pooler).
- Sessions are revocable without Redis (per-account session epoch); cache invalidation and session
  teardown run after the request transaction ends.
- Login: rate limits per account+IP and per IP (IPv6 keyed by /64), soft per-account delay, constant
  bcrypt cost for unknown accounts, unknown logins never written to the audit log.
- Second factor: enabling or disabling it on your own account requires the password, attempt counter is
  fail-closed, replay protection is atomic, the pending secret is encrypted in Redis.
- CSRF is enforced for every non-API method other than GET/HEAD/OPTIONS, decided per route.
- Uploads: rejected before the body is read (size, CSRF cookie, session), bounded memory budget, storage
  quota re-checked under a lock, safe object-key extensions.
- Response hardening: CSP header on every HTML response, COOP, Permissions-Policy; redirects never carry
  a foreign host; panel scripts no longer assign `innerHTML`.
- Signed values are bound to a purpose with a derived HMAC key; settings fields are validated on save.

### Performance

- In-memory domain map, permission packages grouped once, keyset pagination for the audit log and
  paginated file lists.
- Static files: cached gzip, ETag and 304 for all assets; fewer per-request recomputations on the hot path.
- Uploads do not hold a database connection while transferring to object storage.

### Notes for apps

- Cookies use the `__Host-` prefix (`__Host-ignis_session`, `__Host-ignis_csrf`, `__Host-ignis_customer`),
  so HTTPS is required outside `localhost`.
- Passwords must be at least 10 characters.
- The node refuses to start when the database role is a superuser or has `BYPASSRLS`.
- A trivial `IGNIS_KEY` (one repeated character) is rejected at startup.
- CSRF tokens are now required on PUT/PATCH/DELETE form routes, not only POST.
- `Storage.files` returns at most 50 entries per call (`limit`/`from` for paging).
- `Signature.textValue(target, text)` takes a purpose label.
- Whole-request deadline `IGNIS_TIMEOUT_S` defaults to 120 s; routes without a body limit get a shorter one.
- The node binds to `127.0.0.1` by default (`IGNIS_BIND` to change).
- A database created by a pre-release build is upgraded in place on start-up (`engine/migration.dart`,
  one transaction, idempotent).
