# Implementation Plan — Domain Model Build-Out

**Repo:** `br-bookings` — Rails 8.1.4 / Ruby 3.4.12 / PostgreSQL 17, freshly
generated. Zero models, zero migrations at the time of writing.

**Source of truth:** `01-domain-model.md` (19 entities in the roomless
bed-centric model, decisions §11.12–§11.16), `03-stack.md` (§4.1–§4.7
Rails mapping, §4.2 conventions), `TODO.md` (open items).

**Scope:** the domain model layer — schema, models, validations,
associations, enums, audit trail, state machine, snapshot value objects,
seeds, model tests.

**Out of scope:** service layer (pricing calculator, target resolver, bed
allocator, cancellation resolver), booking flow UI, admin UI, mailers,
deployment.

**Status:** accepted and implemented.

> **Revision note (rooms removed — implemented).** This plan was
> written against the room-bearing model. `01-domain-model.md` §3.4 and
> §11.14 removed `Room` from v1: the club operates self-serve on arrival,
> so the booking does not name a room. The implementation drops `Room` and
> `RoomClosure` (becoming `LodgeClosure`), adds `bed.lodge_id`, and drops
> the `room` price basis. The historical migration remains in the schema
> history, followed by `20251121000001_remove_rooms_from_v1.rb`; the
> domain document remains the source of truth.

---

## Decisions taken during planning

| # | Decision | Outcome |
|---|---|---|
| 1 | Snapshot versioning | **(c)** — separate `*_snapshot_version` integer columns on `bookings` / `booking_cancellations`; the `jsonb` shapes stay byte-identical to domain §6 (no `version` key inside the JSON) |
| 2 | Scope | **All entities** — TODO.md's "prototype slice first" recommendation is not followed |
| 3 | Gems | `aasm` + `bcrypt` + `fx` now; `with_advisory_lock` + `scenic` much later; `activeadmin` at the admin UI slice |

### Decision 1 rationale

Domain §6 defines exact snapshot JSON shapes but §11.17.5 flags snapshot
schema drift as open. A version column lets the Ruby-side value objects be
strict without breaking records written under an older shape:

- A future shape change = bump the version, add a reader class, register
  it. Old records keep parsing against the old class.
- A record whose version has no registered reader raises loudly instead of
  silently yielding `nil` fields.
- The `jsonb` payload is untouched, so the frozen shape in §6 remains
  exactly as specified.

Postgres JSON Schema check constraints were considered and rejected: they
cannot express "amounts are strings" (which §6 requires, precisely because
JSON numbers are float-inexact), and a strict constraint would hard-fail
inserts on the next shape change.

### Decision 3 rationale

- `aasm` — `Booking` has 7 states and ~9 transitions across two flows, and
  domain §4.3 requires every transition to append a `BookingEvent`. AASM's
  `after` hooks cover that uniformly.
- `bcrypt` — `has_secure_password` on `AdminUser` (§3.16) requires it to be
  loadable; it is currently commented out in the Gemfile.
- `fx` — domain §9 requires the audit trail be append-only at the database
  level. Stack §4.3 specifies the trigger. `fx` versions SQL functions and
  triggers as Rails migrations.
- `with_advisory_lock` — needed by the reservation/allocation slice for
  broadest-first lock ordering (domain §4.5). Until then the
  `bed_assignments (bed_id, night_date)` unique index is the
  double-booking backstop.
- `scenic` — stack §4.4: "not required for v1".
- `activeadmin` — stack §4.11 admin UI slice. Deferring also keeps the
  Sass/dartsass toolchain out of the container until it is needed.

**Not adding** (stack §8 exclusions): `devise`, `paper_trail`,
`redis`/`sidekiq`, `acts_as_paranoid`, `shrine`, `pundit`/`cancancan`.

---

## Phase 0 — Toolchain

| Step | Action | Notes |
|---|---|---|
| 0.1 | Add `gem "aasm" (~> 6.0)`, `gem "bcrypt" (~> 3.1)`, `gem "fx" (~> 0.12)` | `bcrypt` currently commented out in the Gemfile |
| 0.2 | `bundle install` | `bcrypt` native extension — verify it builds |
| 0.3 | Verify `fx` 0.12 loads cleanly against Rails 8.1.4 + `pg` 1.1 | **Gate.** If it fights us, stack §4.3's raw-SQL trigger form is an acceptable fallback — but report back rather than silently substituting |
| 0.4 | `enable_extension "pgcrypto"` | For `gen_random_uuid()` DB defaults (stack §4.2) |

---

## Phase 1 — Schema & migrations

19 entities. UUID primary keys throughout, `gen_random_uuid()` DB default,
integer-backed Rails enums (mapping documented per stack §4.2),
`decimal(10,2)` money, `jsonb` snapshots, `timestamptz` timestamps.

9 migrations in dependency order:

| # | Migration | Tables | Key constraints |
|---|---|---|---|
| 1 | `create_admin_users` | `admin_users` | `email` unique; `role` enum |
| 2 | `create_reference_tables` | `lodge`, `accommodation_type`, `lodge_accommodation_types` | composite unique `(lodge_id, accommodation_type_id)`; `accommodation_type.code` unique |
| 3 | `create_beds` | `bed` | index `beds (lodge_id, active)`; FK `bed.lodge_id` |
| 4 | `create_pricing_tables` | `pricing_tables`, `pricing_overrides` | polymorphic `scope_kind`/`scope_id`; `cells` jsonb; `applies_to_price_bases` / `applies_to_member_tiers` jsonb arrays |
| 5 | `create_policies_and_rules` | `policies`, `member_discounts`, `cancellation_policy_rules`, `lodge_closures` | unique `policies (target_kind, target_id)`; unique `lodge_closures (lodge_id, bed_id, date)` |
| 6 | `create_bookings` | `bookings`, `bed_assignments`, `line_items`, `booking_cancellations`, `booking_events`, `payments` | **unique `bed_assignments (bed_id, night_date)`**; unique `booking_cancellations.booking_id`; unique `bookings.confirmation_token_hash` |
| 7 | `create_booking_events_immutability` | *(trigger only)* | `fx`-managed function + trigger blocking UPDATE/DELETE on `booking_events` |
| 8 | `remove_rooms_from_v1` | *(schema change)* | drops `rooms`; moves `beds` to `lodge_id`; renames `room_closures` to `lodge_closures`; drops room targets/scopes and closure pricing |
| 9 | `refactor_booking_target_to_booking_kind` | `booking_bed_requests` | renames `bookings.target_kind` → `booking_kind`; drops `bookings.target_id`; `bookings.lodge_id` NOT NULL; **unique `booking_bed_requests (booking_id, bed_kind)`**; `check (bed_count > 0)` |

Migration 9 is guarded: it refuses to run against a database that has
bookings, because there were no records to backfill and silently losing
them would be worse than failing loudly.

### Notable schema details

**`bookings`**

- `booking_kind` — the **kind of booking** (`"bed"` \| `"lodge"`); a
  product descriptor, **not** a polymorphic discriminator (domain §11.19)
- `price_basis` — the basis the rate lookup keyed off; set explicitly,
  not derived from `booking_kind`
- `lodge_id` — the lodge booked; **required**, and an **input** known from
  the booking form, not derived from the assignment rows (§3.9, §11.19)
- `bed_count` — the **total** number of beds requested; equals the sum of
  the booking's `booking_bed_requests` rows (§3.9a, §11.21)
- `discount_snapshot` jsonb, `pricing_snapshot` jsonb
- `discount_snapshot_version` int `NOT NULL DEFAULT 1`,
  `pricing_snapshot_version` int `NOT NULL DEFAULT 1`
- `confirmation_token_hash` — unique, indexed; `confirmation_token_rotated_at`
- `contact_email` — indexed, **non-unique** by design (§7.0)
- `pending_expires_at`, `requires_admin_approval`, `approved_by_admin_id`,
  `approved_at`
- `flat_rate_override` + `flat_rate_reason` + `flat_rate_set_by_admin_id` +
  `flat_rate_set_at`
- `currency` — 3-letter string, `"NZD"`

**`booking_bed_requests`** — what was asked for: one row per bed kind,
with how many of that kind. Composite unique `(booking_id, bed_kind)`;
`bed_count > 0`; `bed_kind` validated against `Bed::KINDS` (§3.9a).

**`bed_assignments`** — one row per bed per night. The composite unique
index is the structural double-booking prevention (§3.10). Indexes on
`booking_id` and `(bed_id, night_date)`.

**`booking_events`** — `event_type`, `actor_kind`, `actor_identifier`,
`diff_snapshot` jsonb, `notes`, `created_at` (immutable).

**`booking_cancellations`** — `booking_id` unique (one per booking, ever, per
§3.11 reversal semantics); `policy_snapshot` jsonb +
`policy_snapshot_version` int `NOT NULL DEFAULT 1`; `actual_refund_pct` /
`actual_refund_amount`; `cancelled_by_kind` + `cancelled_by_admin_id`;
`refund_payment_id`.

**`beds`** — `kind` is a **plain string column** with inclusion validation,
*not* a Rails enum (stack §4.2); `capacity` int — authoritative and
overridable, independent of `kind`.

**`policies`** — `target_kind`/`target_id` polymorphic;
`allows_whole_target` / `allows_bed_target`; `pricing_table_id` nullable;
`valid_from`/`valid_to`; unique `(target_kind, target_id)`.

**`lodge_closures`** — `lodge_id`; `bed_id` nullable (`null` = every bed
at the lodge); `date`; `reason` enum (`admin_block` | `maintenance` |
`closed_season`); `notes`; unique `(lodge_id, bed_id, date)`. **No price
field** — closures are availability facts; pricing specials belong to
`PricingOverride`.

**`pricing_tables`** — `scope_kind`/`scope_id` polymorphic; `cells` jsonb
keyed by price basis → night type; `valid_from`/`valid_to`; `notes`.

**`pricing_overrides`** — `scope_kind`/`scope_id`; `date_from`/`date_to`;
`effect_type` enum (`percentage_off` | `fixed_price` | `free`);
`effect_value` decimal nullable; `applies_to_price_bases` jsonb array
nullable; `applies_to_member_tiers` jsonb array nullable; `priority` int;
`created_by_admin_id`.

**`member_discounts`** — `code`, `display_name`, `description`;
`min_credits` (inclusive) / `max_credits` (nullable, exclusive);
`percentage`; `lodge_id` / `accommodation_type_id` nullable;
`valid_from`/`valid_to`; `is_default`; `priority`.

**`cancellation_policy_rules`** — `name`, `description`;
`days_before_check_in_min` / `days_before_check_in_max` (nullable,
exclusive); `refund_percentage`; `priority`; `is_default`; `lodge_id` /
`accommodation_type_id` nullable; `valid_from`/`valid_to`.

**`payments`** — `kind` (`charge`|`refund`|`partial_refund`), `status`
(`pending`|`succeeded`|`failed`|`refunded`|`partially_refunded`),
`processor` (`stub`|`stripe`), `stub_reason`, `raw_response` jsonb
(PII-bearing per §10.1).

**`line_items`** — `kind` enum (`bed_charge`|`lodge_charge`|
`discount`|`fee`|`extra`|`refund`); `quantity` decimal; `unit_price` /
`base_price` / `discount_amount` / `amount` decimal (signed);
`display_order`.

---

## Phase 2 — Models

19 models. Beyond plain ActiveRecord:

### `Bed`

```ruby
KINDS = %w[bunk single double queen king sofa triple other].freeze
DEFAULT_CAPACITY = { "bunk" => 1, "single" => 1, "double" => 2, "queen" => 2,
                     "king" => 2, "sofa" => 2, "triple" => 3, "other" => 1 }.freeze
validates :kind, inclusion: { in: KINDS }
validates :capacity, numericality: { greater_than: 0 }
```

`Lodge` exposes derived `beds_total` (count of beds) and
`people_capacity` (sum of bed capacities) — §3.5 makes both **derived,
never stored**.

### `Booking` — the substantial one

**AASM state machine** (stack §4.6), `aasm column: :status, enum: true,
whiny_persistence: true`:

- States: `draft` (initial), `pending_payment`, `pending_admin_approval`,
  `confirmed`, `completed`, `cancelled`, `abandoned`
- Events: `submit`, `approve`, `decline`, `confirm`, `fail_payment`,
  `cancel`, `complete`, `abandon`, `reverse_cancellation`
- Bed-level flow: `draft → pending_payment → confirmed → completed`
- Whole-target flow: `draft → pending_admin_approval → pending_payment →
  confirmed → completed`
- `cancel` permitted from `draft`, `pending_payment`,
  `pending_admin_approval`, `confirmed`
- `whiny_persistence: true` → invalid transitions raise rather than write a
  bad state

**Email normalisation** — `before_validation :normalize_contact_email`
(trim + downcase, §7.0).

**`nights`** — computed from `end_date - start_date` (end date exclusive).

**Audit append on every mutation** — with the **PII-excluding diff rule**
(§10.2):

- *Include* old/new: `status`, `start_date`, `end_date`, `party_size`,
  `booking_kind`, `lodge_id`, `bed_count`, `price_basis`,
  `is_member_booking`, `member_work_party_credits`, pricing/discount
  totals, `flat_rate_override`
- *Exclude values*: `contact_name`, `contact_email`, `contact_phone`,
  `special_notes`, `confirmation_token_hash` — record
  `{"field": …, "changed": true, "fingerprint": "sha256:…"}` only

**Token rotation** (§3.9) — `rotate_confirmation_token!` returns the raw
token once; `SecureRandom.urlsafe_base64(24)` (~192 bits), stored as SHA-256
hex; sets `confirmation_token_rotated_at`.

### `BookingEvent`

- `readonly?` true for persisted records; `destroy` overridden to raise
- `diff_snapshot` builder enforcing the §10.2 PII rule (fingerprints, never
  values)

### Rule models — exact specificity `ORDER BY` expressions

The domain doc explicitly notes these cannot reference aliased columns, so
they are written out longhand:

- **`MemberDiscount`** (§3.14) —
  `(CASE WHEN lodge_id IS NOT NULL THEN 1 ELSE 0 END) + (CASE WHEN accommodation_type_id IS NOT NULL THEN 1 ELSE 0 END) DESC`,
  then `min_credits DESC`
- **`CancellationPolicyRule`** (§3.15) —
  `(CASE WHEN lodge_id IS NOT NULL THEN 2 ELSE 0 END) + (CASE WHEN accommodation_type_id IS NOT NULL THEN 1 ELSE 0 END) DESC`,
  then `days_before_check_in_min DESC`, `priority ASC`
- **`PricingTable`** (§3.7) — `lodge` (2) > `accommodation_type` (1),
  then `valid_from DESC`
- **`PricingOverride`** (§3.8) — `priority DESC`, then scope specificity,
  then recency

### `PricingTable`

- `cells` jsonb accessors — `cells_for(basis)` → hash of night_type → rate
- Basis keys: `bed`, `lodge`; night types: `weekday`, `saturday`
- No `flat_per_stay`, no `partial_lodge` (§3.7, §11.17.1)

### `AdminUser`

- `has_secure_password` (bcrypt) — §3.16
- `role` enum: `super_admin` only in v1

---

## Phase 3 — Snapshot value objects

Plain Ruby classes with explicit serialisation, so drift is caught at the
boundary (stack §4.5):

- `PricingSnapshot` — target, price_basis, beds_occupied, bed_capacities,
  base_pricing (table_id, table_name, scope_kind, matched_cell, policy_id,
  policy_pricing_table_id), member_discount, overrides_applied, nights[],
  subtotal, member_discount_total, override_discount_total, total, currency,
  flat_rate_override_amount
- `DiscountSnapshot` — tier_code, tier_display_name, tier_description,
  claimed_credits, percentage, rule_id, rule_was_default, computed_at
- `CancellationPolicySnapshot` — applied_rule_id, applied_rule_name,
  applied_rule_description, matched_via, days_until_check_in,
  computed_refund_pct, refund_amount, actual_refund_pct, override_reason

**Amounts serialise as strings** (`"52.50"`) — §6 requires this exactly, to
avoid float rounding ambiguity in a permanent record.

**Version dispatch (decision 1c):**

```ruby
class PricingSnapshot
  VERSIONS = { 1 => PricingSnapshotV1 }.freeze

  def self.from_h(hash, version: 1)
    VERSIONS.fetch(version) { raise "unknown pricing snapshot version #{version}" }
             .from_h(hash)
  end
end
```

`Booking#pricing_snapshot!` calls
`PricingSnapshot.from_h(pricing_snapshot, version: pricing_snapshot_version)`.

**Effect:** a future shape change = bump version, add a reader class,
register it. Old records keep parsing against the old class. A record whose
version has no registered reader **raises loudly** rather than silently
yielding `nil` fields. Reader shape stays strict about required keys.

---

## Phase 4 — Seeds

Idempotent (`find_or_create_by!`) — safe to re-run.

| Entity | Seed data |
|---|---|
| `AccommodationType` | `catered`, `self_catered` (fixed codes, §3.2) |
| `MemberDiscount` | The 7 tiers from §3.14 — **`non_member` = `[0,0)`, `RM30` starts at 1** (non-overlapping, per the doc's explicit correction). `RM30` 1–2/5%, `RM40` 2–4/10%, `RM50` 4–6/20%, `RM60` 6–8/30%, `RM70` 8–10/40%, `RM80` 10+/50%. Descriptions seeded as sample text, fully admin-editable |
| `CancellationPolicyRule` | The 3 defaults from §3.15 — Full refund (14+ days out) 100%, Half refund (7–13 days out) 50%, No refund (<7 days out) 0% |

---

## Phase 5 — Tests & verification

**Model tests** (`test/models/`):

- `Bed` — `KINDS` inclusion validation, `capacity` positivity,
  `DEFAULT_CAPACITY` map
- `Booking` — email normalisation, `nights` computation, enum mappings,
  AASM transition legality (valid transitions succeed, invalid raise),
  `rotate_confirmation_token!` (hash stored, raw returned, old token
  invalidated)
- `BookingEvent` — PII diff rule (excluded fields → fingerprints, included
  fields → old/new), readonly/destroy protection
- Rule models — specificity ordering matches the doc's `ORDER BY`
  expressions
- `Lodge` — derived `beds_total` / `people_capacity`

**Verification:**

- `bin/rails db:prepare` + `db:schema:dump` clean
- `bin/rails test` green
- `bin/rubocop` (omakase) clean
- `bin/rails zeitwerk:check` — no autoload violations

---

## Scope boundaries & accepted consequences

**No service layer in this iteration.** Therefore:

- No pricing calculator, no target resolver, no bed allocator, no
  cancellation resolver.
- **No lock usage** — consistent with deferring `with_advisory_lock`.
- The AASM `submit` event implements the **state graph + event recording
  only**. The bed-allocation `before` hook (stack §4.6 shows
  `resolve_target_and_allocate_beds!`) is a **documented, clearly-marked
  seam** — not dead code calling a non-existent service.

**Consequence to accept:** the `submit` transition will not yet write
`BedAssignment` rows, so a booking in `pending_payment` will not actually
hold beds. Correct for a model-only slice, but **the model layer alone is
not a runnable booking system.**

**Open items unaffected by this slice** (remain in `01-domain-model.md`
§11.17 / §11.18):

- §11.17.3 per-kind pricing
- §11.17.4 `BedKind` as lookup table
- §11.17.6 `Policy` on beds
- §11.17.7 whether a request ever names no kind
- §11.17.8 per-kind availability for the booking form
- §11.18.1 `actor_identifier` vs. erasure (blocks the privacy policy)
- §11.18.3 rate limiting on the public booking form
- §11.18.4 email delivery failure / bounce handling
- §11.18.5 admin edits vs. snapshot immutability
- §11.18.6 timezone for `days_until_check_in`

**Resolved by this slice:** §11.17.5 snapshot schema drift → decision (c).

---

## Applying the booking-target reframe

The domain model was reworked after the model layer shipped: a booking
records **what was requested** — `booking_kind`, `lodge_id`, and a mix of
`BookingBedRequest` rows — rather than a polymorphic `target_kind` /
`target_id` pair, and `lodge_id` is an input rather than a derived field
(domain §11.19, §11.21).

Migration 9 applies that to the schema; the models, test builders and
tests follow it. **No behaviour changes** — the booking still holds no
beds until the service layer lands. The allocation service is the next
slice.

---

## Related documents

- `01-domain-model.md` — entities, state machines, snapshots, auth model,
  PII inventory, decisions log (§11)
- `02-operations.md` — logging, access control, backups, secrets,
  deployment
- `03-stack.md` — application stack: framework, runtime, DB, deployment
  tooling, entity mapping
- `TODO.md` — progress tracker
