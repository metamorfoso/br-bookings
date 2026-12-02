# Service Layer Slice — Booking Creation & Hold Expiry

**Status:** planned (not implemented)  
**Last updated:** 2026-12-01  
**Predecessor:** `07-cancellation-services-plan.md` (cancellation services & draft discard)  
**Source of truth:** `01-domain-model.md` §3.9, §3.9a, §3.10, §4.2, §4.4,
§4.5, §5, §9, §11.19, §11.21; `03-stack.md` §4.9, §10 step 9;
`05-service-layer-plan.md`; `06-pricing-services-plan.md`;
`07-cancellation-services-plan.md`; `TODO.md` items 9–10.

> **Diagram:** `booking-creation-flow.html` — the input path, the two
> request shapes, the write set, the submit path, and the hold-expiry
> sweep.

---

## 1. Scope

Build the **booking-creation path** and the **hold-expiry sweep**:

1. **`BookingCreator`** — turn a validated intake (lodge, booking kind, bed
   mix, dates, party, contact) into a persisted **draft** `Booking` plus its
   `BookingBedRequest` rows, in one transaction.
2. **`AbandonStaleHolds` + `AbandonPendingPaymentJob`** — expire a
   `pending_payment` hold after the 24-hour window, releasing its beds and
   marking it `abandoned` (§4.4).
3. **Recurring wiring** — hourly schedule in `config/recurring.yml`.
4. **Hold window on approval** — start the 24-hour window when an admin
   approves a whole-lodge request, so approved bookings lapse like
   submitted ones.
5. **Tests and docs** — including the `bed_count` invariant, the hold
   window on both routes, and the limitations this slice closes.

### In scope

| Piece | Domain |
|---|---|
| Draft `Booking` creation from form values | §3.9, §4.5, §11.19 |
| `BookingBedRequest` rows written with the booking | §3.9a, §11.21 |
| `bed_count` = sum of the request rows (bed bookings) | §3.9a |
| `bed_count` = active bed count (whole-lodge bookings) | §3.9a, §4.5 |
| `price_basis` set explicitly at creation | §3.9, §11.19 |
| `requires_admin_approval` derived at creation | §3.9, §4.2 |
| Confirmation token minted at creation, hash stored | §3.9 |
| Policy gate at creation (same error submit would raise) | §3.6a, §4.5 |
| Accommodation-type guard | §3.3, §3.9 |
| 24-hour hold expiry, release, and `abandoned` | §4.4 |
| Hold window starts on admin approval | §4.2, §4.4 |
| System actor and identifier on expiry events | §9 |

### Out of scope

- The public booking form, controllers, views, and the availability
  preview endpoint (§4.5's form option list) — the next slice.
- Admin UI, the approval queue, and ActiveAdmin registrations. The
  `approve` transition itself is in scope.
- Transactional email; `BookingCreator` **returns the raw token** for a
  future mailer but sends nothing.
- Payment capture and `confirm`; the hold expiry only *abandons*.
- `CompleteBookingJob` (`confirmed → completed`) — a separate slice.
- Re-pricing, flat-rate overrides, and admin edits.
- Availability or price checks at creation. Both are checked at submit,
  under the lodge lock (§4.5).

### Explicitly not built

- No new columns, tables, states, or event types.
- No model-level `bed_count` validation (decision D3).
- No change to `BookingSubmitter`, `BookingPricer`, or `BookingReleaser`.
- No change to the AASM graph.

---

## 2. Why this is the next slice

- It is the only missing piece between the finished service layer and the
  UI slices: `BookingSubmitter` reads `bed_requests`, but nothing writes
  them (`STATUS.md`, "Known limitations").
- The public booking flow, the admin booking form, and the approval queue
  all start by creating a booking. Building either UI first would force
  this service to be written inside a controller.
- The hold window is already **set** by `BookingSubmitter` but nothing
  lapses it, so a `pending_payment` booking holds beds forever — a
  correctness bug in a booking system.
- It is testable without UI, mail, or a payment provider, and it closes
  the three related limitations in `STATUS.md` without touching the
  allocation, pricing, or cancellation engines.

---

## 3. What already exists

| Piece | State | Use in this slice |
|---|---|---|
| `Booking` | schema, validations, AASM, token helpers, audit callback | add a creation service; start the hold window in `approve` |
| `BookingBedRequest` | model, kind inclusion, count > 0, unique `(booking_id, kind)`, DB check | rows are written here |
| `TargetResolver#permitted_policy!` | policy gate + inactive-lodge refusal | reuse verbatim as the creation gate |
| `Lodge#effective_policy`, `Lodge#active_beds` | date-aware policy, active bed scope | whole-lodge count and policy gate |
| `BookingSubmitter` | allocate → price → transition under the lodge lock | unchanged; the flow calls it after creation |
| `BookingReleaser#abandon!` | `abandon` transition + `beds_released` + row deletion | reuse in the expiry sweep |
| `Booking#with_audit_actor` | actor override for audit events | system attribution on expiry |
| `Availability::BedAvailability#free_counts_by_kind` | per-kind free counts | the form's preview; **no new query needed** |
| `config/recurring.yml` | production schedule, Solid Queue | add the hourly entry |
| Test builders | `build_booking`, `build_policy`, `build_bookable_lodge`, … | extend with a creator builder |

### Gaps in the existing code

- No service creates a `Booking`; every test builds one by hand.
- No service writes `BookingBedRequest` rows.
- Nothing enforces `bed_count == sum(rows)` for a bed-kind booking.
- No `pending_expires_at` semantics exist at creation time (the submitter
  sets the window; creation leaves it `nil`).
- No expiry job; `pending_admin_approval` holds are correctly unbounded,
  but `pending_payment` holds never lapse.
- `Booking#approve` enters `pending_payment` without starting the hold
  window, so an approved whole-lodge request never expires
  (`STATUS.md`).
- No domain errors for malformed intake, an unoffered accommodation type,
  or a request supplied to a whole-lodge booking.

---

## 4. Decisions

Binding for the implementation.

| # | Question | Decision |
|---|---|---|
| D1 | Does creation also submit? | No — creation writes a draft; the caller submits |
| D2 | How is `price_basis` set? | Explicit mapping from `booking_kind` |
| D3 | Where is the `bed_count` invariant enforced? | In `BookingCreator`, not the model |
| D4 | What intake shape are requests? | `{kind => count}` or pairs; duplicates summed |
| D5 | What is a whole-lodge booking's `bed_count`? | The count of active beds at creation |
| D6 | Who decides the approval route? | `requires_admin_approval` is recorded; submit still keys on `booking_kind` |
| D7 | When is the confirmation token minted? | At creation; the raw value is returned once |
| D8 | Does creation write audit events? | No — the trail starts at `requested` |
| D9 | Is the accommodation type checked? | Yes — it must be offered by the lodge |
| D10 | Does creation check availability or price? | No — both are submit-time facts |
| D11 | How does the sweep behave? | Hourly, per-booking row lock, re-check inside the lock |
| D12 | Which event/actor does expiry record? | Existing `status_changed` + `beds_released`, actor `system` with a fixed identifier |
| D13 | When does an approved booking's hold start? | In the `approve` transition, with the same 24-hour window |

### D1 — Creation writes a draft; submission stays separate

`BookingCreator#call` returns a persisted `draft`. It does **not** call
`BookingSubmitter`.

The submit path already handles the ordering (allocate → price → transition),
the lodge-scoped lock, and pricing rollback semantics. Folding it into
creation would duplicate that ordering and widen creation's
responsibility. The public flow composes the two:

```ruby
result = BookingCreator.new(...).call
BookingSubmitter.new(result.booking).call
```

If submit fails, the draft row remains and can be corrected or discarded —
the lifecycle `DraftDiscarder` and `BookingNotSubmittable` support.

### D2 — `price_basis` is set explicitly at creation

The domain states that `price_basis` is **not derivable** from
`booking_kind` (§3.9, §11.19): keeping them separate lets a future policy
sell a lodge as a unit while pricing it per bed. The v1 mapping is a
constant in `BookingCreator`:

| `booking_kind` | `price_basis` |
|---|---|
| `bed` | `bed` |
| `lodge` | `lodge` |

Changing the rule means changing that constant.

### D3 — The `bed_count` invariant belongs to the creator

`bed_count` must equal the sum of `BookingBedRequest` rows for a bed-kind
booking (§3.9a). It is **not** added as a model validation, for two
reasons:

1. A whole-lodge booking has no request rows, and its `bed_count` is the
   number of active beds *at creation*. Deactivating a bed later
   legitimately changes that number, so a model validation would make a
   historical record invalid because of a later admin action.
2. A model validation would break every existing caller and builder that
   creates a `bed`-kind booking without request rows, including the
   allocation, pricing, and cancellation suites — churn in finished
   slices for no runtime benefit on the production path.

The invariant is enforced when the rows are written, and pinned by tests:

- the SQL `check (bed_count > 0)` already guards the rows;
- `BookingCreator` sets `bed_count` from the normalised request hash;
- a test asserts equality after creation and after submit.

The creator is the only production writer of request rows, so the
invariant has a single enforcement point.

### D4 — Intake shape and normalisation

`requests:` accepts either form, because the future form may submit
repeated lines:

```ruby
requests: { "double" => 1, "bunk" => 2 }
requests: [["double", 1], ["bunk", 2], ["bunk", 1]]
```

Normalisation, in order:

1. Coerce keys to strings. Accept an `Integer` value as-is. Accept a
   string value only when it matches `/\A[1-9]\d*\z/`, then parse it.
2. **Sum duplicate kinds** — a repeated line is the same request stated
   twice, not an error.
3. Reject everything else: a count that is **zero or negative**, a float,
   a numeric string with a decimal point, or a kind not in `Bed::KINDS`
   raises `InvalidBedRequest`. `2.5` and `"2.5"` are errors, not `2`.
4. An empty mix (`{}`, `[]`, `nil`) for a `bed` booking raises
   `EmptyBedRequest` (existing error).

When two lines collide, the merged count is what `bed_count` and the row
both record. The unique index on `(booking_id, bed_kind)` then cannot be
tripped by the form.

### D5 — Whole-lodge `bed_count`

A `booking_kind: "lodge"` booking has **no** request rows — "every active
bed" is a rule, not a list the member composed (§3.9a). Its `bed_count` is
`lodge.active_beds.count` at creation.

- Zero active beds raises `NoActiveBeds`; a whole-lodge booking with
  nothing to book is a configuration fault.
- Passing any `requests` with a `lodge` booking raises
  `LodgeBookingTakesNoRequest`: the shape is wrong, and silently ignoring
  the input would hide a form bug.
- The rows are **not** back-filled later. Like a bed request, the count is
  frozen at creation (§3.9a).

### D6 — `requires_admin_approval` is recorded, not yet authoritative

The field is derived at creation: `booking_kind == "lodge"`. The domain
describes it as "derived from the target kind and policy; admin can
override" (§3.9).

This slice records the derived value so the admin queue can filter on it,
but **`BookingSubmitter` continues to route on `booking_kind`**. Honouring
the flag would mean an admin override path and a change to tested submit
behaviour — an admin-slice concern, not a creation one. The two agree
under every v1 policy, so there is no inconsistency today; the plan records
that the submitter must switch to `requires_admin_approval` when the admin
override lands.

### D7 — The token is minted at creation

`bookings.confirmation_token_hash` is `NOT NULL`, and draft token rotation
is deliberately unaudited (`07`, D2). Generation at creation avoids a
second write and a transient `NULL`/dummy hash.

`BookingCreator` exposes a result object:

```ruby
BookingCreator::Result
  booking      # Booking, persisted, draft, hash stored
  raw_token    # String, the only copy; never persisted or audited
```

`raw_token` is returned so the public flow can send the link immediately
after submit (or after creation, once the email slice exists). It is not
stored anywhere, not logged, and not placed in an event diff. A later
re-send uses `Booking#rotate_confirmation_token!` unchanged.

### D8 — Creation writes no audit events

The trail starts at `requested` (`07`, D2). A draft is pre-booking form
state; creation must leave it discardable by `DraftDiscarder`, whose guard
refuses a draft with any `booking_events`.

Consequences:

- No `requested` event at creation; `BookingSubmitter` writes it when the
  booking leaves draft.
- No event for token minting (same rule as rotation).
- `record_attribute_change_event` already returns early for `draft?`.

### D9 — The accommodation type must be offered by the lodge

`accommodation_type_id` is optional (§3.9). When supplied, the
`(lodge, accommodation_type)` pair must exist in
`lodge_accommodation_types`; otherwise raise `AccommodationTypeNotOffered`.

Without the guard, a form bug could create a booking whose type the lodge
does not sell. Pricing would then resolve against the wrong scope (§3.7)
and charge the member differently without an error. Refusing at creation
catches it before the row exists.

### D10 — No availability or price check at creation

Creation validates the *shape* of the request; it does not ask whether the
beds are free or what the stay costs.

- Availability checked at creation is stale by submit. The authoritative
  check runs under the lodge-scoped advisory lock in `BookingSubmitter`
  (§4.5).
- Pricing needs allocated beds for accurate `bed_capacities` in the
  snapshot (§6.2), so it runs after allocation.
- The form's live availability and price come from read-only previews
  (`Availability::BedAvailability`, `Pricing::Calculator`), which already
  exist.

The only gate creation performs is the **policy** gate, via
`TargetResolver#permitted_policy!`, because it depends solely on lodge,
kind, and start date. Refusing an unbookable lodge before writing a row
avoids a draft that could never submit.

### D11 — The expiry sweep locks each booking and re-checks

`AbandonStaleHolds` is a service; `AbandonPendingPaymentJob` is a thin
ActiveJob wrapper (`perform` → service), so the behaviour is testable
without job infrastructure.

Algorithm:

```
scope = bookings.status_pending_payment.where(pending_expires_at: ..now)
for each booking (find_each):
  booking.with_lock do            # reloads inside the lock
    next unless still pending_payment?
    next unless pending_expires_at.present? && pending_expires_at <= now
    BookingReleaser.new(booking).abandon!   # transition + delete rows + beds_released
  end
```

Constraints:

- `pending_admin_approval` is never selected: that hold has **no expiry**
  (§4.4), and the scope plus the re-check both enforce it.
- An approved whole-lodge booking enters `pending_payment` with a window
  (D13), so the sweep covers it.
- A `nil` `pending_expires_at` is never abandoned: SQL comparison excludes
  it, and the Ruby re-check makes the intent explicit.
- The re-check inside the lock makes a second sweep a no-op and makes the
  job safe to run concurrently with itself.
- `BookingReleaser#abandon!` wraps its own transaction; nesting is
  harmless and keeps the release indivisible.

**Known race.** A payment confirmation that loaded the booking as
`pending_payment` *before* this sweep commits can still issue its `UPDATE`
after the sweep releases the beds, because AASM checks state in memory.
The payment slice must therefore lock the booking row and reload before
`confirm!`, as `BookingCanceller` already does for cancellation. Until
then the sweep serialises with cancellation and with itself, but not with
a concurrent confirm.

### D12 — Expiry reuses existing events and is attributed to the system

No new event type. `abandon` records `status_changed` and `BedRelease`
records `beds_released` (§4.4, §5).

`Booking#abandon` currently records `status_changed` with an empty diff.
This slice records the old and new status names in that diff, so the
event says which state the booking left and which it entered. The change
lives in the `abandon` hook, because the payment-failure path uses the
same event.

The sweep wraps the release in
`booking.with_audit_actor(kind: "system", identifier: "abandon_pending_payment")`.
Both events carry `actor_kind: "system"` and a fixed non-PII identifier.
The explicit string is required: `with_audit_actor` falls back to
`contact_email` when the identifier is nil, which would attribute a
system action to the booker. `system_cleanup` stays unused.

### D13 — Admin approval starts the hold window

`Booking#approve` enters `pending_payment`, so the 24-hour window starts
there, exactly as it does after submit (§4.4). The transition sets
`pending_expires_at = Time.current + PENDING_HOLD_WINDOW` in a `before`
hook, so the value lands in the same update as the status change and adds
no second write.

This is a small model change, and it is in scope. Without it, an approved
whole-lodge booking enters `pending_payment` with a nil expiry, the sweep
skips it, and its beds stay held indefinitely. That is the `STATUS.md`
limitation this slice closes.

`pending_admin_approval` keeps no expiry. The window starts only when the
admin approves.

---

## 5. Interface

### `BookingCreator`

```ruby
result = BookingCreator.new(
  lodge: lodge,
  booking_kind: "bed",                 # "bed" | "lodge"
  requests: { "double" => 1, "bunk" => 2 },  # bed bookings only
  start_date: Date.new(2026, 1, 9),
  end_date:   Date.new(2026, 1, 11),
  party_size: 3,
  contact_name: "A Booker",
  contact_email: "a@example.com",
  contact_phone: "021 555 0123",
  accommodation_type: nil,             # optional
  is_member_booking: false,
  member_work_party_credits: nil,
  special_notes: nil
).call

result.booking     # => Booking (draft)
result.raw_token   # => "…" (once)
```

Also public:

- `#build` — returns the memoised, **unsaved** `Booking` with derived
  attributes and built request rows. The public form uses it to render
  validation errors without writing.
- `#booking` — the same memoised record.

`#call` sequence:

1. `build` (normalise → derive → build rows).
2. `booking.valid?` → else `ActiveRecord::RecordInvalid` (contact, dates,
   party size, kind are model validations; the form already has the
   errors).
3. `TargetResolver.new(booking).permitted_policy!` — the policy gate
   (raises `LodgeNotBookable`).
4. `booking.save!` — one transaction; new request rows are saved with the
   parent. The token hash and `raw_token` are already set.

### Errors (all `< BookingServiceError`)

| Error | Raised when |
|---|---|
| `InvalidBedRequest` | unknown kind, non-integer, zero, or negative count |
| `EmptyBedRequest` | a bed booking names no beds (existing) |
| `LodgeBookingTakesNoRequest` | `requests` supplied with `booking_kind: "lodge"` |
| `NoActiveBeds` | a whole-lodge booking at a lodge with no active beds |
| `AccommodationTypeNotOffered` | the type is not linked to the lodge |
| `LodgeNotBookable` | no policy, policy refuses the kind, or inactive lodge (existing) |

Model validation failures are not wrapped; the form layer already renders
them per field.

### Written attributes

| Field | Source |
|---|---|
| `lodge_id` | input |
| `booking_kind` | input |
| `price_basis` | explicit map (D2) |
| `bed_count` | sum of rows, or active bed count (D5) |
| `requires_admin_approval` | `booking_kind == "lodge"` (D6) |
| `confirmation_token_hash` | SHA-256 of the minted token (D7) |
| `confirmation_token_rotated_at` | `nil` — this is the original token |
| `status` | `draft` (default; never set explicitly) |
| `pending_expires_at` | `nil` at creation; submit or approve starts the window |
| `currency` | `Booking::CURRENCY` |
| contact/party/dates/notes/member fields | input, email normalised by the model |
| `BookingBedRequest` rows | one per kind, bed bookings only |

### `AbandonStaleHolds`

```ruby
AbandonStaleHolds.new(now: Time.current).call
# => [booking_id, …]   ids abandoned by this run
```

- `now:` is injected for deterministic tests.
- Returns only the ids this run abandoned, so a caller/test can assert
  idempotency.
- `AbandonPendingPaymentJob#perform` calls `AbandonStaleHolds.new.call`.

### Recurring schedule

`config/recurring.yml`, production only:

```yaml
production:
  clear_solid_queue_finished_jobs: …   # existing
  abandon_pending_payment:
    class: AbandonPendingPaymentJob
    schedule: every hour
```

---

## 6. Tests

### `test/services/booking_creator_test.rb`

Creation:

- bed booking: writes a draft, one row per kind, `bed_count` equals the
  sum, `price_basis: "bed"`, `requires_admin_approval: false`
- whole-lodge booking: no rows, `bed_count` equals active beds,
  `price_basis: "lodge"`, `requires_admin_approval: true`
- the stored hash matches `Booking.token_hash(raw_token)`, and
  `Booking.find_by_confirmation_token(raw_token)` finds it
- the raw token appears nowhere in the database row or audit events
- no `BookingEvent` rows after creation
- email is normalised (trim + downcase)
- inactive beds are excluded from a whole-lodge `bed_count`
- an optional accommodation type is persisted

Normalisation:

- duplicate kinds are summed; the row and `bed_count` match
- string keys and string counts are accepted
- zero, negative, non-integer, and unknown kinds raise `InvalidBedRequest`
  and write nothing
- `2.5` and `"2.5"` raise `InvalidBedRequest`; `"2"` is accepted as `2`
- an empty mix raises `EmptyBedRequest`
- a lodge booking with requests raises `LodgeBookingTakesNoRequest`

Guards:

- an inactive lodge, a lodge with no policy, and a policy refusing the
  kind all raise `LodgeNotBookable`, and write nothing
- an accommodation type not linked to the lodge raises
  `AccommodationTypeNotOffered`
- a whole-lodge booking at a lodge with no active beds raises
  `NoActiveBeds`
- a model validation failure (e.g. blank contact email, reversed dates)
  raises `ActiveRecord::RecordInvalid` and writes nothing

Integration with the existing submit path:

- creator → `BookingSubmitter` leaves the booking `pending_payment`,
  holding exactly the requested mix, with a pricing snapshot, the hold
  window set, and a `requested` event
- creator → submitter for a whole-lodge booking reaches
  `pending_admin_approval` with `pending_expires_at` nil; `approve` then
  moves it to `pending_payment` with a window 24 hours out
- creator → `DraftDiscarder` succeeds (no events, no children)

### `test/models/booking_test.rb`

- `approve` sets `pending_expires_at` 24 hours out and moves the booking
  to `pending_payment`
- `abandon` records `status_changed` with the old and new status names in
  its diff

### `test/services/abandon_stale_holds_test.rb`

- expires a `pending_payment` booking past its window, deletes its
  assignment rows, and records `status_changed` + `beds_released` with
  `actor_kind: "system"` and `actor_identifier: "abandon_pending_payment"`
- records the old and new status names in the `status_changed` diff
- abandons an approved whole-lodge booking once its window lapses
- leaves an unexpired booking, a `pending_admin_approval` booking, a
  confirmed booking, and an abandoned booking untouched
- leaves a `pending_payment` booking with `pending_expires_at: nil`
  untouched
- returns only the ids it abandoned; a second run returns `[]` and writes
  no second event
- a booking cancelled between selection and processing is skipped (proven
  by running the service with a booking that is already cancelled)
- frees the beds for re-booking: after the sweep, the same beds allocate
  to a new booking

### `test/jobs/abandon_pending_payment_job_test.rb`

- `perform_now` delegates to `AbandonStaleHolds` and returns its ids

### Verification

- `bin/rails test` green (expected ~440 runs)
- `bin/rubocop` clean
- `bin/rails zeitwerk:check` clean
- `bundle exec brakeman -q` unchanged (the `bin/brakeman` wrapper's
  `--ensure-latest` check is separately red because 8.1.0 is behind 8.1.1)
- no schema change (`db:schema:dump` identical)

---

## 7. Files

New:

```
app/services/booking_creator.rb
app/services/invalid_bed_request.rb
app/services/lodge_booking_takes_no_request.rb
app/services/no_active_beds.rb
app/services/accommodation_type_not_offered.rb
app/services/abandon_stale_holds.rb
app/jobs/abandon_pending_payment_job.rb
test/services/booking_creator_test.rb
test/services/abandon_stale_holds_test.rb
test/jobs/abandon_pending_payment_job_test.rb
```

Changed:

```
app/models/booking.rb            # approve starts the hold window; abandon records the status diff
config/recurring.yml             # hourly sweep
test/models/booking_test.rb      # approve window and abandon diff
test/test_helper.rb              # build_creator_intake helper
architecture/STATUS.md           # close three known limitations
architecture/TODO.md             # record the slice
```

No migration or schema change. `Booking` changes in two places: the
`approve` hook and the `abandon` diff.

---

## 8. Follow-ups this slice exposes

| # | Item | Belongs to |
|---|---|---|
| 1 | `BookingSubmitter` should route on `requires_admin_approval`, not `booking_kind`, once an admin can override it | Admin UI |
| 2 | The payment-confirm path must lock the booking row and reload before `confirm!` (D11) | Payments |
| 3 | The form's per-kind availability and price preview endpoints | Public flow |
| 4 | `CompleteBookingJob` (`confirmed → completed` after `end_date`) | Background jobs |
| 5 | Rate limiting on the public booking form (§11.18.3) | Public flow |
| 6 | A rejected submit leaves a draft behind; the flow needs a retry/discard path | Public flow |

---

## 9. Related documents

- `booking-creation-flow.html` — the flowchart for this slice
- `01-domain-model.md` — §3.9, §3.9a, §4.2, §4.4, §4.5, §9, §11.19, §11.21
- `05-service-layer-plan.md` — allocation and the submit path
- `06-pricing-services-plan.md` — pricing at submit
- `07-cancellation-services-plan.md` — draft discard and the audit boundary
- `STATUS.md`, `TODO.md` — progress trackers
