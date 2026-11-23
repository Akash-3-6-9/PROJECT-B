# Incident notes

One entry per issue. Commit hashes refer to this repo (`git log --oneline baseline..HEAD`).

---

## Issue 1: Website shows 502 Bad Gateway

- **Symptom:** every WordPress page returned 502.
- **How I found it:** `curl -skI https://localhost:8443/` gave 502. The `edge` logs showed it proxying to `web` fine, so I looked at `web`: its error log showed connection refused to `wordpress:9001`. PHP-FPM in the `wordpress` container listens on 9000.
- **Root cause:** `web/default.conf` sent FastCGI to `wordpress:9001`, a port nothing listens on. "Connection refused" (not a timeout) meant the host was reachable but the port was wrong.
- **Fix:** `fastcgi_pass wordpress:9000;` (194441b).
- **Verification:** home page returns 200 after the change.
- **Prevention:** run `nginx -t` plus a smoke request in CI after any vhost change; alert on 5xx rate at the edge.

---

## Issue 2: Too many redirects on wp-admin

- **Symptom:** `/wp-admin/` redirected endlessly.
- **How I found it:** `curl -skIL --max-redirs 6 https://localhost:8443/wp-admin/` showed the same `Location` repeating. The edge terminates TLS and talks plain HTTP to `web`, and WordPress has `FORCE_SSL_ADMIN` on.
- **Root cause:** the edge did not send `X-Forwarded-Proto`, so WordPress saw every request as HTTP and kept redirecting to HTTPS, which arrived as HTTP again.
- **Fix:** added `X-Forwarded-Proto $scheme` and `X-Forwarded-For` in the edge `location /` block (fdb4420). Result: 302 to `wp-login.php`, then 200.
- **Prevention:** when adding a TLS-terminating proxy, forward the scheme headers as part of the same change; add a redirect-chain check (`curl -L --max-redirs`) to smoke tests.
- **Note:** my first edit put the headers outside any `location` block and crash-looped the edge (`directive is not allowed here`). Lesson: always `nginx -t` before restarting.

---

## Issue 3: Sales report hangs the whole site

- **Symptom:** opening `/?bsf=report` made every other page hang.
- **How I found it:** PHP-FPM pool config (`php/zz-bsf-pool.conf`) was `pm = static` with `pm.max_children = 1`. The plugin's report page calls a slow upstream API (~8s, per the comment in `bsf-shop.php`).
- **Root cause:** one worker for the whole site. While it served the slow report, every other request queued behind it.
- **Fix:** `pm = dynamic`, `max_children = 10`, spare-server settings (4a8837f); removed duplicate `pm.*` keys left by my first edit (193e9ce). `request_terminate_timeout` and slow-log stay on.
- **Sizing note:** 10 workers x 128M (see Issue 4) = ~1.3 GB worst case; the README sizes the host at ~4 GB. Not load-tested. Workers x memory_limit must always fit RAM.
- **Prevention:** size pools from RAM / per-request memory, not by guess; monitor `pm.status` (active vs max children) and alert when saturated. A heavy endpoint like this report should get its own pool or be cached/queued, so it cannot starve the rest.
- **Not changed:** the report itself is still slow (plugin code is third-party, so I did not touch it).
- **Limitation:** ten concurrent report requests would still occupy all ten workers. Isolating the report (separate pool or an nginx rate limit) is not done.
- **Verification:** after-fix timing not recorded.

---

## Issue 4: Export orders gives a blank page / error

- **Symptom:** `/?bsf=export` returned a blank page.
- **How I found it:** `WP_DEBUG_DISPLAY` is off (correct for production), so the error was only in `wp-content/debug.log`: `Allowed memory size of ... exhausted`. Pool had `memory_limit = 48M`.
- **Root cause:** the export loads up to 50,000 rows into memory (comment in `bsf-shop.php`); 48M was too low, so PHP died with a fatal error and an empty body.
- **Fix:** `php_admin_value[memory_limit] = 128M` (0f299ec).
- **Verification:** export returned successfully after the change.
- **Prevention:** fatal-error alerting from PHP logs; a smoke test that hits export; stream/chunk large exports rather than raising limits forever.

---

## Issue 5: Order lookup takes forever

- **Symptom:** `/?bsf=orders&email=customer42@example.com` took ~3.5s (`curl -w %{time_total}`).
- **How I found it:** the page was slow only on the lookup, so I took the plugin's query and ran `EXPLAIN` in MariaDB: `type: ALL`, `key: NULL`, with `Using filesort`. The table has ~2,000,000 rows (the optimizer's estimate was stale at `rows: 62`, i.e. it believed the table was tiny; I did not run `ANALYZE TABLE`).
- **Root cause:** no index on `customer_email`, so every lookup was a full table scan plus a sort on `created_at`.
- **Fix:** composite index `(customer_email, created_at)`, equality column first then the sort column. Applied live with an online `ALTER` (`ALGORITHM=INPLACE, LOCK=NONE`) and added to `db/init/10-bsf-orders.sql` so fresh installs get it (c6ba930). Init scripts run only on an empty data directory, so both were needed.
- **Verification:** 3.50s before the fix (`curl` `time_total`); after-fix timing not recorded.
- **Prevention:** enable the slow query log and review it; `EXPLAIN` new queries before release; run `ANALYZE TABLE` after bulk loads.

---

## Issue 6: SaaS app at /app fails randomly

- **Symptom:** refreshing `/app` returned a 502 roughly every tenth request.
- **How I found it:** edge logs showed `connect() failed (111: Connection refused)` for `172.18.0.3:3000` followed by `upstream server temporarily disabled`. `app2` was listening on 3001 while the nginx upstream expected 3000.
- **Root cause:** two layers. (1) `app2` had `PORT: "3001"` in compose, so one of two backends always refused. (2) `proxy_next_upstream off;` stopped nginx from retrying the healthy backend, so users saw the failure directly. nginx also marks a failing upstream unavailable for `fail_timeout` (10s by default), so failures were intermittent rather than constant.
- **Fix:** `PORT: "3000"` for `app2` (74b5ac2); removed `proxy_next_upstream off;` so the default retry-on-error applies (6d89f89). Verified: 30/30 requests returned 200, served by both `172.18.0.2` and `172.18.0.3`.
- **Prevention:** compose healthchecks for both instances and `max_fails/fail_timeout` tuning; alert when a backend is marked down; keep retry behavior at the default unless there is a reason.

---

## Issue 7: Object cache plugin shows errors

- **Symptom:** the Redis object cache plugin reported errors; `debug.log` showed `Predis\Client->__call('set')` failures.
- **How I found it:** `redis-cli INFO memory`: `used_memory 1.07M`, `maxmemory 1.00M`, `maxmemory_policy noeviction`.
- **Root cause:** `maxmemory 1mb` with `noeviction`. Once full, Redis refuses writes under `noeviction`; the Predis `set` failures in `debug.log` are consistent with this (the OOM text itself was not captured). The cache could not store new entries, so WordPress fell back to the database.
- **Fix:** `maxmemory 256mb` and `maxmemory-policy allkeys-lru` (b2ec3b3). For a pure cache, evicting least-recently-used keys is the correct behavior. Verified: `CONFIG GET` returns the new values; `used_memory` reached 1.25M, above the old 1 MB cap, with the cache filling (`DBSIZE` 38).
- **Prevention:** compose sets no Redis memory limit; add one, and alert on `used_memory` and `evicted_keys`.

---

# Security findings (not reported)

## S1: Redis exposed with no authentication
- **Evidence:** `ports: "6379:6379"`, `bind 0.0.0.0`, `protected-mode no`, `requirepass` empty; `nc -vz localhost 6379` succeeded from the host.
- **Impact:** anyone who can reach the host can read, flush or write the cache and reconfigure Redis.
- **Fix:** removed the published port, `protected-mode yes`, password from `.env` via `--requirepass`, and `WP_REDIS_PASSWORD` for WordPress (3ec21d8). Verified: port refused, `PING` returns `NOAUTH`, cache still fills.
- **Note:** Redis still binds all interfaces inside the Docker network; access there is protected by the password, and the port is not published.
- **Prevention:** review published ports in compose; default to internal-only.

## S2: Hardcoded secrets in `docker-compose.yml`
- **Evidence:** DB root/user passwords and MinIO root credentials committed in plain text.
- **Fix:** moved to a git-ignored `.env` with `${VAR:?}` references and a committed `.env.example` (aac0c0f). Values unchanged so the running DB keeps working.
- **Follow-up (not done):** the old values remain in git history and were not rotated; in a real environment they must be rotated.
- **Prevention:** secret scanning (e.g. gitleaks) in CI; `.env.example` instead of literals.

## S3: DB credentials and debug log downloadable over HTTP (high)
- **Evidence:** `GET /.env` returned 200 with `DB_USER` and `DB_PASSWORD`; I confirmed the leaked password matched the live one. `GET /wp-content/debug.log` also returned 200.
- **Impact:** credential disclosure. The DB port is not published (`3306` is internal only), so the password alone is not usable from outside; exploitation would need a second foothold or password reuse. `debug.log` was also served (contents not inspected).
- **Root cause:** `setup.sh` wrote `/var/www/html/.env` into the web root, and the vhost had no rule blocking dotfiles or logs.
- **Fix:** nginx now denies dotfiles, `*.log|sql|bak|env` and `xmlrpc.php` (b28ba4a): 403/403/403, site still 200. `setup.sh` no longer writes the file, and the existing copy was removed (98f157c). Re-running setup does not recreate it.
- **Follow-up:** rotate the DB password in a real environment, since it was exposed.
- **Prevention:** never write secrets under the web root; deny dotfiles by default.

## S4: MinIO console reachable from the network
- **Evidence:** `0.0.0.0:9001->9001`, protected only by root credentials.
- **Fix:** bound to `127.0.0.1` (f6a5ba6).
- **Prevention:** bind admin consoles to localhost or a private network.

## S5: Edge upload limit mismatch
- **Evidence:** edge had the 1M default while the web tier allows 32M, so larger uploads would be rejected with 413 (before-state not tested).
- **Fix:** `client_max_body_size 32m` on the edge (ec4e659). After: a 5 MB POST no longer returns 413.
- **Prevention:** keep body-size limits consistent across tiers.

---

# Backup job review

- **Found:** (1) no `pipefail`, so a failed `mariadb-dump | gzip` still exited 0. With a deliberately wrong password the old pipeline printed `Access denied`, returned `pipeline_exit=0` and left a 20-byte `.gz`, and the script would upload it and print `done`. (2) no `--single-transaction`, so an inconsistent dump on a live site. (3) `mb ... || true` hid errors. (4) root DB user and MinIO root keys hardcoded. (5) no verification, retention, encryption or alerting. (6) database only; uploads are not backed up.
- **Fix (27a6d30):** `set -eu` + `pipefail`; `--single-transaction --routines --triggers --events`; credentials from env (`MYSQL_PWD`, not on the command line); `gzip -t`, minimum-size and "Dump completed" checks before upload; bucket created only if missing; `head-object` check after upload; temp file removed on exit. Verified: normal run uploaded 31,826,476 bytes with exit 0; with a wrong password the script exited 2 and did not upload.
- **Scope change:** `--all-databases` became `--databases wordpress`, which drops users and grants from the backup; deliberate, to allow a least-privilege account later.
- **Follow-ups (not done):** least-privilege DB user (SELECT, LOCK TABLES, SHOW VIEW, TRIGGER, EVENT) and a MinIO/IAM key limited to `bsf-backups/site-x/*`; S3 lifecycle retention; encryption (SSE-KMS or gpg); failure alerting; backing up `wp-content/uploads`; a scheduled restore test. **Untested:** restoring the dump into a scratch database has not been done.

---

# Found but not fixed

- `WORDPRESS_DEBUG: "1"` is still set (the log is blocked at nginx but debug mode should be off in production).
- WordPress admin password is hardcoded in `scripts/setup.sh` (`admin` user, guessable password).
- `edge/certs/localhost.key` is committed (self-signed localhost key, low risk; real certs belong in a secret store).
- Previously exposed secrets are still in git history; rotate them.
- No security headers or HSTS, no `limit_req` on `wp-login.php`, no explicit non-root `user`, `read_only` or `cap_drop` in compose (only the setup job sets `33:33`).
