# Technical Design — Operations, Logging & Access

**Status:** Draft
**Companion to:** `01-domain-model.md`

This document covers the operational layer beneath the domain model:
logging, access control, backups, secrets, and the deployment shape.

**Scope note:** the application stack is not yet chosen. Everything here is
stated stack-agnostically, with framework-specific notes marked where the
choice matters. The logging and access model is deliberately the lightest
option that satisfies the requirements — heavier tooling is deferred to
v2 (§7).

---

## 1. Requirements

Derived from the domain model, in priority order.

| # | Requirement | Source |
|---|---|---|
| R1 | Operators can view logs conveniently | Discussion |
| R2 | Log viewing is **not** equivalent to database access | Discussion — the separation is the point |
| R3 | Bearer tokens never reach a log store | §11.7 domain model |
| R4 | No IP addresses or user agents stored in the application data | §11.6 domain model |
| R5 | Backups are encrypted, access-separated, and restore-tested | §6 below |
| R6 | Secrets are never in the repository | §5 below |
| R7 | Deployment is zero-downtime and revertible | §8 below |
| R8 | The system can run on a single small VPS | Brief |

**Non-requirements (explicitly out of scope for v1):**
- Centralised log aggregation across multiple hosts (there is one host)
- Log analytics, dashboards, or alerting beyond "is it up?"
- Multi-region or multi-host failover
- Log shipping to a third-party platform

---

## 2. Architecture overview

```
                    Internet
                       │
                 ┌─────▼─────┐
                 │   nginx   │  TLS termination, static assets,
                 │  (proxy)  │  token redaction, access logs
                 └─────┬─────┘
                       │ HTTP over loopback
                 ┌─────▼─────┐
                 │   app     │  Django / Rails / Node
                 │ (server)  │  session handling, business logic
                 └─────┬─────┘
                       │ Unix socket / local TCP
                 ┌─────▼─────┐
                 │ Postgres  │  on the same host
                 └─────┬─────┘
                       │
                 ┌─────▼─────┐
                 │  backups  │  encrypted, off-host, bounded retention
                 └───────────┘
```

Everything runs on **one VPS**. The app and database share a host but are
separated by process, credentials, and filesystem permissions.

---

## 3. Logging

### 3.1 Choice for v1: local files, viewed over SSH

**Decision: no log shipping, no hosted log platform, no error tracking
service in v1.**

Rationale, in the spirit of "lightest thing that works":

- There is **one host**. Centralised aggregation exists to correlate
  across hosts; with one, the benefit is near zero.
- A hosted log platform would mean PII (potentially) leaving the host and
  a third-party dependency for a club that does not need it.
- The separation-of-privilege goal (R2) is achieved differently — see
  §3.4 — without shipping anything.

**What replaces convenience?** Direct access over SSH:

```bash
ssh club-bookings
sudo tail -f /var/log/nginx/access.log
sudo journalctl -u bookings -f
```

This is adequate for the expected volume (tens to hundreds of requests
per day). It is not convenient for a non-technical committee member, but
v1 does not require non-technical log access.

### 3.2 What is logged

| Source | Content | Retention |
|---|---|---|
| nginx access log | Method, path (token redacted), status, response time, request size | 30 days |
| nginx error log | Startup failures, upstream errors | 30 days |
| Application log | Errors, warnings, notable state transitions | 30 days |
| Postgres log | Errors, slow queries | 14 days |

**Application logs are written to stdout/stderr and captured by the
process supervisor** (systemd), which writes them to the journal. This
is the default behaviour of all three candidate stacks.

**Booking lifecycle events are NOT application logs.** They live in the
`BookingEvent` table, which is the auditable record (§9 domain model).
Application logs are diagnostic and disposable; `BookingEvent` is
permanent. Mixing these would be a mistake — logs get rotated and
deleted, and the audit trail must not.

### 3.3 Token redaction (R3)

**Applied at the nginx layer, at log write time.** The log file on disk
never contains a raw token.

Both directives must live in the `http` block, and the `map` must be
declared before the `log_format` that references its result.

```nginx
# --- http block ---

# Redact the bearer token from the request path.
# Named capture group is used to keep the rest of the path readable.
map $uri $uri_redacted {
    ~^/bookings/(?<booking_token>[^/]+)$  "/bookings/[redacted]";
    default                              $uri;
}

log_format main
  '$remote_addr - $remote_user [$time_local] "$request_method '
  '$uri_redacted $server_protocol" $status $body_bytes_sent '
  '$request_time "$http_user_agent" "$http_referer"';
```

Notes on the regex:

- Anchored with `^...$` so it matches only the exact token path and
  does not accidentally match a longer path that merely starts with
  `/bookings/`.
- The token is a single path segment, so `[^/]+` is sufficient.
- If booking sub-paths are added later (e.g. `/bookings/{token}/cancel`),
  the map must be extended to match them — **a new route is a new
  redaction rule**. This is the most likely way redaction silently
  breaks.

**Resolved by the stack decision (`03-stack.md` §6.3): the cancel route
does not use a path sub-segment.** The cancellation flow posts the token
in the request body:

```
POST /bookings/cancel     body: token=abc123&reason=guest_requested
```

The existing rule does not match `/bookings/cancel` (it is not
`/bookings/{token}`), so the literal path is logged and contains no
secret. This avoids adding a second redaction rule, and keeps the token
out of the URL entirely for that route.

**Rule to preserve: do not add `GET /bookings/{token}/cancel`.** Any
new token-bearing route must either use a shape the existing rule
already covers, or carry the token in the request body.

**Do not log `$request_uri`** — it includes the query string, which
would reintroduce the raw token. `$uri` is the normalised path, and is
the only path variable used above. (This constraint is the reason the
token stays in the path rather than the query string — see
`03-stack.md` §6.2.)

**Also required:**
- Application logs must not log full request URLs containing tokens, or
  request bodies containing contact details.
- Exception reports must not embed the request URL verbatim.

**Verification.** After any nginx config change, and as a routine check:

```bash
# Should print nothing:
grep -rE '/bookings/[A-Za-z0-9_-]{20,}' /var/log/nginx/

# Should show the redacted form:
tail -5 /var/log/nginx/access.log
```

Making this a deploy-time check is worthwhile — a redaction regression
is silent, and the only way to notice is to look.

### 3.4 Separation of privilege without a log platform

R2 asks that log access and database access be different capabilities. On
a single VPS with logs on disk, "read the log file" and "run `psql`" are
both "shell on the host" — so we create the separation with **filesystem
permissions and a read-only role**, not with a hosted platform.

**Log access — a committee member (non-operator):**

- SSH access with a restricted key, forced command:

  ```
  command="/usr/local/bin/log-viewer",no-port-forwarding,no-X11-forwarding \
    committee@club-bookings
  ```

- `log-viewer` is a small wrapper that tails the allowed log files and
  nothing else. The account has no shell, no database credentials, no
  access to the app's environment file, and no sudo.

**Database access — a developer/operator:**

- Full SSH, `psql` via the app's credentials, or a Postgres superuser role
  that is not the app's runtime role.

**What this achieves:**

| | Committee member | Developer |
|---|---|---|
| Read nginx/app logs | ✓ (restricted command) | ✓ |
| Read database | ✗ | ✓ |
| Read app secrets | ✗ | ✓ |
| Change configuration | ✗ | ✓ |
| Delete data | ✗ | ✓ |

The committee member cannot reach the database even with the host's log
access, because log access is a forced-command wrapper, not a shell.

**If this proves cumbersome in practice**, the v2 escape hatch is to ship
redacted logs to a hosted platform (§7) — which gives the same
separation with less shell configuration, at the cost of a third-party
processor and PII leaving the host.

### 3.5 Not storing IPs and user agents (R4)

The application must not persist IP addresses or user agents. Note that
the **nginx access log does contain IPs by default** — that is
operational logging, not application data storage, and is covered by the
30-day retention in §3.2.

To keep this honest:
- The application code must not write IPs or user agents into the
  database (no `created_ip`, no `actor_event.ip_address` — confirmed
  absent from the domain model).
- Application exception reports should not include client IPs.
- If a request-IP log is considered too much, the nginx access log can
  drop `$remote_addr` — but keeping it is normal practice and helps
  diagnose abuse. **This is a deliberate distinction between operational
  logs (short retention, operational access) and application data (no
  storage).**

### 3.6 Log rotation

- **nginx**: `logrotate` on the standard Debian/Ubuntu path, daily
  rotation, 30 days retained, compressed after rotation.
- **systemd journal**: `SystemMaxUse=200M` and `MaxRetentionSec=30d` in
  `journald.conf`.
- **Postgres**: Debian's default logrotate config handles this.

Both are the distribution defaults; verify rather than assume.

---

## 4. Database

### 4.1 Connection and exposure

- Postgres listens on `localhost` only. `listen_addresses = 'localhost'`
  in `postgresql.conf`.
- The app connects via a Unix socket in `/var/run/postgresql`, which
  enforces filesystem permissions as an additional layer.
- No `pg_hba.conf` rule permitting non-local connections.

### 4.2 Roles

| Role | Purpose | Rights |
|---|---|---|
| `bookings_app` | Runtime | `SELECT`/`INSERT`/`UPDATE` on tables; `SELECT` on sequences. **No `DELETE` on `booking_events`** (see below). |
| `bookings_migrator` | Migrations | Schema owner rights; used only at deploy time with a separate credential. |
| `bookings_admin` | Human DB access | Read/write for ad-hoc queries and exports; not used by the app. |
| `bookings_owner` | Superuser | Only for `pg_dump` and restore operations. |

**Enforcing append-only on `booking_events`:**

```sql
REVOKE UPDATE, DELETE ON booking_events FROM bookings_app;
```

Plus a trigger as defence in depth, so the constraint holds even if the
grant is accidentally widened:

```sql
CREATE FUNCTION booking_events_immutable() RETURNS trigger AS $$
BEGIN
  RAISE EXCEPTION 'booking_events is append-only';
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER booking_events_no_update
  BEFORE UPDATE OR DELETE ON booking_events
  FOR EACH ROW EXECUTE FUNCTION booking_events_immutable();
```

This is the §9 domain-model requirement enforced at the storage layer.

### 4.3 Encryption at rest

**Decision: rely on disk-level encryption, not application-level column
encryption.**

- The VPS's storage is encrypted at the host level (most providers
  encrypt volumes by default — verify for the chosen provider).
- Backups are encrypted independently (§6).

#### Why contact fields are stored in plaintext

`contact_name`, `contact_email`, and `contact_phone` are stored
unencrypted, indexed, and readable by the application and by admins with
database access. This is deliberate.

**Email specifically must be plaintext**, because:

- It is the **delivery target**. Encrypting it would require decryption
  at send time, so the plaintext exists in memory anyway — no gain, only
  complexity.
- It is the **lookup key**. The admin "find bookings by email" feature
  (§7.4 domain model) requires `WHERE contact_email = ?`. A hash cannot
  support this (hashing only works in the forward direction); searchable
  encryption is a research-grade undertaking with known leak patterns.
- It is a **data-subject access and correction target** — the club must
  be able to show what it holds and update a changed address.
- It is **not a secret**. An email address is not a credential or a card
  number. The club already holds it in its email provider, membership
  records, and post.

**Encrypting one field while leaving the rest plaintext would be
security theatre.** In a database dump, the name, phone, booking dates,
free-text notes, and audit trail would all be readable. Hardening
`contact_email` alone would not meaningfully reduce the exposure of
the record as a whole.

#### What actually protects the database

Protection comes from **who can reach the database at all**, not from
column types:

| Control | Protects against |
|---|---|
| Disk-level encryption (host provider) | Stolen disk, decommissioned hardware |
| Encrypted backups (§6) | Stolen backup, backup-provider breach |
| Postgres never listening publicly (§4.1) | Remote scanning, opportunistic access |
| Separate least-privilege app role (§4.2) | SQL injection, app compromise → limited blast radius |
| SSH-only human access | Everything remote |
| `REVOKE UPDATE, DELETE` on `booking_events` (§4.2) | Audit trail integrity |

#### Revisit triggers

Column-level encryption becomes worth considering if:

- The club's risk appetite changes materially (commercial use, other
  customers, higher-value transactions).
- A field is identified as sensitive enough to warrant isolation.
  `contact_phone` is the lowest-cost candidate — it is never searched,
  so it can be encrypted without breaking any query. Free-text fields
  (`special_notes`, `explanation`) would be the highest-value candidate
  if the club starts recording health or accessibility information
  there.
- The database moves to a separate host and the network path becomes
  part of the threat model (though TLS on the connection is the answer
  there, not column encryption).

**Do not "harden" `contact_email` without revisiting the search-by-email
feature and the email sending path.** A future maintainer should read
this section before adding encryption to a single field.

### 4.4 Postgres configuration

- `log_statement = 'none'` (default) — statement logging can place query
  parameter values, including contact details, into the Postgres log.
- `log_min_duration_statement = 1000` — log only slow queries, so
  performance problems are diagnosable without capturing every
  statement.
- `ssl = off` is acceptable **only** because connections are local. If
  the database is ever moved to a separate host, TLS becomes mandatory.

---

## 5. Secrets

### 5.1 Inventory

| Secret | Purpose | Rotation |
|---|---|---|
| `DATABASE_URL` | App → Postgres | On compromise |
| `SECRET_KEY` | Session signing, CSRF, token generation | On compromise |
| `MEMBER_BOOKING_CREDENTIAL` | The shared member credential (§7.1 domain model) | Annually, or on suspicion |
| `STRIPE_SECRET_KEY` | Payment processor | Via Stripe dashboard |
| `STRIPE_WEBHOOK_SECRET` | Webhook signature verification | Via Stripe dashboard |
| `EMAIL_API_KEY` | Transactional email | Via provider dashboard |
| `SENTRY_DSN` | Error tracking (if adopted, §7) | Via Sentry dashboard |

### 5.2 Storage

- Secrets live in an environment file owned by the app user, mode `0600`,
  outside the application directory:

  ```
  /etc/bookings/bookings.env
  ```

- The file is **not** in the repository. `.gitignore` covers `*.env`,
  `.env*`.
- The file is loaded by systemd via `EnvironmentFile=`. It is never passed
  as a command-line argument (visible in `ps` output) and never baked
  into the Docker image.
- If Docker is used, secrets are mounted at runtime, never `ENV`-ed at
  build time.

### 5.3 `SECRET_KEY` derivation

`SECRET_KEY` is the root of several things (session signing, CSRF, and
where relevant token generation). It should be generated once with a
cryptographically secure source and stored like any other secret:

```bash
python3 -c "import secrets; print(secrets.token_urlsafe(64))"
```

**Do not** derive it from a non-secret value (hostname, database name,
a git commit hash). Those are guessable and rotate unpredictably.

---

## 6. Backups

### 6.1 Requirements

Backups are a full copy of the database — all PII and all live token
hashes. They are the second-highest-value asset after the live database.

| Requirement | Reason |
|---|---|
| Encrypted at rest | A backup copy of unencrypted PII must not exist in the clear |
| Credentials separate from the app | The app shouldn't be able to read every backup |
| Retention bounded and expiring | A backup retained indefinitely is a permanent liability |
| Restore tested | An untested backup is a hypothesis, not a backup |
| Off-host | Losing the VPS must not lose the data |

### 6.2 Approach

- **Encrypted dump:** `pg_dump` piped through `gzip` and encrypted
  (`age` or `openssl enc -aes-256-gcm`) before upload.
- **Destination:** S3-compatible object storage (AWS S3, Cloudflare R2,
  Backblaze B2, or equivalent) with server-side encryption and bucket
  versioning off.
- **Credentials:** a dedicated access key with write-only access to the
  backup bucket, stored in the same env-file mechanism (§5.2). Not the
  same key used by the app for anything else.
- **Schedule:** daily, via `cron` or a systemd timer.
- **Retention:** lifecycle rule — daily for 30 days, weekly for 12
  months, then expire. Enforced at the bucket, not by a cleanup script
  (a cleanup script that fails silently means unbounded growth).

### 6.3 Restore testing

Monthly, on a throwaway machine or container:

```bash
# 1. Download the most recent backup
# 2. Decrypt
# 3. Restore into a scratch database
createdb bookings_restore_test
gunzip -c backup.sql.gz | psql bookings_restore_test
# 4. Verify
psql bookings_restore_test -c "SELECT count(*) FROM bookings;"
psql bookings_restore_test -c "SELECT count(*) FROM booking_events;"
```

If this isn't run periodically, it isn't a backup — it's a hope.

### 6.4 What is *not* backed up

- **Uploads/photos** (if stored on local disk) — either use object
  storage directly, or include them in the backup. Local-disk uploads
  without a backup plan are a common data-loss source.
- **The secret file** — `/etc/bookings/bookings.env` must be backed up
  **separately and more carefully** (it contains the encryption keys for
  the backups). A password manager or a separate, tightly-held encrypted
  copy is the right home for it.

---

## 7. Deferred to v2

| Item | Trigger to revisit |
|---|---|
| Hosted log platform (Grafana/Loki, Better Stack) | Non-technical log access is actually needed; or the forced-command SSH wrapper proves too fiddly |
| Error tracking (Sentry) | Debugging production issues becomes painful; or a second host is added |
| Log alerting (uptime checks, error alerts) | The club wants to be told when something breaks rather than find out |
| Multi-host / blue-green deploy | Scaling beyond one VPS, or the deploy window becomes a problem |
| Postgres read replica | Read-heavy reporting becomes slow |

**Note on Sentry specifically:** it is a third-party processor that would
receive request URLs (including tokens unless explicitly scrubbed) and
stack traces. Adopting it requires scrubbing configuration *and* a
privacy-policy mention. It is not in v1 partly for this reason.

---

## 8. Deployment

### 8.1 Shape

- Single VPS, Ubuntu LTS (or equivalent).
- nginx in front of the app server.
- App managed by **systemd** (or Docker Compose if that suits the
  chosen stack — see §9).
- Postgres managed by the distribution, or as a container.

### 8.2 Zero-downtime deploy

The pattern, regardless of stack:

1. Build the new version
2. Start it on a second port (or as a second container)
3. Wait for its health check to pass
4. Switch nginx to the new one
5. Drain the old one (finish in-flight requests), then stop it

Tools that implement this for each candidate stack:

| Stack | Tool |
|---|---|
| Rails | Kamal (turnkey: images, deploys, SSL, logging) |
| Django | Kamal (stack-agnostic) or Docker Compose + a small deploy script |
| SvelteKit | Kamal (stack-agnostic) or Docker Compose |

**Kamal is the recommended default** for all three — it is stack-agnostic
and handles the deploy mechanics, leaving the project to supply a
Dockerfile.

### 8.3 Migrations

- Migrations run **after** the new version starts, **before** traffic
  switches.
- Migrations must be **backward compatible** with the running old
  version — i.e. an expand/contract approach:
  - Expand: add the new column/table, nullable, alongside the old one
  - Deploy code that writes to both
  - Contract: remove the old column in a later deploy
- Never rename or drop a column in the same deploy that stops using it.
- Take a backup before migrating (belt and braces — migrations should
  be safe, but).

### 8.4 Rollback

- Previous image/version is retained, so rollback is "deploy the
  previous version" — fast, no data change.
- **Caveat:** if a migration was not backward compatible, rollback
  requires a restore. This is why §8.3's expand/contract discipline
  matters — it keeps rollback code-only.

---

## 9. Open items

These are unresolved and will need decisions before implementation.

| # | Question | Why it matters |
|---|---|---|
| 1 | **Which stack?** | Determines the Dockerfile, migration tooling, deploy specifics, and how §3.2's app logging is captured |
| 2 | **Who gets log access?** | If only the developer, §3.4's forced-command wrapper may be unnecessary complexity |
| 3 | **Which VPS provider, and is NZ data residency available?** | §4.3 disk encryption, §10 privacy, and processor disclosure |
| 4 | **Is the club's data held in NZ or offshore?** | Privacy Act 2020 storage obligations; affects provider choice and the privacy policy |
| 5 | **Which email provider?** | A processor under the privacy policy; retention of message content matters because emails contain booking tokens (§11.7) |
| 6 | **Does the club have an existing privacy policy?** | Must exist before launch; discloses the club as controller and all processors |
| 7 | **Retention schedule for booking data itself** | Not yet decided (§10 domain model). Backups inherit the longest of these |
| 8 | **Where do lodge/room photos live?** | Object storage vs. local disk determines §6.4 |
| 9 | **Who are the admins, and how many?** | Determines whether `AdminUser` needs more than `super_admin`, and how seriously to treat access control |
| 10 | **Container or bare metal?** | Bare metal + systemd is simpler to reason about; containers improve isolation and deployment consistency |

---

## 10. Privacy summary

The system is a controller of personal information (booking contact
details) on behalf of the club. It uses processors: the VPS host, the
email provider, and the payment provider.

**Data minimisation commitments:**
- No IP addresses or user agents in application data (§11.6 domain model)
- No user accounts or behavioural tracking
- No card data — the payment provider handles it entirely
- Bearer tokens redacted before any log write (§3.3)

**A privacy policy must exist before launch**, disclosing:
- The club as controller
- The categories of personal information (contact details, booking
  details, audit trail of actions)
- The processors and what each receives — notably that the **email
  provider receives booking details and the access token** in every
  booking email
- Rights of access and correction
- Retention periods (once §9 item 7 is decided)

---

## 11. Related

- `01-domain-model.md` — the domain model this document supports
- Domain model §7 (authentication and identity), §9 (audit trail),
  §10 (compliance), §11 (decisions log)
- `03-stack.md` — the application stack this document is implemented on

---

## 12. Status against this document

The stack decision (`03-stack.md`) resolves several items in §9. The
remainder is unchanged.

| # | Question | Status |
|---|---|---|
| 1 | Which stack? | **Resolved** — Rails 8.1 + Ruby 3.4 + Postgres (stack §1) |
| 2 | Who gets log access? | Open — see `TODO.md` |
| 3 | VPS provider, NZ residency? | Open — must support Docker (Kamal requires it) |
| 4 | Data held in NZ or offshore? | Open — depends on #3 |
| 5 | Which email provider? | Open — Rails Action Mailer supports Resend or Postmark |
| 6 | Existing privacy policy? | Open — must exist before launch |
| 7 | Retention schedule? | Open — blocks the privacy policy |
| 8 | Where do photos live? | **Resolved** — object storage via Active Storage (stack §4.10) |
| 9 | Who are the admins, how many? | Open — no longer affects the stack |
| 10 | Container or bare metal? | **Resolved** — container, via Kamal (stack §5.1) |

**Stack-specific notes on this document:**

- **§3.2 — app logging.** Rails logs to stdout; container stdout is
  surfaced by `bin/kamal app logs -f`. Docker's size-based log rotation
  is not a 30-day cap — an exact retention mechanism is still needed
  (stack §5.6).
- **§3.3 — token redaction.** Unchanged, and now sits in front of
  Thruster rather than in place of it. nginx stays in the chain because
  the redaction must happen at log-write time (stack §6.1).
- **§4.2 — Postgres roles.** The `REVOKE` is applied by the migrator
  role; the runtime grants are set up out-of-band on the VPS, since
  migrations cannot assume the app role (stack §5.7).
- **§5.2 — secrets.** Kamal's `.kamal/secrets` mechanism satisfies the
  requirement: gitignored, outside the repository, injected at runtime,
  never in the image (stack §5.3). The §6.4 caveat still applies — the
  secret file holds the backup encryption keys and must be backed up
  separately and more carefully.
- **§8.2 — deployment.** Kamal is now the chosen mechanism, with the
  generated `config/deploy.yml` adapted in stack §5.2.
- **§8.4 — rollback.** `bin/kamal rollback` restarts the previous
  container but does **not** roll back the schema. The §8.3
  expand/contract discipline is therefore load-bearing, not advisory
  (stack §5.5).
