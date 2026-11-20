# Service Layer Slice — Target Resolution & Bed Allocation

**Status:** implemented, but the parallel test suite is unstable (see "Open problem")
**Last updated:** 2026-11-08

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
| Availability = no `BedAssignment` for that bed+date **and** no `LodgeClosure` covering it | §4.5 |
| Lock on the **lodge**; the lock serialises, the *check* produces the error | §4.5 |
| `Policy` gate: `allows_bed_target` / `allows_whole_target` | §3.6a, §4.6 |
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

`test/services/` — 58 new tests:

- `availability/bed_availability_test.rb` (12)
- `target_resolver_test.rb` (12)
- `bed_allocator_test.rb` (17)
- `booking_submitter_test.rb` (10)
- `booking_releaser_test.rb` (7)

New builders in `test/test_helper.rb`: `build_booking_bed_request`,
`build_policy`, `build_bookable_lodge`.

**All 58 service tests pass.** The pre-existing 146 model tests still pass.

## Open problem: the parallel test suite crashes

**Symptom.** `bin/rails test` (the full suite, 204 tests) is intermittent.
Some runs pass in ~1s. Others **hang indefinitely**, and some die with a
native crash:

```
pg-1.7.0-arm64-darwin/lib/pg/connection.rb:1033: [BUG] Segmentation fault at 0x0000000100cdcb0a
CFUNC  :connect_start
```

**Not reproduced at baseline.** With the slice stashed, the suite passed
three consecutive runs (146 tests, 0.84s each). With the slice applied it
fails intermittently.

**Not reproduced in isolation.** Every service test file passes on its own,
and `test/services` + `test/models` together pass in parallel (204 runs,
0.93s). Only the *full* suite is unstable.

**Where the crash is.** `PG::Connection#connect_start` — libpq's
connection setup, in the `pg` 1.7.0 gem. This is native code; it is a
`libpq`/`pg` threading fragility, not a Ruby exception.

**What was ruled out.**

- *A second connection from the advisory lock.* Rails 8's
  `with_connection` reuses the thread's already-checked-out connection.
  Verified directly: inside a transaction, the connection object id is the
  same with and without the lock. Pool usage stays at 1.
- *A leaked advisory lock session.* `pg_stat_activity` shows no stuck
  sessions after a hang.
- *Pool exhaustion.* `max_connections` is 100 server-side; the app pool is
  5; observed usage is 1 connection.
- *The `pg` gem itself is not newly introduced* — it was already a
  dependency. What changed is **when** connections get created.

**Hypotheses still open.**

1. `with_advisory_lock`'s `transaction: true` path calls
   `transaction(requires_new: true)` internally in some code paths, and
   `blocking_lock_with_timeout` opens a **savepoint** and runs
   `SET LOCAL lock_timeout`. A savepoint inside a transaction that also
   does `insert_all` may interact badly with lazy transaction
   materialisation in Rails 8.
2. The advisory lock's `pg_try_advisory_xact_lock` query is the statement
   that *materialises* the transaction. That moves connection setup and
   query execution to a different point in the request, which may expose
   the `pg` bug.
3. The crash may need both the lock and the heavier seeding (the demo
   lodge now creates lodges, beds, pricing tables and policies in every
   parallel worker).

**Where to look next.**

- Try `with_advisory_lock!("...", transaction: true, blocking: true)` —
  the blocking path uses `pg_advisory_xact_lock` (a real wait) rather than
  `pg_try_advisory_xact_lock`, and takes a different code path.
- Try the session-scoped variant *inside* the transaction
  (`transaction: false`), so the lock is taken on the same connection but
  released explicitly.
- Try `SELECT pg_advisory_xact_lock(...)` directly on the connection,
  bypassing the gem, if the gem's transaction handling is the trigger.
- Try raising `RAILS_MAX_THREADS` / the pool size to see whether the crash
  is pool-geometry sensitive.
- Consider whether the gem is needed at all in v1: the unique index on
  `bed_assignments (bed_id, night_date)` is the *correctness* guarantee.
  The advisory lock only makes the *failure* clean (domain §4.5). The
  domain requires the clean failure, so it is wanted — but the
  implementation is open.

**Workaround while this is open.** `bin/rails test test/models test/services`
runs the whole suite reliably in parallel. Running the full suite serially
(`PARALLEL_WORKERS=1 bin/rails test`) is also reliable.

## Verification status

| Check | Result |
|---|---|
| `bin/rails test test/services/` | 58 runs, 125 assertions, green |
| `bin/rails test test/models` | 146 runs, 425 assertions, green |
| `bin/rails test test/models test/services` | 204 runs, 550 assertions, green (1.06s) |
| `bin/rails test` (full, all directories) | **intermittent — see above** |
| `bin/rubocop` | clean (83 files, no offenses) |
| `bin/brakeman --quiet --no-pager --exit-on-warn --exit-on-error` | clean (0 warnings) |
| `bin/bundler-audit` | **1 finding — pre-existing, not from this slice** |
| `bin/rails zeitwerk:check` | clean |
| `db/schema.rb` | **unchanged** — no migration was needed |
| `bin/rails db:seed` (repeated) | idempotent — counts do not grow |
| `env RAILS_ENV=test bin/rails db:seed:replant` | clean |

**The bundler-audit finding** is `rails-html-sanitizer` 1.7.1,
GHSA-h7wh-q2qr-458c ("Possible XSS via shared scrubber state in concurrent
rails-html-sanitizer calls", fix in >= 1.7.2). It is a transitive dependency
of Rails and was verified to be present at baseline with the slice stashed.
It is unrelated to this work and should be fixed separately by upgrading the
gem — `bundle update rails-html-sanitizer` will pull it in, but that is a
deliberate change to the Rails dependency tree and belongs in its own
commit.

## Remaining work for this slice

1. Fix or work around the parallel-suite crash.
2. Confirm `db/schema.rb` is unchanged (no migration was expected — every
   column and constraint the slice needs already exists). **Done — unchanged.**
3. Confirm `env RAILS_ENV=test bin/rails db:seed:replant` is idempotent.
   **Done.**
4. Add a concurrency test: two threads racing for the last bed at the same
   lodge — one succeeds, the other gets a domain error, not a
   `RecordNotUnique`. Not yet written.
5. `architecture/STATUS.md` and `architecture/TODO.md` — **done.**
6. Correct the superseded wording in `architecture/03-stack.md` §4.4 — **done**
   (two places: the allocation rule in §4.4, and the test description in §7).

## Next slice (not started)

The **pricing calculator** — the three-layer computation (base price →
member discount → overrides) and the frozen snapshot writers. The demo
lodge's `PricingTable` seeded above is the input for it.
