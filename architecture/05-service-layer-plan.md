# Service Layer Slice — Target Resolution & Bed Allocation

**Status:** implemented; the parallel test-suite crash is fixed (see "The parallel test suite crash")
**Last updated:** 2026-11-30

## Scope

This slice covers **target resolution and bed allocation** only — the piece
with the most new mechanics and the least prior art (domain §4.5–§4.6).

Deliberately **out of scope**, deferred to later slices:

- Pricing calculator (three layers + frozen snapshots)
- Cancellation resolver and refund computation
- The public booking form / availability UI endpoint
- Admin UI, transactional email
- `AbandonPendingPaymentJob` (the 24-hour hold window is set, but nothing
  lapses it yet — a known gap, recorded in STATUS.md)

## Decisions taken

| Decision | Choice | Why |
|---|---|---|
| Slice scope | Allocation only | TODO item 6; pricing and cancellation are separate slices |
| Locking | `with_advisory_lock`, lodge-scoped | Domain §4.5 and stack §4.4 both specify it |
| Seam wiring | Service orchestrates; model stays clean | The model does not depend on `app/services` |
| Seeds | Add demo lodge + beds + rate card + policy | Pricing cannot be exercised end-to-end without a lodge |

## Domain rules implemented

| Rule | Source |
|---|---|
| For each request row, take that many free beds **of that kind**; smallest capacity first **within** a kind | §4.6, §11.16 |
| A kind that cannot be fulfilled → **refusal with explanation**, never substitution or silent reduction | §4.6, §11.16 |
| `party_size <= sum(capacity of allocated beds)`; may be less, never more | §4.6, §11.16 |
| `booking_kind = "lodge"` resolves to every **active** bed; a whole-lodge booking has **no** request rows | §3.9a, §4.5 |
| A whole-lodge booking is bookable only when **every** active bed is free; otherwise `WholeLodgeUnavailable` | §4.5 |
| Availability = no `BedAssignment` for that bed+date **and** no `LodgeClosure` covering it | §4.5 |
| Lock on the **lodge**; the lock serialises, the *check* produces the error | §4.5 |
| `Policy` gate: `allows_bed_target` / `allows_whole_target`; an inactive lodge (`active: false`) is refused regardless | §3.1, §3.6a, §4.6 |
| Assignment rows are **frozen** — never reassigned | §3.10 |
| `pending_payment` / `pending_admin_approval` write rows; `cancelled` / `abandoned` delete them | §4.4 |

**Note:** `architecture/03-stack.md` §4.4 still contains superseded wording
("take until the party's accumulated capacity is met"). `01-domain-model.md`
§11.16 flags this explicitly — the domain doc governs. The stack doc needs
a one-line correction.

## What was built

### Dependencies

- `Gemfile` — added `gem "with_advisory_lock", "~> 7.6"` (7.6.0 installed)

### Models

- `app/models/bed.rb` — added `scope :active`
- `app/models/lodge.rb` — added `effective_policy(on_date)` (respects
  `active`, `valid_from`, `valid_to`) and `active_beds`
  - `Lodge#policy` was left alone deliberately: it returns the row without
    regard to dates. Changing it would alter existing tested behaviour for
    no domain reason.
- `app/models/booking.rb` — seam comments updated to record that
  `BookingSubmitter` / `BookingReleaser` own the allocation and release.
  **No behavioural change to the model.**

### Services (`app/services/`)

| File | Role |
|---|---|
| `booking_service_error.rb` | Base class for domain errors |
| `bed_request_unfulfillable.rb` | A kind could not be fulfilled |
| `party_too_large.rb` | Party exceeds the chosen beds' capacity |
| `lodge_not_bookable.rb` | Policy does not permit this booking |
| `empty_bed_request.rb` | A bed-kind booking names no beds |
| `whole_lodge_unavailable.rb` | A whole-lodge request blocked by a held or closed bed |
| `availability/bed_availability.rb` | The one definition of "free" |
| `target_resolver.rb` | Policy gate + request shape |
| `bed_allocator.rb` | The allocation rule + assignment writes |
| `booking_submitter.rb` | Orchestration: lock, allocate, write, transition |
| `bed_release.rb` | Deletes the assignment rows, records `beds_released` |
| `booking_releaser.rb` | cancel / abandon / decline + release, in one transaction |

**Ordering decision:** allocation happens **before** the state transition.
If the request cannot be fulfilled, the booking stays in `draft`, no
`BedAssignment` rows are written, and no `requested` event is recorded — the
audit trail shows no trace of a request that never existed.

**Gaps closed during review.** The whole-lodge path originally returned
`group.beds` without consulting availability, so a whole-lodge booking could
quietly book a closed bed, or collide with the unique index when a bed was
already held. `BedAllocator#allocate_whole_lodge` now checks every active bed
and raises `WholeLodgeUnavailable` — a domain error, not a database one. The
policy gate also now refuses an inactive lodge (`Lodge#active` is the
soft-delete toggle); previously a deactivated lodge stayed bookable as long
as its policy row was active.

### Seeds

`lib/seeds.rb` and `lib/reference_data_seeder.rb` gained a demo lodge:

- "Demo Lodge" — 5 beds: 2 × bunk (cap 1), 2 × double (cap 2 and 3, so
  "smallest capacity first within a kind" has something to choose between),
  1 × triple
- A `PricingTable` with both `bed` and `lodge` cells
- A `Policy` permitting both bed and whole-lodge bookings

All idempotent, using the existing `find_or_create!` + `RecordNotUnique`
retry that the test suite's parallel workers need.

### Tests

`test/services/` — 64 new tests:

- `availability/bed_availability_test.rb` (12)
- `target_resolver_test.rb` (13)
- `bed_allocator_test.rb` (19)
- `booking_submitter_test.rb` (11)
- `booking_releaser_test.rb` (7)
- `booking_concurrency_test.rb` (2)

New builders in `test/test_helper.rb`: `build_booking_bed_request`,
`build_policy`, `build_bookable_lodge`.

The concurrency tests are the only non-transactional tests in the suite
(`use_transactional_tests = false`): the submissions run on separate
connections, so the winner's commit has to be visible to the loser. They
clean up by hand, using `TRUNCATE` to get past the append-only
`booking_events` trigger.

**All 64 service tests pass.** The pre-existing 146 model tests still pass.

## The parallel test suite crash (SOLVED — root cause found, fix applied)

**Symptom.** `bin/rails test` (the full suite, 204 tests) is intermittent.
Some runs pass in ~1s. Others **hang indefinitely**, and some die with a
native crash:

```
pg-1.7.0-arm64-darwin/lib/pg/connection.rb:1033: [BUG] Segmentation fault at 0x0000000100cdcb0a
CFUNC  :connect_start
```

### Root cause

**A native SIGSEGV inside libpq's GSSAPI (Kerberos) path**, not a defect in
the application code.

The macOS crash report's faulting stack is unambiguous:

```
EXC_BAD_ACCESS / SIGSEGV
  get_primary_name
  api_macos_ptcursor_next
  krb5_cccol_cursor_next      ← macOS Kerberos
  ... PG::Connection#connect_start
```

libpq attempts GSSAPI negotiation for the TCP host `localhost`, and the
macOS Kerberos implementation segfaults while resolving the principal
name. `pg` 1.7.0 is the **latest** release, so there is no gem upgrade
that fixes it.

### Evidence

| Variant | Result |
|---|---|
| Pre-slice commit `4fc14b7`, TCP | **6/6 runs OK** |
| Slice commit `dd490f4`, TCP | **1/6 runs OK** (5 hung) |
| Slice commit, `PGGSSENCMODE=disable` | **6/6 runs OK** |
| Slice commit, `PGHOST=/tmp` (unix socket) | stable |
| Slice commit, `PGGSSENCMODE=disable` via `database.yml` | **6/6 runs OK** |

So the slice is **not the cause** — but it adds enough concurrent database
work across the 8 parallel workers to tip libpq into the crashing GSSAPI
path intermittently. Before the slice there was not enough concurrent
pressure to reach it.

The connection is plain trust/password auth (roles `postgres` and
`ivanignatov`, no Kerberos), so **disabling GSSAPI encryption is safe
here**.

### The fix

`gssencmode: disable` is set in the **`default:` block** of
`config/database.yml`, so it applies to **every environment**, not just
development and test.

The scope was deliberately widened from the first proposal (dev/test only).
The deciding evidence:

- Production connects over a **Unix socket** (`/var/run/postgresql`,
  `architecture/02-operations.md` §4.1), which never performs a GSSAPI
  principal lookup, so the setting is inert there.
- `ssl = off` is documented as acceptable precisely because the connection
  is local (§4.4). Moving the database remote would use TLS by policy, not
  GSSAPI.
- Authentication is trust/peer/password against the four Postgres roles; no
  Kerberos realm exists anywhere in the deployment. There is no scenario in
  which GSSAPI encryption would be the desired transport.
- `gssencmode` survives a `DATABASE_URL` override: `UrlConfig` merges the
  URL hash *over* the YAML hash, so a key absent from the URL is preserved.

Putting it in `default:` also covers the `cache` and `queue` connections,
which inherit from `default:` via `&primary_production`.

`gssencmode` is a standard libpq connection parameter. Rails does **not**
pass arbitrary keys through unchecked — it whitelists against
`PG::Connection.conndefaults_hash.keys`, and that list **includes
`:gssencmode`**, so the setting reaches `PG.connect` intact. Confirmed at
runtime: the live adapter's `@connection_parameters[:gssencmode]` is
`"disable"`.

**Verification:** six consecutive full `bin/rails test` runs, all green
(204 runs, 550 assertions each). This is the fix.

The alternative considered was setting `PGGSSENCMODE=disable` in
`config/ci.rb`, which was rejected because it would leave local
`bin/rails test` runs broken for anyone who does not know to set the
variable.

### Other things ruled out

- *A second connection from the advisory lock.* Rails 8's
  `with_connection` reuses the thread's already-checked-out connection.
  Verified directly: inside a transaction, the connection object id is the
  same with and without the lock; pool usage stays at 1.
- *A leaked advisory lock session.* `pg_stat_activity` shows no stuck
  sessions after a hang.
- *Pool exhaustion.* `max_connections` is 100 server-side, the app pool is
  5, observed usage is 1 connection.
- *The advisory lock adding round-trips.* The submit path issues the
  expected queries and nothing extra.
- *The test file set.* `bin/rails test` with no arguments globs the same
  12 files as `bin/rails test test/models test/services`.

### Note on an earlier mis-diagnosis

An earlier version of this document recorded the crash as "possibly caused
by the advisory lock", based on the observation that stashing the slice
made the suite pass three times. That inference was wrong — the
intermittency meant three passes proved nothing. The bisect above
(`4fc14b7` vs `dd490f4`, six runs each) is the reliable comparison, and it
shows the slice *exposes* an environment-level libpq bug rather than
causing it.


## Verification status

| Check | Result |
|---|---|
| `bin/rails test test/services/` | 64 runs, 160 assertions, green |
| `bin/rails test test/models` | 146 runs, 425 assertions, green |
| `bin/rails test test/models test/services` | 210 runs, 585 assertions, green |
| `bin/rails test` (full, all directories) | **3/3 runs green** (210 runs, 585 assertions each) |
| `bin/rubocop` | clean (85 files, no offenses) |
| `bin/brakeman --quiet --no-pager --exit-on-warn --exit-on-error` | clean (0 warnings) |
| `bin/bundler-audit` | **50 findings — pre-existing, unrelated to this slice** |
| `bin/rails zeitwerk:check` | clean |
| `db/schema.rb` | **unchanged** — no migration was needed |
| `bin/rails db:seed` (repeated) | idempotent — counts do not grow |
| `env RAILS_ENV=test bin/rails db:seed:replant` | clean |

**The bundler-audit findings** were **50** pre-existing advisories in the
pinned dependency tree (1 Critical, 4 High). None relate to this slice.
`bundle update rails` → 8.1.4.1 cleared **41** of them, including the
Critical (`GHSA-f3w6-w445-fwh9`, Active Storage image analysis) and all the
High-severity Rails ones. **9 remain** — 7 in `puma` (8.0.2 → 8.0.3) and 2
in `net-ssh` (7.3.8 → 7.3.10), the latter pulled in by the deploy
toolchain (kamal/net-scp/net-sftp/sshkit). These need patch bumps in a
follow-up; they are unrelated to the service layer.

*Correction:* an earlier version of this document reported a single
`rails-html-sanitizer` finding. That was based on a stale advisory
database; `bin/bundler-audit --update` revealed the rest.

## Remaining work for this slice

1. ~~**Fix the parallel-suite crash** — add `gssencmode: disable` to
   `config/database.yml`~~ — **done.** Placed in the `default:` block
   (all environments); verified with six consecutive full-suite runs, all
   green.
2. ~~Confirm `db/schema.rb` is unchanged~~ — **done, unchanged.**
3. ~~Confirm `env RAILS_ENV=test bin/rails db:seed:replant` is idempotent~~
   — **done.**
4. ~~**Add a concurrency test** — two threads racing for the last bed at the
   same lodge: one succeeds, the other gets a domain error, not a
   `RecordNotUnique`. This is the test that proves the advisory lock earns
   its place.~~ — **done** (`test/services/booking_concurrency_test.rb`).
   Two tests: the race itself, plus a deterministic test that holds the
   lodge lock on a separate connection and shows the submission cannot
   proceed until it is released. The deterministic test was verified to
   fail when the lock is bypassed.
5. ~~`architecture/STATUS.md` and `architecture/TODO.md`~~ — **done.**
6. ~~Correct the superseded wording in `architecture/03-stack.md` §4.4~~
   — **done** (two places: the allocation rule in §4.4, and the test
   description in §7).

## Next slice (not started — to be chosen later)

Candidates, in the order they were discussed:

1. **Pricing services** — the three-layer computation (base price from
   `PricingTable` → member tier discount → `PricingOverride`s) and the
   frozen snapshot writers (domain §3.7, §3.8, §6). The demo lodge's rate
   card is seeded and waiting. Still unimplemented:
   `Policy.pricing_table_id` override, fall-through when the most specific
   table lacks a cell for the basis, and `applies_to_member_tiers`
   filtering.
2. **Booking-creation path** — what creates a `Booking` and its
   `BookingBedRequest` rows and submits it through the service. Smaller,
   and it unblocks the public booking flow and the admin UI.
3. **Cancellation services** — policy rule resolution, refund computation,
   the cancellation snapshot, and wiring `BookingReleaser` into the
   cancellation lifecycle (domain §3.15, §4.7).

## Carried-over items outside this slice

- `AbandonPendingPaymentJob` (domain §4.4) — the 24-hour hold window is
  set on entry to `pending_payment`, but nothing lapses it, so a pending
  booking holds its beds indefinitely.
- **Bundler-audit: 9 advisories remaining** after the Rails 8.1.4.1
  upgrade — 7 in `puma` (→ 8.0.3) and 2 in `net-ssh` (→ 7.3.10, via the
  deploy toolchain). Pre-existing and unrelated to the slice, but they keep
  `bin/bundler-audit` and therefore CI red. Patch bumps, own commit.

