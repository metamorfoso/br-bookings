# Service Layer Slice — Pricing Services

**Status:** implemented (2026-11-30)  
**Last updated:** 2026-11-30  
**Predecessor:** `05-service-layer-plan.md` (target resolution and bed allocation)  
**Source of truth:** `01-domain-model.md` §3.6a, §3.7, §3.8, §3.9, §3.12,
§3.14, §4.5, §6.1, §6.2, §11.17.5, §11.18.5, §11.19; `03-stack.md` §4.4,
§4.5; `04-implementation-plan.md` Phase 3.

> **Implemented.** The pricing engine and frozen-snapshot writers are in
> `app/services/pricing/`, with `BookingPricer` as the only writer and
> `BookingSubmitter` pricing between allocation and the state transition.
> 81 new tests; full suite 291 runs / 801 assertions, green. RuboCop,
> Brakeman and Zeitwerk are clean, and the schema is unchanged.

---

## 1. Scope

Build the three-layer pricing engine and the frozen-snapshot writers:

1. **Base** — resolve the applicable `PricingTable`, select the
   `(price_basis, night_type)` cell, multiply by beds where the basis is
   `bed`.
2. **Member discount** — resolve the applicable `MemberDiscount` tier and
   subtract its percentage.
3. **Overrides** — resolve active `PricingOverride` rows for the stay, the
   basis and the member tier, and apply them in precedence order.

Then write, once, per booking:

- `pricing_snapshot` + `pricing_snapshot_version` (domain §6.2)
- `discount_snapshot` + `discount_snapshot_version` (domain §6.1)
- `base_price`, `discount_amount`, `total`
- `line_items` (domain §3.12)
- one audit event recording the pricing totals

The persisted snapshot is written at **submit time, after bed allocation**,
so `beds_occupied` and `bed_capacities` describe the beds actually held.

### In scope

| Piece | Domain |
|---|---|
| Scope/precedence query for `PricingTable` | §3.7 |
| `Policy.pricing_table_id` pin override | §3.6a |
| Fall-through when a table lacks the basis | §3.7 |
| Per-night weekday/Saturday rate selection | §3.7 |
| `MemberDiscount` scope, credit range and specificity | §3.14 |
| Guest vs. member discount scoping | §3.14 |
| `PricingOverride` scope, date overlap, basis and tier filters | §3.8 |
| Override effect types, precedence and tie-breaks | §3.8 |
| Per-night derivation and totals | §6.2 |
| String-decimal snapshot serialisation | §6, stack §4.5 |
| `discount_snapshot` writer | §6.1 |
| `line_items` generated from the snapshot | §3.12 |
| One-shot immutability guard | stack §4.5, §11.18.5 |
| Pricing inside the submit transaction | §4.4, §4.5 |

### Out of scope

- Cancellation policy resolution and refunds (next slice).
- The public booking form and the availability/pricing preview endpoint.
- Booking creation itself (the `Booking` + `BookingBedRequest` writer).
- Admin UI, ActiveAdmin, the pricing editor.
- Transactional email and receipts.
- `AbandonPendingPaymentJob`.
- Re-pricing an existing booking (`§11.18.5` decision).
- Admin flat-rate override semantics (see D4).
- Per-kind pricing (`bed_by_type`, §11.17.3).

### Explicitly not built

- No `priced` event type. The existing `status_changed` catch-all carries
  the totals diff (see D7).
- No new database columns or migrations. Every column and snapshot reader
  already exists.

---

## 2. Why this is the next slice

- It is the second of the two remaining service-layer pieces
  (`TODO.md` item 7).
- Everything it needs is already modelled: the rate card is seeded, the
  snapshot readers exist, the specificity scopes on `PricingTable` and
  `MemberDiscount` exist, and the booking carries every target field.
- Nothing downstream can be completed honestly without it: booking
  creation needs a total, confirmation email needs line items, the admin
  approval queue needs prices, and cancellation consumes the frozen
  `pricing_snapshot.total`.
- It is the highest-risk code in the system (`03-stack.md` §7, item 1) and
  is testable without any UI.

---

## 3. What already exists

| Piece | State | Use in this slice |
|---|---|---|
| `PricingTable` | model, `cells`, `cells_for`, `rate_for`, `active_on`, `by_specificity` | reuse, add a scope-candidate query |
| `PricingOverride` | model, validations, `active_on`, filters stored as jsonb | add a precedence scope |
| `MemberDiscount` | model, `covers_credits?`, `active_on`, `by_specificity` | reuse |
| `Policy` | `pricing_table_id`, `target`, validity | reuse |
| `Booking` | totals columns, both snapshot versions, `pricing_snapshot!`, `discount_snapshot!`, audit callback | reuse, exclude snapshot blobs from the auto diff |
| Snapshot readers | `PricingSnapshotV1`, `DiscountSnapshotV1`, version dispatch | validate every generated payload by round-trip |
| `BedAllocator` / `BookingSubmitter` | allocation and hold ordering | insert the pricer after allocation |
| `LineItem` | model, enum, `ordered` | create per-night lines |
| Seeds | demo lodge, 5 beds, rate card with both bases, policy | no change required |
| Tests | 210 runs / 585 assertions, green | extend, do not restructure |

### Gaps in the existing models

- `PricingOverride` has no `by_precedence` scope for the
  priority → scope-specificity → recency ordering in §3.8.
- `PricingTable` has no combined "candidate for this lodge/type on this
  date" scope.
- `MemberDiscount` has no combined scope+credit query; the ordering scope
  exists but the filter does not.
- `Booking#record_attribute_change_event` would copy both snapshot blobs
  into `diff_snapshot`; they must be excluded from the automatic diff.
- No pricing error classes exist under `BookingServiceError`.

---

## 4. Decisions (agreed 2026-11-30)

These were genuine ambiguities in the source documents. All eight are now
decided; the resolutions below are binding for the implementation.

| # | Question | Decision |
|---|---|---|
| D1 | Override stacking | Stack all matches in precedence order |
| D2 | 0-credit member | No discount (0%), via `non_member`; `RM30` starts at 1 |
| D3 | Multi-night rate validity | `start_date` picks the table/tier; overrides still apply per night |
| D4 | Flat-rate override | Deferred; raise `FlatRateUnsupported` |
| D5 | Line items | Generated in this slice, one per night |
| D6 | `target.id` | `booking.lodge_id` |
| D7 | Audit event | Reuse `status_changed`; exclude snapshot blobs from the diff |
| D8 | Rounding | `BigDecimal`, half-up per night, totals are sums of rounded nights |

### D1 — Do matching overrides stack, or does one win?

**The text.** §3.8 says "Apply the matching overrides in priority order to
the running price" and "Pricing override(s) … (one or more)", but also
"If two overrides match the same dates, the higher `priority` wins. If
priorities tie, the more-specific `scope` wins. If still tied, the most
recently created wins."

**Decided: stack all matching overrides**, ordered by
`priority DESC`, then scope specificity (`lodge` 2 > `accommodation_type`
1), then `created_at DESC`, then `id`. The "wins" paragraph is the
*ordering* rule, not a selection rule. This matches "one or more" and the
`overrides_applied` array, and it is what makes a `fixed_price` followed
by a `percentage_off` meaningful.

Record the interpretation in `STATUS.md`. If the club later wants a
single winner, stopping after the first override per night is a
one-method change in `OverrideResolver`; the snapshot shape does not
change.

### D2 — A member with zero work-party credits

The seeded ranges are `non_member [0,0)`, `RM30 [1,2)`, …, so a member
claiming `0` credits matches **no** tier. `MemberDiscount#covers_credits?`
is strictly `[min, max)`, and `non_member` is empty by design. Meanwhile
`RM30`'s display name is "0 days work party", which implies the opposite.

**Decided: no discount (0%) for `0` or `nil` credits.** `RM30` keeps
`min_credits = 1`, so `1–2` credits get 5%. The seeded ranges do not
change, and `rule_ordering_test.rb` stays as it is.

The resolver returns the `non_member` tier for this case, exactly as it
does for a guest, with `claimed_credits: 0` and `percentage: 0`. The
booking's own `is_member_booking` flag remains the authority on whether
the person is a member; the snapshot records the discount that was
applied, which is none. `DiscountTierNotFound` is now reserved for a
missing or inconsistent reference row (for example, the `non_member` seed
is absent), not for a 0-credit member.

No domain change is needed.

### D3 — Which date decides table/tier validity for a multi-night stay?

**Decided: `booking.start_date` decides.** The table, member tier and
policy in force on the check-in night price the whole stay. A stay that
crosses a rate-card boundary uses the table selected at check-in for all
of its nights. This matches `TargetResolver` and `Lodge#effective_policy`,
and fits the single `base_pricing.table_id` / `matched_cell` in §6.2.

Overrides are different: their `date_from` / `date_to` describes **which
nights they discount**, so they are applied per night
(`date_from <= night <= date_to`) regardless of which table was chosen.
A "Saturday only" override still hits only the Saturday night.

Choosing a table per night was rejected for v1: the snapshot shape has a
single table id, and splitting it would require a version bump or a
per-night table field. If the club later wants mid-stay rate changes,
that is a snapshot-shape change, not a resolver tweak.

### D4 — Admin flat-rate override

`Booking.flat_rate_override` replaces the per-night calculation, and
`base_price_basis` has a `flat_rate` value. The domain does not say what
`nights[]` should contain when the flat rate applies, nor whether the flat
amount includes discounts.

**Decided: defer.** If `flat_rate_override` is present, raise
`FlatRateUnsupported` and leave the booking un-priced. No admin UI can set
it yet, so no real booking can hit this. The snapshot always writes
`flat_rate_override_applied: false` and `flat_rate_override_amount: null`,
which is shape-valid. Handle it in the admin slice, where the UI can also
decide whether discounts apply.

### D5 — `line_items` in this slice, or later?

Domain §3.12 says the sum of `line_items.amount` should equal
`Booking.total`, and item descriptions must come from the snapshot.

**Decided: include them.** A booking with a total and no lines is a
half-built bill, and the next slice (booking creation) would otherwise
have to retrofit generation. The rule:

- one `bed_charge` line per night for the `bed` basis,
- one `lodge_charge` line per night for the `lodge` basis,
- `quantity = 1` (the line is a night, not a bed; the description names
  the bed count or "whole lodge"),
- `unit_price` = the night's final price,
- `base_price` = the night's pre-discount base,
- `discount_amount` = the night's member + override discount,
- `amount` = the night's final price,
- `display_order` = the night index.

No separate `discount` lines are emitted: the discount is recorded on the
line's `base_price` / `discount_amount` fields, and the `discount` kind
stays available for admin adjustments later. This keeps
`sum(amount) == total` exactly and avoids fragile allocation of a
booking-level discount across lines.

### D6 — What is `target.id` under the roomless model?

§6.2's snapshot shape has `target.kind`, `target.id`, `target.label`,
`target.lodge_id`, `target.bed_ids`, inherited from the polymorphic-target
model. Under §11.19 there is no target row; the target is
`booking_kind + lodge_id`.

**Decided:** `kind` = `booking.booking_kind`; `id` = `booking.lodge_id`
(the only stable entity id in the target); `label` =
`"3 beds at Lodge X"` or `"Whole lodge at Lodge X"`; `lodge_id` and
`bed_ids` as expected. `bed_ids` is the allocated bed list in allocation
order; for a whole-lodge booking it is every active bed. Document this in
the snapshot builder's comment.

### D7 — Which audit event records pricing?

There is no `priced` event in §5. Adding one changes a domain enum; using
`status_changed` is the existing catch-all.

**Decided: no new event type.** `BookingPricer` records one
`status_changed` event whose diff contains `base_price`,
`discount_amount` and `total` old/new. The two snapshot blobs and their
version columns are excluded from that diff (they are derived, not
separate business facts). Record the exclusion in the model comment.

**Amended by D2 in `07-cancellation-services-plan.md`:** the event is
written explicitly by `BookingPricer`, not by the `Booking` `after_update`
callback, because drafts are no longer audited. It still happens inside
the submit transaction.

### D8 — Rounding

**Decided:** use `BigDecimal` throughout and round **half-up to 2 dp at
each per-night step**:

1. `base = rate × beds` (exact for `bed`; the rate itself is 2 dp)
2. `member_discount = (base × pct / 100).round(2, half-up)`
3. `running = base - member_discount`
4. each override discount is rounded to 2 dp before subtracting
5. `final = running` after all overrides

Half-up means a `.5` cent rounds away from zero: `99.125 → 99.13`.
Half-even ("banker's rounding") would give `99.12`; it is not used.

Totals are the sums of the rounded per-night amounts, so
`subtotal - member_discount_total - override_discount_total == total` and
the line items reconcile exactly. No float ever enters the calculation.
Rounding only the final total instead would let the recorded nights sum
to a different figure from the billed total by a cent or two, which a
permanent record must not do.

---

## 5. Design

### 5.1 Service layout

```
app/services/pricing/
  table_resolver.rb          # PricingTable selection (policy pin, specificity, fall-through)
  discount_resolver.rb       # MemberDiscount tier selection
  override_resolver.rb       # PricingOverride candidate selection + per-night application
  night.rb                   # one night's derivation (value object)
  result.rb                  # calculator output (value object)
  calculator.rb              # the three-layer loop; no writes
  snapshot_builder.rb        # hash → exactly the §6.2 shape
  line_item_builder.rb       # snapshot → LineItem attributes
app/services/
  booking_pricer.rb          # persistence, guard, audit, line items
  pricing_service_error.rb   # base error
  pricing_table_not_found.rb
  pricing_cell_missing.rb
  discount_tier_not_found.rb
  already_priced.rb
  booking_not_priceable.rb
  flat_rate_unsupported.rb
```

`Pricing::Calculator` is pure: it reads models and returns a
`Pricing::Result`, writing nothing. `BookingPricer` is the only writer.
That split makes the arithmetic testable without database writes and keeps
the persistence/audit rules in one place.

### 5.2 Public API

```ruby
# Reads only. Raises a PricingServiceError subclass on an unpriceable booking.
result = Pricing::Calculator.new(booking, beds: beds).call

result.snapshot          # Hash, exactly §6.2, string amounts
result.discount_snapshot # Hash, exactly §6.1
result.base_price        # BigDecimal
result.discount_amount   # BigDecimal
result.total             # BigDecimal
result.line_items        # Array<Hash> of LineItem attributes
```

```ruby
# Writes once, inside the caller's transaction.
BookingPricer.new(booking, beds: beds).call
# => Booking, with snapshots, totals and line items
```

`beds:` is the allocation order returned by `BedAllocator#allocate`. When
omitted, the pricer falls back to
`booking.beds.distinct.order(:capacity, :id)`, which lets a test price a
booking with hand-written assignments.

### 5.3 The pipeline

```
BookingPricer
  guard: draft, not already priced, no flat_rate_override
  beds = supplied or query
  result = Pricing::Calculator
      policy = TargetResolver#permitted_policy!        (reuse the gate)
      table  = Pricing::TableResolver
      tier   = Pricing::DiscountResolver
      overrides = Pricing::OverrideResolver#candidates
      for each night in booking.night_dates:
          night_type = date.saturday? ? "saturday" : "weekday"
          base = rate × (bed basis ? beds.size : 1)
          member = base × tier.percentage / 100
          running = base - member
          overrides matching this date, in precedence order:
              percentage_off / fixed_price / free
          record Pricing::Night
      totals = sum of nights
      snapshot = Pricing::SnapshotBuilder
      discount_snapshot = ...
      line_items = Pricing::LineItemBuilder
  booking.update!(base_price:, discount_amount:, total:,
                  pricing_snapshot:, discount_snapshot:,
                  pricing_snapshot_version: 1, discount_snapshot_version: 1)
  create line items
  record the status_changed event explicitly
```

### 5.4 `Pricing::TableResolver`

**Inputs:** `booking`, `policy`.

**Algorithm:**

1. If `policy.pricing_table_id` is present:
   - load the table; if missing → `PricingTableNotFound` (configuration
     error).
   - use it as-is: no specificity ordering.
   - if `!table.priceable?(booking.price_basis)` →
     `PricingCellMissing`.
2. Otherwise build the candidate set:
   - `PricingTable.active_on(booking.start_date)`
   - scope: `(scope_kind = 'lodge' AND scope_id = booking.lodge_id)` OR
     `(scope_kind = 'accommodation_type' AND scope_id = booking.accommodation_type_id)`
     when an accommodation type is present.
   - order by the existing `by_specificity` (lodge 2 > type 1, then
     `valid_from DESC`, then `id DESC`).
3. Walk the ordered candidates and take the first where
   `priceable?(booking.price_basis)`.
4. If none → `PricingTableNotFound`.

**Notes:**

- The selected table must have a rate for **every** night type in the
  stay. `priceable?` only proves the basis section is non-empty; a
  missing `weekday` or `saturday` rate raises `PricingCellMissing` when
  the night loop asks for it. Fall-through is basis-level only, per §3.7.
- The pinned table is used even if it is inactive or out of date: §3.6a
  says it is authoritative. The admin UI must prevent saving an invalid
  pin (later slice).
- No table → raise; never price at zero (§3.6a, §3.7).

### 5.5 `Pricing::DiscountResolver`

**Inputs:** `booking`.

**Guest path** (`!booking.is_member_booking?`, the default):

- Ignore `member_work_party_credits` entirely, whatever the form said.
- Load the seeded `non_member` row and return it with
  `claimed_credits = 0`, `percentage = 0`. If the row is missing, raise
  `DiscountTierNotFound` (the seed is mandatory reference data).

**Member path:**

- Credits = `booking.member_work_party_credits.to_i`.
- If credits are `0` (including a `nil` value), return the `non_member`
  row with `claimed_credits = 0`, `percentage = 0` — no discount (D2).
  `RM30` starts at 1, so no lookup is attempted.
- Otherwise query `MemberDiscount.active_on(booking.start_date)` with:
  - `(lodge_id IS NULL OR lodge_id = :lodge_id)`
  - `(accommodation_type_id IS NULL OR accommodation_type_id = :type_id)`
  - `min_credits <= :credits`
  - `max_credits IS NULL OR max_credits > :credits`
  - order by `by_specificity` (scope-specificity count DESC, then
    `min_credits DESC`, then `id DESC`), limit 1.
- None → `DiscountTierNotFound` (an inconsistent reference table, not a
  0-credit member).

**Output:** the row plus `claimed_credits`. `rule_was_default` is
`row.is_default`. The tier's `percentage` is used for every night.

### 5.6 `Pricing::OverrideResolver`

**Candidate query** (once per booking):

- `PricingOverride.active_on(each night)` is too broad for one query;
  use the §3.8 overlap form once:
  `date_from <= booking.end_date AND date_to >= booking.start_date`.
- scope: `(scope_kind = 'lodge' AND scope_id = :lodge_id)` OR the
  accommodation-type scope when present.
- basis filter: `applies_to_price_bases IS NULL` OR the jsonb array
  contains `booking.price_basis`.
- tier filter: `applies_to_member_tiers IS NULL` OR the array contains
  the resolved tier code. A guest has no tier code, so a tier-restricted
  override never matches a guest (§3.8).
- order by a new `by_precedence` scope:
  `priority DESC`, then
  `CASE scope_kind WHEN 'lodge' THEN 2 WHEN 'accommodation_type' THEN 1 END DESC`,
  then `created_at DESC`, then `id DESC`.

**Per-night application:**

- Only overrides where `date_from <= night <= date_to` participate.
- Apply to the running price (already member-discounted) in precedence
  order:
  - `percentage_off`: `discount = (running × effect_value / 100).round(2)`;
    `running -= discount`.
  - `fixed_price`: `discount = running - effect_value`; `running = effect_value`
    (may be negative if the fixed price is higher; that is a valid
    surcharge-like adjustment and is recorded signed).
  - `free`: `discount = running`; `running = 0`.
- Aggregate per override across nights:
  `computed_discount` = sum of that override's per-night discounts.
  Include only overrides that actually applied to at least one night.

**Note on jsonb filters:** `applies_to_price_bases` and
`applies_to_member_tiers` are jsonb arrays. Filtering happens in Ruby
after loading the date/scope candidates; that avoids Postgres jsonb
operator portability issues and the candidate set is tiny. This is
explicit: the SQL narrows by date and scope, Ruby applies the two array
filters and the precedence ordering.

### 5.7 `Pricing::Calculator` — the night loop

```
night_type = date.saturday? ? "saturday" : "weekday"
rate       = table.rate_for(price_basis, night_type)   # nil → PricingCellMissing
base       = basis == "bed" ? rate * beds.size : rate
member_d = (base * tier.percentage / 100).round(2, half-up)
running   = base - member_d
override_d = 0
for each applicable override in precedence order:
    override_d += apply(running)
final = running
```

Per-night entry (exactly `PricingSnapshotV1::NIGHT_KEYS`):

| Key | Value |
|---|---|
| `date` | ISO 8601 date |
| `night_type` | `"weekday"` / `"saturday"` |
| `beds` | `beds.size` (even on the lodge basis; it is the size of the stay) |
| `base_price` | string, 2 dp |
| `base_price_basis` | `"bed_rate"` or `"lodge_rate"` |
| `member_discount_pct` | the tier percentage as a JSON number (e.g. `30`) |
| `member_discount_amount` | string, 2 dp |
| `override_discount_amount` | string, 2 dp |
| `final_price` | string, 2 dp |

No `flat_rate` entries in this slice (D4).

### 5.8 `Pricing::SnapshotBuilder` — top-level shape

Every key in `PricingSnapshotV1::REQUIRED_KEYS` and nothing else.

| Key | Source |
|---|---|
| `computed_at` | `Time.current.utc.iso8601` |
| `target.kind` | `booking.booking_kind` |
| `target.id` | `booking.lodge_id` (D6) |
| `target.label` | `"3 beds at Lodge X"` / `"Whole lodge at Lodge X"` |
| `target.lodge_id` | `booking.lodge_id` |
| `target.bed_ids` | allocation order |
| `price_basis` | `booking.price_basis` |
| `beds_occupied` | `beds.size` |
| `party_size` | `booking.party_size` |
| `bed_capacities` | allocation order |
| `accommodation_type` | `booking.accommodation_type&.code` |
| `flat_rate_override_applied` | `false` |
| `base_pricing.table_id` | selected table id |
| `base_pricing.table_name` | selected table name |
| `base_pricing.scope_kind` | selected table scope |
| `base_pricing.matched_cell` | `"bed.saturday"` when all nights share a type, else `"bed.*"` (see below) |
| `base_pricing.policy_id` | policy id |
| `base_pricing.policy_pricing_table_id` | `policy.pricing_table_id` |
| `member_discount.*` | tier code/name/description/percentage/rule id/default flag/claimed credits |
| `overrides_applied[]` | override id/name/description/effect type/effect value/computed discount string |
| `nights[]` | the per-night entries |
| `subtotal` | sum of `base_price` |
| `member_discount_total` | sum of member discounts |
| `override_discount_total` | sum of override discounts |
| `total` | `subtotal - member_discount_total - override_discount_total` |
| `currency` | `booking.currency` |
| `flat_rate_override_amount` | `nil` |

`matched_cell` is the only awkward field: §6.2 shows a single
`basis.night_type` value, but a stay can span both. Proposal: use the
single exact value when every night has the same type, otherwise
`"#{basis}.*"`. The reader does not validate this field. Flag it as an
interpretation, not a rule.

Before persisting, the builder **round-trips its own output** through
`Snapshots::PricingSnapshot.from_h(hash, version: 1)`. A missing or extra
key fails in the pricer, not years later at read time.

### 5.9 `Pricing::DiscountResolver` → `discount_snapshot`

Exactly `DiscountSnapshotV1::REQUIRED_KEYS`:

```json
{
  "tier_code": "RM60",
  "tier_display_name": "6 days work party",
  "tier_description": "…",
  "claimed_credits": 6,
  "percentage": 30,
  "rule_id": "uuid",
  "rule_was_default": true,
  "computed_at": "2025-11-30T…Z"
}
```

Guests get the `non_member` row with `claimed_credits: 0`,
`percentage: 0`. Round-tripped through `Snapshots::DiscountSnapshot`.

### 5.10 `Pricing::LineItemBuilder`

One line per night, from the snapshot entries (not from live bed records):

| Field | `bed` basis | `lodge` basis |
|---|---|---|
| `kind` | `bed_charge` | `lodge_charge` |
| `description` | `"Sat 6 Dec — 3 beds at Lodge X"` | `"Sat 6 Dec — whole lodge at Lodge X"` |
| `quantity` | `1` | `1` |
| `unit_price` | night `final_price` | night `final_price` |
| `base_price` | night `base_price` | night `base_price` |
| `discount_amount` | member + override discounts | same |
| `amount` | night `final_price` | night `final_price` |
| `display_order` | night index | night index |

`sum(amount)` must equal `booking.total`; the test asserts it.

### 5.11 `BookingPricer` — persistence and guards

Order inside the caller's transaction:

1. `raise BookingNotPriceable` unless `booking.draft?`
2. `raise AlreadyPriced` if `booking.pricing_snapshot.present?`
3. `raise FlatRateUnsupported` if `booking.flat_rate_override.present?`
4. compute the result
5. `booking.update!` the totals, both snapshots and both versions
6. create the line items
7. return the booking

`BookingPricer` records one `status_changed` event explicitly, whose diff
is `base_price`, `discount_amount`, `total` old/new. The snapshot columns
are excluded from that diff (D7), so the event stays small and readable.

**Amended by D2 in `07-cancellation-services-plan.md`.** Drafts are no
longer audited, so the event cannot come from the `Booking` `after_update`
callback. The pricer writes it itself, still inside the submit
transaction; a rolled-back submit takes the event with it.

**Why `draft` only:** the snapshot is a frozen record written at submit.
Re-pricing a `pending_payment` or `confirmed` booking is the unresolved
§11.18.5 question. Until it is decided, an accidental second price is an
error rather than silent drift.

**Idempotence:** a rolled-back submit takes the snapshot with it, so a
retry sees an unpriced draft. A committed submit cannot be re-priced.

### 5.12 Integration with `BookingSubmitter`

```
Booking.transaction do
  with_lodge_lock do
    beds = allocator.allocate
    allocator.write_assignments!(beds)
    BookingPricer.new(booking, beds: beds).call   # NEW
    transition!
  end
end
```

**Ordering:** allocate → price → transition. Pricing sees the actual
allocated beds, so `bed_capacities` is truthful. If pricing fails (no
table, missing cell, no tier), the transaction rolls back the assignments
and the booking stays `draft` with no `requested` event — the same
no-trace guarantee the allocation slice established.

The lodge lock already covers the reads the pricer makes; pricing adds no
second connection and no new lock.

### 5.13 Model changes

| File | Change |
|---|---|
| `app/models/pricing_override.rb` | `by_precedence` scope (priority, scope CASE, created_at, id) |
| `app/models/pricing_table.rb` | `for_scopes(lodge_id:, accommodation_type_id:)` candidate scope |
| `app/models/member_discount.rb` | `covering(credits)` and `for_scopes(...)` scopes |
| `app/models/booking.rb` | exclude `pricing_snapshot`, `discount_snapshot`, `pricing_snapshot_version`, `discount_snapshot_version` from `record_attribute_change_event`; add `priced?` |
| `test/test_helper.rb` | `build_pricing_table`, `build_pricing_override`, `build_priced_booking` helpers |
| — | no migration |

---

## 6. Error classes

All inherit `BookingServiceError` and carry a human-readable `message`
the booking form can show.

| Error | Cause |
|---|---|
| `PricingTableNotFound` | no active table for the scope/date, or the policy pin points at a missing table |
| `PricingCellMissing` | the chosen table has no rate for the basis/night type |
| `DiscountTierNotFound` | the reference tier table is inconsistent: `non_member` is missing, or a member with 1+ credits matches no tier |
| `AlreadyPriced` | the booking already carries a `pricing_snapshot` |
| `BookingNotPriceable` | not in `draft` |
| `FlatRateUnsupported` | `flat_rate_override` is set (D4) |

`PricingTableNotFound` is the "no cell means not bookable" rule from
§3.6a/§3.7: never price at zero.

---

## 7. Test plan

New directory `test/services/pricing/`, plus tests for the pricer and the
submitter integration. Aim for roughly 70–90 new tests.

### `test/services/pricing/table_resolver_test.rb` (~14)

1. lodge-scoped table beats an accommodation-type table
2. newer `valid_from` beats older at the same scope
3. inactive table is ignored
4. not-yet-valid and expired tables are ignored
5. a table for another lodge/type is not a candidate
6. policy `pricing_table_id` is used despite a more specific table
7. policy pin is used even when a scope-based table would be chosen
8. most specific table without the basis falls through to the next
9. fall-through reaches the accommodation-type table
10. no candidate → `PricingTableNotFound`
11. policy pin with no cell for the basis → `PricingCellMissing`
12. a table with one night type but not the other → `PricingCellMissing`
13. `start_date` decides validity for a stay crossing a boundary
14. no accommodation type: only lodge-scoped candidates match

### `test/services/pricing/discount_resolver_test.rb` (~12)

1. guest gets `non_member`, 0%, claimed credits 0
2. guest's claimed credits are ignored
3. member at 1 credit → RM30
4. boundaries: 2 → RM40, 6 → RM60, 10 → RM80, 99 → RM80
5. member at 0 credits → `non_member`, 0% (D2)
6. member with nil credits → `non_member`, 0%
7. lodge-specific tier beats the global tier
8. lodge+type tier beats lodge-only
9. type-specific tier matches the booking's type
10. a tier for another lodge/type does not match
11. inactive/expired tier is ignored
12. member with 1+ credits and a deliberately broken tier table →
    `DiscountTierNotFound`

### `test/services/pricing/override_resolver_test.rb` (~16)

1. no overrides → empty
2. `percentage_off` applies to the member-discounted price
3. `fixed_price` replaces the running price
4. `free` zeroes the night
5. an override covering part of the stay applies only to those nights
6. override wholly outside the stay is ignored
7. `applies_to_price_bases` matching the basis applies
8. basis filter excluding the basis does not apply
9. null basis filter applies to both bases
10. `applies_to_member_tiers` matching the member applies
11. tier filter never applies to a guest
12. null tier filter applies to guests
13. priority order controls stacking (D1)
14. priority tie → lodge scope beats type scope
15. full tie → recently created beats older
16. inactive override is ignored

### `test/services/pricing/calculator_test.rb` (~20)

1. bed basis weekday: rate × beds
2. bed basis Saturday rate
3. mixed weekday/Saturday stay
4. lodge basis uses the lodge rate, not rate × beds
5. three layers in order (base → member → override)
6. a member discount applies to the base price, whatever the basis
7. totals equal the sum of the nights
8. `subtotal - discount totals == total`
9. every amount is a 2-dp string
10. `final_price` is the per-night end state
11. `beds`, `bed_capacities`, `beds_occupied` come from the allocated beds in order
12. target kind/label/lodge id/bed ids
13. `base_pricing` table name/scope/policy lookup and pin fields
14. `matched_cell` exact for a uniform stay, `basis.*` for mixed
15. `member_discount` block carries the tier fields
16. `overrides_applied` aggregates across nights
17. currency from the booking
18. half-up rounding of a non-exact percentage
19. snapshot round-trips through `PricingSnapshot.from_h`
20. discount snapshot round-trips through `DiscountSnapshot.from_h`

### `test/services/booking_pricer_test.rb` (~12)

1. persists `base_price`, `discount_amount`, `total`
2. persists both snapshots and version 1
3. line items: one per night, correct kinds and order
4. `sum(line_items.amount) == total`
5. line descriptions are built from the snapshot
6. refuses an already-priced booking
7. refuses a non-draft booking
8. refuses a flat-rate booking
9. audit event records the three totals
10. audit diff does **not** contain the snapshot blobs
11. a pricing error writes nothing
12. repeated `BookingPricer` call after a rollback succeeds

### `test/services/booking_submitter_test.rb` (extend, ~4)

1. submit prices the booking after allocation
2. snapshot `bed_capacities` matches the allocated beds
3. pricing failure leaves the booking `draft`, with no assignments, no
   snapshot, and no `requested` event
4. a successful submit still sets `pending_expires_at` and the hold

### `test/models/booking_test.rb` (extend, ~2)

1. `priced?` reflects the snapshot
2. snapshot columns are excluded from the automatic attribute diff

---

## 8. Seeds and demo data

No seed changes are required. The demo lodge already has:

- both `bed` and `lodge` cells (`weekday` and `saturday`), and
- a policy permitting both products.

The demo lodge has no accommodation type, which is a valid booking shape
(`accommodation_type_id` is nullable). Tests build their own
accommodation-type-scoped rows.

Optional (not required): a demo `PricingOverride` to show a special in a
fresh install. Defer; it would need an admin-editable explanation and a
date range that does not go stale.

---

## 9. Verification

| Check | Expected |
|---|---|
| `bin/rails test test/services/pricing` | green |
| `bin/rails test test/services` | green |
| `bin/rails test` (full) | green, ~280–300 runs, stable across three consecutive runs |
| `bin/rubocop` | clean |
| `bin/brakeman --quiet --no-pager --exit-on-warn --exit-on-error` | clean |
| `bin/rails zeitwerk:check` | clean |
| `bin/rails db:prepare` + `db:schema:dump` | unchanged schema (no migration) |
| `bin/rails db:seed` twice | idempotent, counts unchanged |
| `bin/bundler-audit` | unchanged; CI stays red only for the 9 pre-existing advisories |

A manual smoke test through `bin/rails runner` against the demo lodge:
build a two-night Saturday/weekday booking, submit it, and print
`pricing_snapshot!` and `line_items.sum(:amount)`.

---

## 10. Implementation order

1. **Pre-step (optional, separate commit):** `bundle update puma net-ssh`
   to clear the 9 advisories and get CI green before the slice.
2. **Models and errors** — scopes, `priced?`, diff exclusion, error
   classes. Tests for the scopes.
3. **`Pricing::TableResolver`** + tests.
4. **`Pricing::DiscountResolver`** + tests.
5. **`Pricing::OverrideResolver`** + tests.
6. **`Pricing::Calculator`**, `Night`, `Result`, `SnapshotBuilder` + tests.
7. **`Pricing::LineItemBuilder`**, `BookingPricer` + tests.
8. **`BookingSubmitter` integration** + ordering/rollback tests.
9. **Docs** — `STATUS.md`, `TODO.md`, this document's status, the
   `05-service-layer-plan.md` "next slice" pointer, and the D1–D8
   decisions.
10. **Full verification** — suite ×3, RuboCop, Brakeman, Zeitwerk, schema.

Each numbered step is a coherent commit; the suite stays green between
them.

---

## 11. Risks and mitigations

| Risk | Mitigation |
|---|---|
| Override stacking is the wrong reading of §3.8 | Isolate it in `OverrideResolver`; one method change to switch to single-winner. Flag in `STATUS.md`. |
| A 0-credit member is mistaken for a guest in reporting | The discount snapshot records `non_member`, 0% for both; `Booking.is_member_booking` remains the authority on membership, and `claimed_credits` is 0 in both cases. Documented in D2. |
| Snapshot writes drift from the frozen shape | Every payload round-trips through the existing readers before save. |
| Rounding makes totals and line items disagree | Half-up per night; totals are sums of rounded nights; tests assert reconciliation. |
| Pricing failure leaves beds held | Price inside the submit transaction, after allocation and before transition; tests assert the rollback. |
| Snapshot blobs pollute the audit trail | Exclude them from the automatic diff; test asserts it. |
| Multi-night stays crossing a rate-card boundary are ambiguous | Start-date table selection, per-night override dates; documented (D3). |

---

## 12. Definition of done

- [x] All D1–D8 decisions recorded in this document and `STATUS.md`
- [x] Three-layer calculator implemented as a pure service
- [x] Table, discount and override resolvers with specificity and
      fall-through
- [x] Guest and member pricing paths
- [x] `pricing_snapshot`, `discount_snapshot`, totals and line items
      written once at submit
- [x] Pricing runs after allocation inside the lodge-lock transaction
- [x] Every snapshot validates against its versioned reader
- [x] ~70–90 new tests, full suite green three times
- [x] RuboCop, Brakeman, Zeitwerk clean; schema unchanged
- [x] `STATUS.md`, `TODO.md` and `05-service-layer-plan.md` updated

---

## 13. Related documents

- `01-domain-model.md` — §3.6a, §3.7, §3.8, §3.12, §3.14, §6.1, §6.2,
  §11.18.5, §11.19
- `03-stack.md` — §4.4 rules engine, §4.5 snapshots, §7 testing
- `04-implementation-plan.md` — Phase 3 snapshot value objects
- `05-service-layer-plan.md` — allocation slice and the "next slice"
  candidate list
- `pricing-engine-logic.html` — flowchart of the three layers, table and
  tier resolution, override precedence, the per-night loop, the guards,
  and the frozen writes
- `TODO.md` — item 7, open questions
