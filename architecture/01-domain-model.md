# Domain Model — Bookings System

**Last updated:** revised — the bed-centric model (§2, §3.4–§3.10, §4,
§6.2) replaced the earlier bunk/mode-centric model.
**Status:** Revised. The bed, target, and pricing-basis model is settled;
see §11.12–§11.16 for the decisions and §11.17 for what remains open.
Rooms have been removed from v1 (§3.4, §11.14); see §11.14 for what that
gives up and how rooms could return.

This document describes the domain model for a club bookings system serving
several lodges containing beds. It is stack-agnostic — only
the entities, attributes, relationships, and behaviours are defined here.

The model has been derived from:
- Functional requirements (members, guests, payments, discounts, audit)
- The legacy `riparide` Rails codebase as a reference for accommodation
  booking concepts (read for ideas; not copied)
- Iterative conversation about simplification (no per-user accounts, shared
  member credential, honour-system work-party credits, admin-driven policies)

---

## 1. Core principles

These principles shape specific decisions throughout the model.

1. **No per-user accounts; email identifies the booking owner.** Members
   use a single shared credential to access the booking flow. Guests fill
   in a form. Admin users have separate accounts. This deliberately
   diverges from riparide, which conflates members and guests in one
   `users` table.

   **Every booking requires an email address, including member
   bookings.** With no accounts, email is the only thing that identifies
   who a booking belongs to, and it is the channel every notification
   is delivered through. See §7.0.

   Audit actors are identified by:
   - `admin_id` for admin-initiated events
   - the literal string `"shared_member_credential"` for member-bookings
   - `contact_email` for guest events

2. **Snapshotted booking data.** At booking time, every value that
   influences the booking (discount tier, prices, policy, etc.) is
   captured onto the booking record. Subsequent edits to rules do not
   retroactively change existing bookings.

3. **Discounts, cancellation rules, pricing tables, and pricing
   overrides are data, not code.** They live in tables, editable by
   admins via UI. The code that *applies* them is generic; the rules
   themselves are configurable. No rule composition — each table is a
   flat, predictable structure an admin can reason about.

4. **Append-only audit trail.** Booking history (state changes, edits,
   cancellations) is recorded in an append-only `BookingEvent` table.
   Never updated, never deleted. This is the audit trail required by
   compliance.

   The `Booking` record itself *is* mutable (status changes, admin edits);
   the `BookingEvent` table is the immutability guarantee. Every change to
   a `Booking` must produce a corresponding `BookingEvent`.

5. **External member integration is deferred.** Member identity is not
   stored in this system for v1. Members self-declare their work-party
   credit count at booking time (honour system). A `MemberProvider`
   interface for an external member database is **not** built until
   integration becomes a real requirement. (See §11.1.)

6. **Beds are the unit of inventory; the target is the unit of pricing.**
   A booking always occupies one or more *beds* (sleeping units) for a
   range of nights. "Booking some beds" and "booking a lodge" are not
   separate concepts — they are ways of *selecting* beds, and the selection
   is recorded on the booking as its **target**. Availability is tracked
   per bed per night; pricing is determined by the recorded target's
   **price basis**. The two are deliberately separate: filling a lodge by
   accident does not change the price. See §3.5, §3.6, §3.9, §4.5.

---

## 2. Entity overview

```
Lodge ─< Bed ─< BedAssignment >─ Booking
Lodge ─< LodgeAccommodationType >─ AccommodationType
Lodge ─< LodgeClosure            (admin-blocked dates; whole lodge or specific beds)

Lodge ─< Policy   (may be booked as a whole; per-bed booking permitted?)

Lodge ─< PricingTable (scope_kind: lodge)
AccommodationType ─< PricingTable (scope_kind: accommodation_type)

Lodge ─< PricingOverride (scope_kind: lodge)
AccommodationType ─< PricingOverride (scope_kind: accommodation_type)

Lodge ─< CancellationPolicyRule (per-lodge overrides)
Lodge ─< MemberDiscount (per-lodge tier overrides)

Booking ─> AccommodationType
Booking ─< BookingCancellation
Booking ─< BookingBedRequest    (what was asked for: kind + count per kind)
Booking ─< BedAssignment >─ Bed
Booking ─< LineItem
Booking ─< BookingEvent


AdminUser (separate identity, password auth)
Payment (stub processor; will be Stripe later)
```

**The two booking kinds.** A booking is one of:

| Booking kind | Selects | Price basis |
|---|---|---|
| `bed` | a named mix of beds at a lodge | `bed` |
| `lodge` | every bed at a lodge | `lodge` |

Every booking resolves to a **set of beds**. Occupancy is recorded against
those beds; the request is recorded separately and is what determines the
price. See §3.9, §3.9a and §4.5.

---

## 3. Entities in detail

### 3.1 Lodge

A bookable property belonging to the club.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `name` | string | non-empty |
| `description` | text | |
| `photos` | array (refs to assets) | order matters |
| `street`, `city`, `postcode`, `region`, `country` | string | |
| `contact_name`, `contact_phone`, `contact_email` | string | admin-side contact |
| `active` | bool | soft-delete toggle |
| `created_at`, `updated_at` | datetime | |

Relationships:
- `Lodge has many Bed`
- `Lodge has many LodgeAccommodationType` (which types it offers)
- `Lodge has many LodgeClosure` (blocked dates)
- `Lodge has many PricingTable` (when scope_kind = lodge)
- `Lodge has many PricingOverride` (when scope_kind = lodge)
- `Lodge has many CancellationPolicyRule` (per-lodge overrides)
- `Lodge has many MemberDiscount` (per-lodge tier overrides)
- `Lodge has one Policy`

### 3.2 AccommodationType

A category of stay (e.g. "catered" vs "self-catered").

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `code` | string (unique) | `"catered"`, `"self_catered"` |
| `label` | string | "Catered", "Self-catered" |
| `description` | text | optional |
| `active` | bool | |

Seeded with two fixed codes for v1: `catered`, `self_catered`. The model is
not closed to adding more (e.g. "glamping", "bunkroom only") — admins could
add new codes later, but UI does not expose this in v1.

### 3.3 LodgeAccommodationType

Join table: which accommodation types each lodge offers.

| Field | Type | Notes |
|---|---|---|
| `lodge_id` | FK | |
| `accommodation_type_id` | FK | |
| `active` | bool | |

Composite unique index on `(lodge_id, accommodation_type_id)`.

### 3.4 Room — removed from v1

**Rooms are not part of the v1 domain model.** The earlier revision of this
document modelled `Room` as a bookable space containing beds, with a
`room` price basis and a deliberate price cliff (§11.14). That is gone.

**Why.** The club operates self-serve on arrival: guests are allocated to
rooms by whoever checks them in, and the booking does not name a room. The
physical arrangement is an operational matter, not part of the booking
contract. Selling "a room" as a unit would also mean promising the guest a
specific room, which the club does not do.

**What replaced it.** A lodge holds a flat pool of beds. A booking selects
a *count* of beds at a lodge; the system allocates which specific beds
those are at booking time.

**What was given up.**

| Lost | Consequence |
|---|---|
| The `room` price basis | Price bases are `bed` and `lodge`. Per-room price differentiation is not expressible. |
| The price cliff (§11.14) | A room rate no longer exists, so there is no room-rate-vs-bed-rate comparison. |
| Whole-room booking | The middle granularity between "a bed" and "the whole lodge" is gone. |
| Per-room availability view | Availability is a bed count per lodge-night, not a grid of rooms. |
| `Policy` on a room | `Policy` is lodge-scoped only. |

**Why this was worth it.** Retrospectively adding a target concept to a
booking model means rethinking what a booking records about what was
requested, which price bases exist, what `Policy` decides, and what the
availability rollup returns. Doing that later means doing it badly, on
top of a working system. Doing it now, before the service layer exists,
meant the service layer could be written against the simplified model
from the start.

**Rooms may come back.** If the club later wants to sell a specific room,
or to let guests choose a particular bunk — which *is* located in a
specific room — then `Room` returns, `bed.room_id` returns, and `room`
joins the booking kinds and price bases. The parts of the model that would
need to change are:

- `beds` gains `room_id` (and `lodge_id` becomes derivable rather than
  stored)
- `Booking.booking_kind` gains `room`; `price_basis` gains `room`;
  `bookings.room_id` is added (a room is a *product* with its own
  location, so it needs its own column — see §11.19)
- `PricingTable.scope_kind` and `PricingOverride.scope_kind` gain `room`
- `Policy.target_kind` gains `room`, and `allows_whole_target` /
  `allows_bed_target` gain their room-level meaning
- the `cells` blob gains a `room` key (§3.7)
- `pricing_snapshot.target.room_ids` returns (§6.2)
- allocation gains a room-scoped variant, and the specificity ordering
  (§3.7) gains its `room` tier

The polymorphic `scope_kind`/`scope_id` and `Policy.target_kind`/
`Policy.target_id` pairs are deliberately kept in this shape so that
adding `room` back is a data change rather than a schema change. The
`room` value is simply not currently offered. The *booking* target is
not one of these pairs: `Booking.booking_kind` is a product descriptor,
not a pointer to an entity (§11.19).

**Bed `kind` is unaffected.** `Bed.kind` (§3.5) survives the removal of
rooms. The mix of bed types at a lodge — doubles, bunks, sofas — is real
and administratively interesting, even though *where* those beds are is not
material to a booking for now. Per-kind pricing remains deferred (§11.17
#3) and can be added via the `cells` blob with no schema change.

### 3.5 Bed

A bookable sleeping unit within a lodge. This is the atomic unit of
inventory: **availability is tracked per bed per night.**

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `lodge_id` | FK → Lodge | |
| `kind` | string | bed type; default `'bunk'` — see below |
| `label` | string | "Top", "Bottom", "Double bed" — display only |
| `capacity` | int | people this bed sleeps; default 1; must be > 0 |
| `active` | bool | |
| `created_at`, `updated_at` | datetime | |

Index on `(lodge_id, active)`.

**Beds belong directly to a lodge.** There is no `room_id` (§3.4). The
beds at a lodge form one flat pool; a booking takes a count from that
pool.

#### `kind`

The kind of sleeping unit. Most beds in a club lodge are `'bunk'`, but
other kinds exist (a double bed that sleeps two, a sofa, a triple frame).

Modelled as a **string column with an inclusion validation**, not a
lookup table, and not a Rails `enum` — a `kind` is a short stable
vocabulary, and the set is expected to stay small. The list lives in
code so it is enforced consistently:

```ruby
class Bed < ApplicationRecord
  KINDS = %w[bunk single double queen king sofa triple other].freeze

  # Suggested people-capacity when an admin picks a kind.
  # A UI convenience only — Bed.capacity is authoritative and overridable.
  DEFAULT_CAPACITY = {
    "bunk" => 1, "single" => 1, "double" => 2, "queen" => 2,
    "king" => 2, "sofa" => 2, "triple" => 3, "other" => 1
  }.freeze

  validates :kind, inclusion: { in: KINDS }
  validates :capacity, numericality: { greater_than: 0 }
end
```

`'other'` is the escape hatch: an unusual sleeping arrangement uses
`kind = 'other'` with a descriptive `label`. If the club later needs
admin-editable kinds or per-kind pricing, `kind` can be promoted to a
lookup table (`BedKind`) without changing the meaning of existing rows —
but that is not required for v1.

**`kind` survives the removal of rooms (§3.4).** The club has doubles
"here and there"; that they happen to sit in different rooms is not
material to how a booking is made. `kind` remains the classification of
the bed and the input to any future per-kind pricing (§11.17 #3).

#### `capacity` and `kind` are related but not redundant

`capacity` is authoritative for occupancy; `kind` is for classification,
display, and future pricing. They can disagree (a `kind = 'double'` bed
set up as a single for a season), which is why `capacity` is stored
rather than derived from `kind`.

#### Beds are interchangeable to the booker, identifiable in the data

A member does not choose "Bed 4". They choose a count ("3 beds at Lodge
X"), optionally filtered by kind ("1 double bed"), and the system
allocates which beds are used. But each bed has an identity in the data
so that occupancy can be recorded and rolled up.

That distinction is what makes the lodge rollup computable (§3.6) without
the member ever seeing a bed list.

#### Derived lodge capacity

As with the room's two derived numbers (§3.4, removed), the lodge has two
derived quantities that must not be conflated:

| Derived quantity | Meaning |
|---|---|
| `beds_total` | count of beds at the lodge — how many *bookable units* |
| `people_capacity` | sum of bed capacities — how many *people* can be accommodated |

A lodge with four bunks and one double bed has `beds_total = 5` and
`people_capacity = 6`. "The lodge is fully booked" is a statement about
`beds_total` (every bed occupied), not about `people_capacity`. A double
bed booked by one person is still an occupied bed.

### 3.6 LodgeClosure

An **exception** row: a date an admin has closed off. Availability itself
is *not* stored here — it is derived from `BedAssignment` (§3.10). This
table holds only the things that are not bookings.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `lodge_id` | FK → Lodge | |
| `bed_id` | FK → Bed, nullable | `null` = every bed at the lodge; otherwise just that bed |
| `date` | date | single calendar night |
| `reason` | enum | `admin_block` \| `maintenance` \| `closed_season` |
| `notes` | text, nullable | admin-only |
| `created_at`, `updated_at` | datetime | |

Composite unique index on `(lodge_id, bed_id, date)`.

**A closure is an availability fact, and nothing else.** It says "these
beds are not sellable on this date". It does not carry a price, because a
bed that cannot be bought has no price to override.

Price specials — "these dates cost more", "half price this week" — are
`PricingOverride` rows (§3.8), which already carry date ranges, priority,
and three effect types. Splitting the two concerns means a closure never
has to answer a question it is badly placed to answer.

**A closure may cover the whole lodge or a subset of its beds.**
`bed_id IS NULL` closes every bed at the lodge for that night. A row with
a `bed_id` closes just that bed — which is how an admin closes a few beds
for maintenance without taking the whole lodge out of service.

The availability check for a bed on a night is therefore a single
condition: *is there a closure for this date that covers this bed?* where
"covers" means the closure's `bed_id` is null (whole lodge) or matches
this bed.

**Why the old `RoomAvailability` table was replaced.** It previously
carried both booking occupancy (`status = pending` / `booked`) and admin
exceptions (`status = blocked`). Two sources of truth for the same
question — "is this free?" — with a `pending` state whose purpose was to
prevent double-booking. Under the bed model that problem disappears:
occupancy is a `BedAssignment` row, and the unique constraint on
`(bed_id, night_date)` makes double-booking structurally impossible. The
`pending` hold is now simply a `BedAssignment` written at `pending_payment`
time (see §4.4).

What remains genuinely useful from the old table is the admin's ability
to close a date. That is what `LodgeClosure` keeps.

#### Modelling approach: data rows, not a rules engine

Availability and closures are modelled as **explicit rows**, not as
configurable rules. A rules engine (e.g. "closed every Sunday", "closed
20 Dec – 15 Jan yearly") would be more expressive but adds significant
software complexity and admin configuration overhead. For v1, simpler is
better: admins block/unblock dates explicitly via UI.

If closure patterns become significantly more complex in the future,
that's the trigger to introduce a rules engine. Not in scope now.

**Not modelled: booking-kind windows.** A closure is absolute: it closes
the covered beds for every booking kind. There is no way to close a lodge
to individual bed bookings while leaving it open to whole-lodge bookings
(or the reverse). That is recorded as an open question in §11.17.

### 3.6a Policy

Admin-controlled rules about **what may be booked** and **at what
price**. A `Policy` hangs off a `Lodge` and decides which *targets* that
lodge may be offered as.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `target_kind` | enum | `lodge` (only `lodge` is currently offered; `room` may return — see §3.4) |
| `target_id` | FK (polymorphic) | the Lodge this policy governs |
| `allows_whole_target` | bool | may this lodge be booked as a single unit? |
| `allows_bed_target` | bool | may individual beds at it be booked? |
| `pricing_table_id` | FK → PricingTable, nullable | when set, authoritative for this policy's target kind |
| `valid_from` | date | |
| `valid_to` | date, nullable | null = open-ended |
| `active` | bool | |
| `notes` | text, nullable | admin-internal |
| `created_at`, `updated_at` | datetime | |

Unique index on `(target_kind, target_id)`.

**Why the pair is kept when only one kind is offered.** `target_kind` is
currently always `lodge`. It is kept as a polymorphic pair for the same
reason `PricingTable.scope_kind` and `PricingOverride.scope_kind` are:
if rooms come back (§3.4), adding the room-level policy is a data
change, not a schema change.

#### What a Policy decides, and what it does not

A `Policy` answers **two questions**:

1. **Is this kind of booking offered?** `allows_whole_target` — "may this
   lodge be booked as a whole?" `allows_bed_target` — "may beds at it be
   booked?"
2. **At what price?** `pricing_table_id` when set; otherwise the
   scope-based resolver in §3.7 is used.

A `Policy` does **not** answer **"is it free?"** That is availability,
and it is derived from `BedAssignment` (§3.10) and `LodgeClosure`
(§3.6). The two are separate concerns and the separation is load-bearing:

| Concern | Owner |
|---|---|
| Which kinds of booking are offered | `Policy` |
| What each costs | `Policy` → `PricingTable` (or scope-based resolver) |
| Whether the requested beds are free for a date range | `BedAssignment` + `LodgeClosure` |
| How much of a lodge is taken | derived rollup |

**A soft-deleted lodge is not bookable.** `Lodge#active` is a soft-delete
toggle (§3.1). When it is false the lodge is refused before the policy is
consulted, whatever the policy row says.

#### The consequence: filling a lodge does not change the price

This is the reason `Policy` exists as a separate concept. If the price
basis were derived from the arithmetic — "this booking happens to
occupy every bed at the lodge, therefore charge the lodge rate" — then a
member who happened to book twenty of twenty beds would be charged a
different amount from one who booked nineteen, with no admin decision
involved and no way for the member to predict it.

Under the `Policy` model the price basis is **the kind of booking the
member selected**, recorded on the booking at creation time and frozen
there. Booking three beds is priced per bed even if a later booking
fills the lodge. Booking "the whole lodge" is priced at the lodge rate
because that is the kind of booking that was selected.

A lodge may be configured either way:

| `allows_whole_target` | `allows_bed_target` | Effect |
|---|---|---|
| false | true | Sold per bed only. |
| true | true | Either is offered; the two carry different prices. |
| true | false | Sold only as a unit; individual bed bookings refused. |

The admin UI must show both options side by side with their prices
where both are offered, so a member can see the saving from taking the
whole lodge rather than comparing themselves to a cheaper neighbour.

#### `pricing_table_id` is optional

When set, the policy points at a specific `PricingTable` and that table
is authoritative for the target kind — useful when whole-lodge and
per-bed pricing live in different tables. When null, the resolver falls
back to the scope-based lookup in §3.7, which finds the most specific
active table for the scope and date range.

A `Policy` pointing at a table with **no matching cell** is a
configuration error; the admin UI should prevent saving it, and the
resolver should raise rather than silently price at zero.

#### Bed-kind policies

`Policy` attaches to `Lodge` only. Individual beds do not carry a
policy: per-bed pricing is the lodge's per-bed rate, and a bed's `kind`
affects pricing only if the club later introduces per-kind rates (§3.7).

### 3.7 PricingTable

Base price table. Defines what a booking costs *before* any member tier
discount and any specials/overrides.

The model is intentionally simple: a `PricingTable` row is a named price
list scoped to a specific bookable target (a lodge, or an accommodation
type), valid for a date range, with rates stored as a jsonb `cells`
structure keyed by **price basis** and night type.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `name` | string | "Lodge X — Summer 2025" |
| `scope_kind` | enum | `lodge` \| `accommodation_type` (`room` may return — see §3.4) |
| `scope_id` | FK (polymorphic by `scope_kind`) | the entity this table prices |
| `valid_from` | date | |
| `valid_to` | date, nullable | null = open-ended |
| `active` | bool | |
| `cells` | jsonb | see structure below |
| `notes` | text, nullable | admin notes |
| `created_at`, `updated_at` | datetime | |

**`scope_kind` and the price basis are orthogonal axes.**

- `scope_kind` says *which entity* the table prices — a lodge or an
  accommodation type.
- The `cells` key says *at what granularity* the rate applies — per bed
  or per whole lodge.

A lodge-scoped table can carry both bases. The specificity ordering
(§ below) picks the table; the basis picks the cell within it.

#### `cells` structure

```json
{
  "bed": {
    "weekday": 70.00,
    "saturday": 80.00
  },
  "lodge": {
    "weekday": 600.00,
    "saturday": 700.00
  }
}
```

The two keys correspond exactly to the two **price bases** (§3.9):

| Key | Applies when the booking's kind is… |
|---|---|
| `bed` | a requested mix of beds |
| `lodge` | the whole lodge (every bed at it) |

A basis with no entry in `cells` is *not priceable*. Combined with
§3.6a, a missing cell means the admin has not configured that rate — the
booking flow does not offer the target.

`night_type` is currently `weekday` (Sun–Fri) or `saturday`. If the
club ever wants a finer split (e.g. "long weekend Friday"), the cells
extend with new keys; no schema change needed.

**There is no `flat_per_stay` basis.** A flat charge for the whole stay
regardless of night count is a different *pricing axis* (per-stay rather
than per-night), not a different basis, and it multiplies the
combinatorics. It is deferred; see §11.17.

**There is no `partial_lodge` basis.** A selection that covers some but
not all beds of a lodge is priced per bed. Only a *complete* lodge is a
distinct basis.

**The `room` basis is gone** (§3.4). A lodge's beds form one pool, and
the guest is not told which beds they get, so there is no room to sell.

#### Per-kind rates may be added later without a schema change

The `cells` blob can carry a `bed_by_type` section for per-kind pricing
(§11.17 #3):

```json
{
  "bed": { "weekday": 70.00, "saturday": 80.00 },
  "bed_by_type": {
    "double": { "weekday": 120.00, "saturday": 140.00 }
  }
}
```

`Bed.kind` already exists (§3.5), so this needs no schema change — only
a resolver change and an admin form change. Not in scope for v1.

#### Lookup at booking time

The lookup is driven by the booking's **price basis** (§3.9) and its
**scope**, which depend on the target:

| Basis | Scope candidates, most specific first |
|---|---|
| `bed` | the lodge → the accommodation type |
| `lodge` | the lodge → the accommodation type |

```
SELECT cells FROM pricing_tables
WHERE active = true
  AND valid_from <= :booking_date
  AND (valid_to IS NULL OR valid_to >= :booking_date)
  AND (
    (scope_kind = 'lodge'             AND scope_id = :lodge_id) OR
    (scope_kind = 'accommodation_type' AND scope_id = :accom_type_id)
  )
ORDER BY
  CASE scope_kind
    WHEN 'lodge'             THEN 2
    WHEN 'accommodation_type' THEN 1
  END DESC,
  valid_from DESC
LIMIT 1
```

**Specificity wins.** A lodge-scoped table overrides an
accommodation-type-scoped table. This lets a particular lodge be priced
differently from the club's default without changing the default.

**The `room` tier returns with rooms.** The `CASE` expression is written
out longhand because it cannot reference an aliased column. When rooms
come back (§3.4), the expression gains a `'room' THEN 3` branch.

The selected table must contain a cell for the booking's basis. If it
does not, the resolver falls through to the next most specific candidate
rather than pricing at zero — see §3.6a, which makes a `Policy` pointing
at a table with no matching cell a configuration error.

**A `Policy.pricing_table_id` overrides this lookup entirely** for that
policy's target kind. The table it points at is used as-is; the
specificity ordering does not apply.

#### Per-night rate selection

Each night in the booking range is priced independently:

```
for each night:
  night_type = saturday?(date) ? "saturday" : "weekday"
  rate = cells[basis][night_type]
```

Price specials for a given night or range of nights come from
`PricingOverride` (§3.8), applied after the base rate is selected.

#### Why a `cells` blob and not separate rows per (basis, night_type)?

- **One row per pricing scenario.** An admin setting "summer rates"
  creates one row, not 4 rows. Editing a single rate touches one
  field, not multiple rows. Reasoning is simpler.
- **Basis flexibility.** New price bases can be supported without
  schema changes — just add a new key to `cells`.
- **The lookup doesn't care.** Specificity is determined by `scope_kind`,
  not by which cells are populated.

The trade-off: querying "which tables have a Saturday rate over $100?"
is harder (requires jsonb path expressions) than it would be with
separate columns. This is acceptable because admin reports don't need
this kind of cross-cutting query.

### 3.8 PricingOverride

Time-bounded specials and one-off discounts layered on top of `PricingTable`.
Examples:

- "50% off Labour Weekend at Lodge X"
- "Member stays free on this particular date"
- "Catered accommodation 30% off for the next week"

`PricingOverride` is **not** a rules engine. It's a single table that
covers the common admin scenarios without requiring rule composition.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `name` | string | admin-facing label, e.g. "Labour Weekend 2025 — 50% off" |
| `description` | text | plain-language explanation shown to bookers when the override applies, e.g. "50% off all stays at Lodge X over Labour Weekend." **Authored by the admin** who creates the override; free text, no templating. |
| `scope_kind` | enum | `lodge` \| `accommodation_type` (`room` may return — see §3.4) |
| `scope_id` | FK (polymorphic by `scope_kind`) | the bookable target this override applies to |
| `date_from` | date | inclusive |
| `date_to` | date | inclusive |
| `effect_type` | enum | `percentage_off` \| `fixed_price` \| `free` |
| `effect_value` | decimal, nullable | percentage (0–100) for `percentage_off`; price amount for `fixed_price`; null for `free` |
| `applies_to_price_bases` | jsonb array, nullable | list of price bases (`"bed"`, `"lodge"`); null = applies to all |
| `applies_to_member_tiers` | jsonb array, nullable | list of tier codes (`"RM30"`, `"RM40"`, ...); null = applies to all (members and non-members) |
| `priority` | int | higher wins when multiple overrides match; default 0 |
| `active` | bool | |
| `notes` | text, nullable | admin-internal notes; not shown to bookers |
| `created_at`, `updated_at` | datetime | |
| `created_by_admin_id` | FK → AdminUser | |

**`applies_to_price_bases`** lets an override target a price basis — for
example "50% off when the whole lodge is taken" applies to the `lodge` basis
only. `null` means the override applies regardless of basis.

#### Lookup at booking time

Find all overrides matching the booking's scope, dates, price basis, and
member tier:

```
SELECT * FROM pricing_overrides
WHERE active = true
  AND date_from <= :booking_end_date
  AND date_to >= :booking_start_date
  AND (
    (scope_kind = 'lodge'              AND scope_id = :lodge_id) OR
    (scope_kind = 'accommodation_type' AND scope_id = :accom_type_id)
  )
  AND (
    applies_to_price_bases IS NULL OR
    :price_basis = ANY(applies_to_price_bases)
  )
  AND (
    applies_to_member_tiers IS NULL OR
    :member_tier_code = ANY(applies_to_member_tiers)
  )
ORDER BY priority DESC
```

**Tier-specific overrides apply to members only.** A guest booking is
not in a member tier, so `:member_tier_code` is null for them and the
third clause does not match. Non-members pay full price and never
receive a tier-restricted override.

Apply the matching overrides in priority order to the running price.

#### Effect types

- **`percentage_off`**: subtract `effect_value`% from the running price.
  `effect_value` must be in (0, 100].
- **`fixed_price`**: replace the running price with `effect_value`
  (e.g. "$50 flat regardless of base rate").
- **`free`**: zero out the price. Equivalent to `percentage_off` with
  `effect_value = 100` but semantically distinct for reporting.

#### Order of operations

Pricing is computed in three layers, applied in order:

1. **Base price** from `PricingTable` (most-specific applicable table,
   cell selected by price basis).
2. **Member tier discount** from `MemberDiscount` (percentage off).
3. **Pricing override(s)** from `PricingOverride` (one or more).

So "50% off Labour Weekend at Lodge X" means 50% off the
*already-member-discounted* price. This is the natural reading and the
simpler mental model for admins.

**The discount applies to the computed base price, whatever that is.**
If the base price is a room rate of 140.00 and the member tier is 30%,
the member pays 98.00 — *not* 420.00 − 30% = 294.00. The base price is
the base price, whatever basis produced it.

If two overrides match the same dates, the higher `priority` wins. If
priorities tie, the more-specific `scope` wins. If still tied, the
most recently created wins.

#### Audit

Each applied override is recorded in `Booking.pricing_snapshot.overrides`
(see §6.2) with its computed effect, so refunds and disputes can be
resolved without re-running the pricing engine.

### 3.9 Booking

The central record. Captures everything about a reservation.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `confirmation_token_hash` | string (unique, indexed) | hashed; raw token emailed |
| `confirmation_token_rotated_at` | datetime, nullable | when the token was last rotated (re-sent); null = original token still active |
| `booking_kind` | enum | `bed` \| `lodge` — **the kind of booking**; what product was selected (`room` may return — see §3.4, §11.19) |
| `price_basis` | enum | `bed` \| `lodge` — how it is priced; see §4.5, §11.19 |
| `accommodation_type_id` | FK → AccommodationType, nullable | nullable if not applicable |
| `lodge_id` | FK → Lodge | **the lodge booked** — known up front from the booking form; required (§11.19) |
| `bed_count` | int | how many beds were asked for in total; equals the sum of the request rows (§3.9a) |
| `requires_admin_approval` | bool | derived from the target kind and policy; admin can override |
| `approved_by_admin_id` | FK → AdminUser, nullable | |
| `approved_at` | datetime, nullable | |
| `status` | enum (state machine) | see §4 |
| `pending_expires_at` | datetime, nullable | when the bed hold lapses; set on entry to `pending_payment` (§4.4) |
| `start_date` | date | inclusive |
| `end_date` | date | exclusive (i.e. checkout day) |
| `nights` | int (computed) | `end_date - start_date` |
| `contact_name` | string | always required |
| `contact_email` | string | **always required, for every booking including members** — normalised (trimmed, lowercased). The orchestration channel for the booking *and* the de facto identifier of the booking owner. |
| `contact_phone` | string | required |
| `is_member_booking` | bool | true if shared credential was used |
| ~~`member_work_party_credits`~~ | — | **replaced by `BookingCreditClaim`** (§3.14a). A booking made for a family can carry one claim per group of beds at the same credit code. |
| `base_price` | decimal | total before discount |
| `discount_amount` | decimal | total discount applied |
| `total` | decimal | final amount charged |
| `currency` | string (3-letter) | e.g. `"NZD"` |
| `discount_snapshot` | jsonb | see §6.1 |
| `pricing_snapshot` | jsonb | see §6.2 |
| `flat_rate_override` | decimal, nullable | admin-set flat amount; replaces per-night calc |
| `flat_rate_reason` | text, nullable | admin note explaining override |
| `flat_rate_set_by_admin_id` | FK, nullable | |
| `flat_rate_set_at` | datetime, nullable | |
| `special_notes` | text, nullable | from booker |
| `created_at`, `updated_at` | datetime | |

#### What was requested

`booking_kind` + `lodge_id` + the `BookingBedRequest` rows (§3.9a) record
**what was requested** — which lodge, which kind of booking, and which
beds of which kinds. `price_basis` records **how it is priced**, which for
a whole-lodge booking differs from the sum of the underlying bed rates
(§3.7).

The two are recorded separately and **frozen at booking time**. A later
change to the club's rates, to the lodge's policy, or to the lodge's bed
composition does not re-price an existing booking.

`booking_kind` and `price_basis` usually agree — a whole-lodge booking is
priced on the `lodge` basis — but they are stored separately because the
pricing basis is what the rate lookup and the overrides key off, and
keeping them distinct lets a future policy express "this lodge is sold
as a unit but priced per bed" without a schema change. `price_basis` is
therefore **not derivable** from `booking_kind`; the booking-creation
path sets it explicitly (§11.19).

`booking_kind` is not a pointer to a table. Every booking is at exactly
one lodge, so there is nothing to discriminate — `booking_kind` selects
the policy switch, the approval route and which request shape applies
instead (§11.19).

#### The `bed` kind is a mix of kinds and counts, not a selection

A `bed`-kind booking does not name particular beds. It names **how many
beds of which kinds** it wants — "one double and two bunks" — and the
system allocates which beds of each kind those are at booking time
(§4.5, §4.6).

This is the consequence of removing rooms (§3.4). The guest does not
choose "Bed 4" and does not choose a room; they choose a mix of bed
kinds, and the club allocates the physical beds on arrival.

The request lives in `BookingBedRequest` rows (§3.9a). `bed_count` on the
booking is the total across those rows, written once and never changed.

#### The location is the lodge

`lodge_id` is **an input, not a derived field**. It is known from the
moment the member selects a lodge in the booking form, and it is
required. This is what makes the rest of the model work:

- a draft booking is locatable, filterable and priceable before it holds
  any beds;
- the advisory lock is taken on the lodge before allocation runs
  (§4.5:1569-1576);
- the `Policy` gate and the rate lookup are both lodge-scoped (§3.6a,
  §3.7).

`room_id` is gone with rooms (§3.4). Every booking has exactly one
location: the lodge. The `BedAssignment` rows are always the authority
on *which beds*; `lodge_id` says *where*, and the assignment rows are
derived from it rather than the other way round.

`lodge_id` is audited: moving a booking to another lodge is a
`target_changed` event (§5:1820-1829).

**Indexes:** `contact_email` is indexed but **not unique** — one person
may hold multiple bookings. `confirmation_token_hash` is unique and
indexed. `status` and `start_date` are indexed for the admin booking list.
`lodge_id` is indexed for the admin filters.

Non-uniqueness of `contact_email` is intentional, not an oversight.
Several bookings under one address is normal (a member booking for
their household, repeat visits). Two *people* sharing one address is
also fine: if they share access to the inbox they are indistinguishable
for the booking system's purposes, so the system does not pretend to
tell them apart. Admin-facing search by email returns everything
associated with that address.

#### Token rotation (re-sendable links)

The link must be re-sendable — a member who lost the email needs a way
back in. Rotation is the mechanism:

1. Generate a fresh random token.
2. Overwrite `confirmation_token_hash` with the new token's hash.
3. Set `confirmation_token_rotated_at` to now.
4. Append a `BookingEvent` of type `link_resent`.
5. Email the new URL.

**The previous token stops working immediately.** The old link 404s.

This is deliberate and acceptable: the link is a *handle to* a booking,
not the booking's identity. Every issued link resolves to the same
booking; invalidating an old one loses no data and changes no state.
The booking's history, pricing, cancellation, and audit trail are all
keyed on `booking_id` and are unaffected.

Rotation also gives per-link revocation for free — "kill the link" is
"rotate it" — without needing to track multiple concurrent tokens.

The only downside is that a user holding an older email must use the
newest one. The email should say so explicitly ("this link replaces any
previous link for this booking").

`confirmation_token_rotated_at` exists so support can answer "why does
my old email not work?" without digging through the event log. The
`link_resent` event additionally captures who asked for the re-send.

### 3.9a BookingBedRequest

**What was asked for.** One row per bed kind in the booking's request,
with how many beds of that kind were wanted.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `booking_id` | FK → Booking | not null |
| `bed_kind` | string | a value from `Bed::KINDS` (§3.5) |
| `bed_count` | int | how many beds of this kind; > 0 |
| `created_at`, `updated_at` | datetime | |

Composite unique index on `(booking_id, bed_kind)` — a booking cannot ask
for two doubles.

**The request is a mix.** A booking's request is a set of these rows:

```
booking_id | bed_kind | bed_count
────────────────────────────────
       1   | double  |    1
       1   | bunk    |    2
```

One booking, one request, one mix. The rows are not independent facts
about the world — they are the parts of a single request, and they are
written together in one transaction.

**The request is an input, not a result.** It records what the member
asked for, not which physical beds were allocated. The allocation is
recorded separately, in `BedAssignment` rows (§3.10), which are the
authority on occupancy. A booking that asked for one double and two
bunks might be allocated a different double or a different bunk on a
different night; the request is unchanged either way.

**A whole-lodge booking has no request rows.** `booking_kind = "lodge"`
means "every active bed at the lodge" — that is a rule, not a list the
member composed (§4.5). The rows are written only for a `bed`-kind
booking.

**`bed_count` on the booking is the total.** It equals the sum of the
request rows' `bed_count`, and the two are written together and never
changed. It exists so the admin list can filter and group by booking
size without an aggregate, and so the pricing line quantity (§3.12) and
the pricing snapshot's `beds_occupied` (§6.2) have a column to read.

**Why a table rather than a jsonb column.** The mix is atomic — it
arrives and leaves as one thing — which argues for a jsonb column. But
the rows carry a vocabulary (`Bed::KINDS`) and a per-kind quantity, and
admin reporting will want to ask "which bookings asked for a double?".
A table gives that as a plain indexed join, and gives the database the
constraints the project relies on elsewhere: the unique index on
`(booking_id, bed_kind)` and a check on `bed_count > 0` (§3.9a). A jsonb
column would leave both to Ruby.

**This is not the same shape as `BedAssignment`.** `BedAssignment` rows
record a *fact about the world* — this bed is occupied on this night —
and its unique index on `(bed_id, night_date)` is the structural
double-booking guarantee (§3.10). `BookingBedRequest` rows record a
*wish*, and their unique index prevents a malformed request. The
asymmetry is deliberate: one is the authority, the other is a record of
an intention (§11.21).

### 3.10 BedAssignment

**The occupancy record.** Which bed is taken by which booking on which
night. This is the single source of truth for availability.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `booking_id` | FK → Booking | |
| `bed_id` | FK → Bed | |
| `night_date` | date | |

**Composite unique index on `(bed_id, night_date)`.** This constraint is
what makes double-booking structurally impossible: two bookings cannot
hold the same bed on the same night, so a second request finds the
conflict rather than racing past a check-then-write.

Indexes on `(booking_id)` and `(bed_id, night_date)`.

#### One row per bed per night

A booking that occupies 2 beds for 7 nights writes 14 rows. This is
deliberately the finest granularity:

- the availability check becomes a single indexed lookup — "is bed X
  taken on date D?" — with no range logic;
- the uniqueness constraint is expressible directly;
- partial availability within a range (a bed free Mon–Wed but taken
  Thu–Sun) is representable and queryable.

The cost is row count. At the club's scale (a few lodges, dozens of
beds each, dozens of bookings per week) this is negligible.

The alternative — one row per bed with a date range, plus a Postgres
`EXCLUDE USING gist (bed_id WITH =, daterange(...) WITH &&)` constraint —
is fewer rows and arguably more elegant, but requires the `btree_gist`
extension and makes ad-hoc availability queries harder. It is a
reasonable future optimisation; it is not the v1 choice.

#### Assignment is frozen at booking time

The rows written for a booking are **never reassigned**. If a bed is
later deactivated, or a new bed is added to a lodge, existing bookings
are unaffected: they still hold the beds they were given, and
`Booking.lodge_id` / `bed_count` still report what they reported at
booking time.

This is what makes the lodge rollup (§4.6) stable over time, and it is
why "is this lodge fully booked" is computed against the beds
**assigned**, compared with the beds **active at the time of
inquiry** — with the frozen snapshot in `pricing_snapshot` recording the
basis that was actually charged.

**The assignment is a planning record, not a physical guarantee.** It
records what the system allocated at booking time so that availability
can be computed and so that the club has a plan for who is expected
where. It does not bind the club to a particular bed. Guests are
allocated to beds and rooms on arrival by whoever checks them in
(§3.4), and the physical arrangement may differ from the plan without
invalidating the booking or its pricing.

#### The `pending` hold

A booking that reaches `pending_payment` or `pending_admin_approval`
writes its `BedAssignment` rows immediately. Those rows hold the beds
for the duration of the pending window, exactly as the old
`RoomAvailability.status = pending` did — but now the hold is the same
kind of row as a confirmed booking, so there is no second state to
keep in sync.

The rows are **deleted** on cancellation or abandonment, releasing the
beds. A confirmed booking's rows are simply retained; the booking's
`status` distinguishes a hold from a commitment.

`Booking.pending_expires_at` records when the hold lapses. See §4.4.

### 3.11 BookingCancellation

A separate record capturing the cancellation event. Not just a status on
the booking.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `booking_id` | FK → Booking (unique) | one cancellation record per booking, ever (see reversal note below) |
| `reason` | enum | `guest_requested` \| `member_no_longer_traveling` \| `admin_cancelled` \| `payment_failed` \| `double_booking` \| `other` |
| `explanation` | text, nullable | required when `reason = other` |
| `cancelled_by_kind` | enum | `admin` \| `self_service` |
| `cancelled_by_admin_id` | FK → AdminUser, nullable | set when `cancelled_by_kind = admin` |
| `policy_snapshot` | jsonb | which rule applied; see §6.3 |
| `actual_refund_pct` | decimal | what was actually refunded (may differ from rule) |
| `actual_refund_amount` | decimal | computed: `Booking.total × actual_refund_pct` |
| `refund_payment_id` | FK → Payment, nullable | the original refund; subsequent corrections are separate `Payment` rows |
| `cancelled_at` | datetime | |

A cancellation always creates this row. The one path into the `cancelled`
state without a cancellation record is an admin **decline** of a
pending whole-lodge approval (§4.7); that is an approval outcome, not a
cancellation.

#### Reversal semantics

The `booking_id` unique constraint means exactly one `BookingCancellation`
row exists per booking, permanently. Cancellation reversal (admin
restores a booking cancelled in error) does **not** create a second row:

- The original record is preserved untouched for audit.
- A `BookingEvent` of type `cancellation_reversed` records who reversed
  it and why.
- If the booking is cancelled again later, the original
  `actual_refund_pct` is corrected via a `BookingEvent` of type
  `refund_corrected`, and a fresh refund `Payment` is issued. The
  `BookingCancellation` row itself is not updated.

This preserves the one-cancellation-per-booking invariant while allowing
the real-world sequence of cancel → reverse → cancel again. See §4.7 for
the full lifecycle.

> **Implementation note:** the reversal and refund-correction path is
> designed but not built in the cancellation slice. Until it is,
> `BookingCanceller` refuses a booking that already carries its original
> cancellation row, including a reversed booking (decision D13 in
> `07-cancellation-services-plan.md`).

### 3.12 LineItem

Itemised bill line.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `booking_id` | FK → Booking | |
| `description` | string | "Sat night × Bed", "Whole lodge × 2 nights", "Member discount 30%" |
| `quantity` | decimal | nights or beds — depends on the line's `kind` |
| `unit_price` | decimal | effective price after tier discount |
| `base_price` | decimal, nullable | pre-discount price (null for non-accommodation items) |
| `discount_amount` | decimal, nullable | per-line discount |
| `amount` | decimal (signed) | positive for charges, negative for discounts |
| `kind` | enum | `bed_charge` \| `lodge_charge` \| `discount` \| `fee` \| `extra` \| `refund` |
| `display_order` | int | for presentation |

Sum of `amount` should equal `Booking.total` (with `discount` lines
contributing negatively).

The accommodation lines reflect the booking's **price basis** (§3.9):

| Basis | Line shape |
|---|---|
| `bed` | one line per bed per night, or one line per night with `quantity = bed_count` |
| `lodge` | one line per night with `quantity = 1` at the lodge rate |

The line description is generated from the snapshot, not from the live
bed records, so it reads the same on an old booking as it did on the
day it was made.

### 3.13 BookingEvent

Append-only audit record. **Never updated, never deleted.**

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `booking_id` | FK → Booking | |
| `event_type` | enum | see §5 |
| `actor_kind` | enum | `admin` \| `member` \| `guest` \| `system` |
| `actor_identifier` | string | admin user id, or `shared_member_credential`, or guest email |
| `diff_snapshot` | jsonb | what changed (old/new per field) |
| `notes` | text | admin notes |
| `created_at` | datetime | immutable |

### 3.14 MemberDiscount

Discount tier rules. Configurable by admin; seeded with system defaults.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `code` | string | `"RM30"`, `"RM40"`, ..., `"RM100"`; or `"non_member"` |
| `display_name` | string | short label, e.g. "0 days work party", "Member — Senior tier" |
| `description` | text | plain-language explanation shown to bookers on the booking form and receipts, e.g. "You've done 6 working bee days this year, so you qualify for a 30% discount." **Authored and edited by admins**; free text, no templating. |
| `min_credits` | int (inclusive) | |
| `max_credits` | int, nullable (exclusive) | null = no upper bound |
| `percentage` | decimal | 0–100 |
| `lodge_id` | FK, nullable | if set, only applies at this lodge |
| `accommodation_type_id` | FK, nullable | if set, only for this type |
| `valid_from` | date | |
| `valid_to` | date, nullable | |
| `is_default` | bool | system default; admin-editable but flagged |
| `priority` | int | display order |
| `active` | bool | |
| `notes` | text, nullable | |

Lookup (most specific match wins). The specificity expression must be
written out in the `ORDER BY` — it cannot reference an aliased column:

```sql
WHERE active = true
  AND (lodge_id IS NULL OR lodge_id = :lodge_id)
  AND (accommodation_type_id IS NULL OR accommodation_type_id = :type_id)
  AND min_credits <= :claimed_credits
  AND (max_credits IS NULL OR max_credits > :claimed_credits)
  AND valid_from <= :booking_date
  AND (valid_to IS NULL OR valid_to >= :booking_date)
ORDER BY
  (CASE WHEN lodge_id IS NOT NULL THEN 1 ELSE 0 END) +
  (CASE WHEN accommodation_type_id IS NOT NULL THEN 1 ELSE 0 END) DESC,
  min_credits DESC
LIMIT 1
```

**The lookup must be scoped to the booking type.** A guest booking is
not in a member tier and must not receive a member discount. The
resolver therefore applies the `MemberDiscount` lookup only when
`Booking.is_member_booking` is true; a guest's claimed credits are
ignored entirely, whatever the member entered on the form.

#### 3.14a BookingCreditClaim

One group of beds claiming one credit tier. A booking for a family can
carry several claims, so each member's work-party days discount their own
beds without splitting the booking.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `booking_id` | FK → Booking | |
| `credits` | int | the tier's `min_credits`, resolved from the code the member chose |
| `bed_count` | int | beds covered by this claim; sums to `Booking.bed_count` on a bed booking |

The form collects one code per bed and aggregates equal codes into one
claim, because pricing only needs a count per tier. A booking with no
claims prices as `non_member`.

Per night, the base splits across claims by their bed share and each
share takes its own tier's percentage. A `PricingOverride` restricted by
`applies_to_member_tiers` applies only when **every** claim is in its
filter and none is `non_member`; a special aimed at one tier must not
discount a sibling's bed.

#### Default seed data

Based on the pricing table provided. Seeded on first deploy; **every
field including `description` stays fully admin-editable** — the club is
expected to reword these to match how it actually talks about working
bee days.

| Code | Display name | Credits range | Discount % | Sample `description` |
|---|---|---|---|---|
| `non_member` | Non-member | 0–0 | 0% | — |
| `RM30` | 0 days work party | 1–2 | 5% | "You're a member, so you get 5% off." |
| `RM40` | 2 days work party | 2–4 | 10% | "You've done 2 working bee days this year — that's 10% off." |
| `RM50` | 4 days work party | 4–6 | 20% | "You've done 4 working bee days this year — that's 20% off." |
| `RM60` | 6 days work party | 6–8 | 30% | "You've done 6 working bee days this year — that's 30% off." |
| `RM70` | 8 days work party | 8–10 | 40% | "You've done 8 working bee days this year — that's 40% off." |
| `RM80` | 10+ days work party | 10+ | 50% | "Thanks for all your help — 10+ working bee days earns you 50% off." |

**The credit ranges must not overlap.** `min_credits` is inclusive and
`max_credits` is exclusive, so a tier covers `[min_credits,
max_credits)`. `non_member` covers `[0, 0)` — that is, *no* claimed
credits — and `RM30` therefore starts at **1**, not 0.

If `RM30` also started at 0, a member claiming zero credits would match
both `non_member` (0%) and `RM30` (5%), and the tie-break
(`min_credits DESC`) would not separate them: both have `min_credits = 0`,
so the result would depend on which row the database returned first.

`non_member` is the tier for **guest** bookings, and is applied by the
resolver directly rather than by this lookup (see §3.14's scoping note
above). It is retained in the table so that admin-facing reporting can
show what a non-member pays.

Admins can edit, add, disable, or remove tiers. Tier `id` is what
`Booking.discount_snapshot.rule_id` references, so renames of `code`,
`display_name`, or `description` are safe (the snapshot captures the
values at the time of booking).

### 3.15 CancellationPolicyRule

Configurable cancellation policy rules (Approach 3 — rules engine with
admin override). **In scope for v1.**

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `name` | string | admin-facing label, e.g. "Full refund (14+ days out)" |
| `description` | text | plain-language explanation shown to bookers at cancellation time, e.g. "Cancel more than 14 days before arrival and you get your money back in full." **Authored and edited by admins** alongside `name` and `refund_percentage`; free text, no templating. |
| `days_before_check_in_min` | int | inclusive lower bound on cancellation timing |
| `days_before_check_in_max` | int, nullable | exclusive upper bound; null = no upper limit |
| `refund_percentage` | decimal | 0–100; what % of `Booking.total` is refunded |
| `priority` | int | tie-breaker when multiple rules match |
| `is_default` | bool | system default; admin-editable but flagged |
| `lodge_id` | FK → Lodge, nullable | if set, overrides default for this lodge only |
| `accommodation_type_id` | FK, nullable | if set, only for this accommodation type |
| `valid_from` | date | |
| `valid_to` | date, nullable | |
| `active` | bool | |
| `notes` | text, nullable | |

#### Lookup at cancellation time

```
SELECT refund_percentage, id, name
FROM cancellation_policy_rules
WHERE active = true
  AND (lodge_id IS NULL OR lodge_id = :booking_lodge_id)
  AND (accommodation_type_id IS NULL OR accommodation_type_id = :booking_accom_type_id)
  AND days_before_check_in_min <= :days_until_check_in
  AND (days_before_check_in_max IS NULL OR days_before_check_in_max > :days_until_check_in)
  AND valid_from <= :cancellation_date
  AND (valid_to IS NULL OR valid_to >= :cancellation_date)
ORDER BY
  (CASE WHEN lodge_id IS NOT NULL THEN 2 ELSE 0 END) +
  (CASE WHEN accommodation_type_id IS NOT NULL THEN 1 ELSE 0 END) DESC,
  days_before_check_in_min DESC,
  priority ASC
LIMIT 1
```

If no rule matches, **no refund is applied** by default (admin must
explicitly override). The snapshot records `matched_via: "none"`, a
synthetic explanation, and a zero refund; the audit trail records "no
rule matched; refund set to 0."

For a booking that never reached `confirmed`, no payment was taken, so
the policy is not evaluated for money. The snapshot records
`matched_via: "not_applicable"`, a synthetic explanation, and a zero
refund, and no refund `Payment` is written.

#### Default seed data

Seeded on first deploy so the policy is usable before an admin has written
anything. **All fields including `description` remain fully admin-editable;
the seed is a starting point, not a system constant.**

| `name` | `description` | `days_min` | `days_max` | `refund_pct` |
|---|---|---|---|---|
| Full refund (14+ days out) | "Cancel more than 14 days before arrival and you get your money back in full." | 14 | null | 100 |
| Half refund (7–13 days out) | "Cancel between 7 and 13 days before arrival and half your booking comes back to you." | 7 | 14 | 50 |
| No refund (<7 days out) | "Cancellations less than 7 days before arrival are not refunded, as we may have turned away another guest." | 0 | 7 | 0 |

Admins can edit, add, disable, or remove rules. "Deleted" rules have
`active = false` (preserved for audit). Renames are allowed; the rule's
`id` is what `BookingCancellation.policy_snapshot` references.

#### Admin override per cancellation

An admin can override the matched rule when creating a
`BookingCancellation`. Self-service has no override. The override is
recorded alongside the matched rule, and a reason is required when the
actual percentage differs from the computed one:

```
BookingCancellation.policy_snapshot = {
  applied_rule_id: <uuid>,
  applied_rule_name: "Full refund (14+ days out)",
  matched_via: "default" | "per_lodge" | "per_type" |
              "per_lodge_and_type" | "none" | "not_applicable",
  computed_refund_pct: 100,            // from matched rule
  actual_refund_pct: 75,               // admin overrode
  override_reason: "admin note here"
}
```

Both the system's computation *and* the actual decision are preserved
in the snapshot for audit purposes.

#### Booker-facing transparency

**The refund outcome must be shown to the booker before they commit to
anything.** The moment a booker opens the cancellation flow — before
they pick a reason, before they confirm — they must be able to see what
will happen to their money.

On entry to the cancellation flow, the system computes the refund from
the booking as it stands (`days_until_check_in = Booking.start_date −
today`, matched against `CancellationPolicyRule` per §3.15) and displays:

1. **The exact amount** that will be refunded, in currency — or an
   explicit statement that nothing will be refunded.
2. **When it happens** — immediate, or subject to admin approval.
3. **Why** — the matched rule's `description` quoted verbatim, plus the
   days-until-arrival figure that selected that rule.

This preview is informational and non-binding at this point. The
authoritative refund is recomputed at confirmation, since the booker may
pick a different reason in step 2 of §4.7 — and the confirmed amount
must match what was shown, or the flow must re-display the preview
before committing.

`CancellationPolicyRule.name` is an admin label and is **not**
appropriate for booker-facing copy; `description` exists specifically
for this. The snapshot stores the `description` as it read at
cancellation time so the record remains accurate if the rule is later
reworded.

Example booker-facing output:

> **You will be refunded NZD 70.00**
> Your booking starts in 9 days. Our cancellation policy for bookings
> cancelled 7–13 days before arrival is a 50% refund.
> Refunds are processed immediately; the amount will appear back on your
> original payment method within 5–10 business days.

### 3.16 AdminUser

Admin/staff account.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `email` | string (unique) | |
| `name` | string | |
| `password_digest` | string | bcrypt digest |
| `role` | enum | `super_admin` only in v1; field reserved for future role distinctions |
| `active` | bool | |
| `last_login_at` | datetime | |
| `created_at`, `updated_at` | datetime | |

### 3.17 Payment

Payment record. Stub processor in v1; Stripe later.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `booking_id` | FK → Booking | |
| `external_id` | string, nullable | Stripe payment intent id, once integrated |
| `amount` | decimal | positive for charges, negative for refunds |
| `currency` | string | |
| `status` | enum | `pending` \| `succeeded` \| `failed` \| `refunded` \| `partially_refunded` |
| `kind` | enum | `charge` \| `refund` \| `partial_refund` |
| `processor` | enum | `stub` \| `stripe` |
| `stub_reason` | string, nullable | when `processor = stub`, why |
| `raw_response` | jsonb | for debugging |
| `created_at`, `processed_at` | datetime | |

The Core never asks *how* a payment was processed; it only asks whether
`status = succeeded`. The processor field is metadata for debugging and
accounting.

#### The stub processor in v1

With no real payment provider, the stub must still move bookings
through the state machine, or the whole flow is untestable. The rule is:

**A stub payment succeeds on creation, unless the admin has marked the
booking as a test failure.** The `Payment` row is written with
`status = succeeded` and `processor = stub`, with `stub_reason`
recording why — "auto-approved (stub)" or "marked failed by admin".

This makes the v1 flow equivalent to a real one with a card that always
works, which is what the club's actual situation is: the club collects
payment by bank transfer and confirms it by hand. The admin confirms
payment in the admin UI, and that action creates the successful
`Payment` and transitions the booking to `confirmed`.

A stub payment can be marked `failed` by an admin, which moves the
booking to `abandoned` and releases its beds — this is how the club
models "the member never paid" and "we turned them away".

**Payment rows are created at confirmation, not at booking.** A booking
in `pending_payment` has no `Payment` row. This keeps the
`Payment` history a record of money actually moving, and means
`Booking.total` cannot be reconciled against a `Payment` that was never
attempted.

**`raw_response` is a PII-bearing field.** It is a jsonb blob
populated from the processor's response, and in a Stripe integration it
would contain webhook payloads — which can include customer details.
It is included in the PII inventory (§10.1) and inherits the same
retention and access rules as the booking's contact details. In v1 the
stub writes a minimal object (`{"stub": true, "reason": ...}`) and
nothing else.

---

## 4. Booking state machine

### 4.1 Bed-level booking (self-serve)

```
                    payment_failed (auto)
                          ↓
draft → pending_payment ────────────────→ abandoned (timeout, ~24h)
              │      │
              │      └──────────────────→ cancelled (self or admin)
              ↓ succeeded
          confirmed ─────→ completed (auto after end_date)
              │
              └─────────────────────────→ cancelled (self or admin)
```

States:
- `draft` — form being filled, not yet submitted
- `pending_payment` — submitted, awaiting payment success; beds held
- `confirmed` — payment succeeded, beds held for the stay
- `completed` — `end_date` has passed
- `cancelled` — booking cancelled (with `BookingCancellation` record)
- `abandoned` — left in `pending_payment` too long, auto-finalised

### 4.2 Whole-lodge bookings (admin approval)

```
                              admin_declined
                                    ↓
draft → pending_admin_approval ──────→ cancelled
   │             ↓
   │         approved (by admin)
   │             ↓
   │         pending_payment → succeeded → confirmed → completed
   │                                  ↘ cancelled
```

`admin_declined` is the approval outcome and does not create a
`BookingCancellation`. The booker or an admin may separately **cancel** a
pending approval; that path does create one (with a zero refund).

### 4.3 Common transitions

- `confirmed → cancelled` (always allowed; cancellation record required)
- `pending_payment → cancelled` and `pending_admin_approval → cancelled`
  (cancellation record required; no refund because no payment was taken)
- `draft → cancelled` is **not** permitted. A draft is discarded
  (`DraftDiscarder`), not cancelled; it is pre-booking form state, not a
  business record.

An admin **decline** (`pending_admin_approval → cancelled`) is an
approval outcome, not a cancellation. It records `admin_declined`,
releases the beds, and does not create a `BookingCancellation`.

All transitions write to `BookingEvent` with the relevant `event_type`.

### 4.4 The pending hold

A booking's beds are held from the moment it leaves `draft`:

| Transition | Effect on `BedAssignment` |
|---|---|
| `draft → pending_payment` | rows written — beds held |
| `draft → pending_admin_approval` | rows written — beds held |
| any → `cancelled` | rows deleted — beds released |
| `pending_payment → abandoned` | rows deleted — beds released |
| `pending_payment → confirmed` | rows retained |
| `pending_admin_approval → cancelled` (declined) | rows deleted — beds released |

Because the hold is the same row type as a confirmed booking, there is
no separate "pending" state to keep in sync — the old
`RoomAvailability.status = pending` problem disappears.

**Whole-room bookings are gone** (§3.4), so `pending_admin_approval` is
reachable only from a whole-lodge target.

**The hold window.** `Booking.pending_expires_at` records when the hold
lapses. `AbandonPendingPaymentJob` runs every minute and transitions any
booking in `pending_payment` past `pending_expires_at` to `abandoned`,
deleting its `BedAssignment` rows.

A self-service bed booking holds for **15 minutes from entering
`pending_payment`**, not from last activity. The member is already on
the payment screen when the window starts, so a short window stops an
abandoned checkout from blocking the beds. An admin-approved whole-lodge
request gets **24 hours**, because the member may not be online when the
admin approves it.

The `pending_admin_approval` hold has **no expiry** — a whole-lodge
request awaiting a committee decision may wait indefinitely, and
auto-expiring it would silently discard a request an admin has not
seen. The admin queue surfaces these bookings; staleness is managed by
the committee, not by a timer.

**A held lodge is a held lodge.** A pending whole-lodge request holds
every bed in the lodge for the window. That is correct — the request is
for the whole lodge — but it means a stalled request can block other
bookings for a day. The admin approval queue is where this is visible.

### 4.5 Target resolution and price basis

How a member's selection becomes a set of beds and a price.

#### From the form to a request

The booking form offers a set of **options**, each of which is a
concrete request with a price. The options offered are governed by
`Policy` (§3.6a):

```
Lodge X (24 beds)
  ○ 1 double bed              $70/night
  ○ 2 bunks                   $140/night
  ○ 1 double + 2 bunks        $210/night
  ○ Whole lodge               $600/night    ← only if allows_whole_target
```

The guest chooses **which kinds of beds they need and how many of each**.
The form knows which kinds the lodge has and which are free for the
chosen dates, so it offers only what is actually available — but what the
guest submits is a **request**, not a booking of specific beds.

The form produces four values, and they are exactly what the booking
records (§11.19, §3.9a): the **lodge** (`lodge_id`), the **kind of
booking** (`booking_kind`), the **mix** (the `BookingBedRequest` rows)
and the **total** (`bed_count`).

A `bed`-kind request is **not** a set of pre-chosen beds. It says "one
double and two bunks, at this lodge, for these nights", and the system
allocates which beds of each kind those are (§4.6).

The guest is not told which beds, or which rooms those beds are in. The
allocation is a plan for the club, not a promise to the guest (§3.10).

#### Target resolution

Every request resolves to a set of beds:

| `booking_kind` | Resolves to |
|---|---|
| `bed` | the requested mix of kinds, fulfilled from `lodge_id`'s free beds (§4.6) |
| `lodge` | every active bed at `lodge_id` |

The resolution happens **at booking time** and the resulting beds are
frozen (§3.10). A lodge that gains a bed tomorrow does not retroactively
change today's booking.

#### Price basis

The price basis is the basis of the **selected request**, not a function
of what the selection happens to cover:

| Request | Price basis |
|---|---|
| "1 double", "2 bunks", "1 double + 2 bunks" | `bed` |
| "Whole lodge" | `lodge` |

**This is the answer to "what if a member books most of the beds at a
lodge?"** They are charged per bed, because that is the request they
made. The lodge rate applies only when the lodge itself is selected —
which is an admin-controlled decision (§3.6a), not an arithmetic
accident.

The basis is stored on the booking (§3.9) and drives the rate lookup
(§3.7) and override matching (§3.8). It is set explicitly by the
booking-creation path, not derived from `booking_kind` (§11.19).

#### Availability check

A request is bookable for a date range when:

1. the `Policy` for the lodge permits the requested kind (§3.6a);
2. **for every kind in the request**, enough beds of that kind are free
   for **every** night in the range — no `BedAssignment` row exists for
   that bed and date, and no `LodgeClosure` covers that bed on that date.

A whole-lodge request has no kinds to check: it resolves to every active
bed at the lodge, so it is bookable only when **every one of them** is
free for every night in the range. One held or closed bed refuses the
whole request.

The check is performed under a lock, and the assignment rows are
written in the same transaction. The unique constraint on
`(bed_id, night_date)` is the backstop if two requests somehow reach
the write concurrently.

#### The lock is taken on the lodge

Because the guest does not name a room, the room is not known until the
allocation has run — so the room cannot be the lock key. The lodge is
known from the start — it is `booking.lodge_id`, chosen in the form
(§3.9, §11.19) — and it is the scope of the decision: allocating three
beds at a lodge affects what is left for everyone else at that lodge.

```ruby
with_advisory_lock("lodge:#{lodge.id}") do
  # find candidate beds, allocate, write the assignment rows
end
```

One lock per lodge. A request for beds at a different lodge proceeds
concurrently; requests for the same lodge queue.

**The lock serialises; the check produces the error.** A second request
waits for the lock, then re-runs the availability check, and *that* check
fails — producing a domain error the caller can explain ("those beds were
just taken"), rather than a unique-constraint violation naming a database
index. The unique index remains the correctness guarantee; the lock is
what keeps the failure clean.

### 4.6 Bed allocation

A member asks for a **mix** of bed kinds and counts. The system chooses
which beds of each kind. Members do not pick individual beds.

#### The rule

For each entry in the request, take that many free beds **of that kind**.
Within a kind, take the smallest-capacity beds first, so the rule is
deterministic and explainable.

```
Lodge X: 4 × bunk (capacity 1), 1 × double (capacity 2)

Request: 1 double + 2 bunks
  → 1 double (capacity 2)
  → 2 bunks (capacity 2)
  → 3 beds, capacity 4

Request: 3 bunks
  → 3 bunks (capacity 3)
```

The member named the kinds, so the system does not second-guess them
across kinds. Preferring the smallest bed *within* a kind keeps the
larger beds of that kind free for parties that need the space, and
matters only where one kind has beds of differing capacity (possible,
because `Bed.capacity` is authoritative and overridable — §3.5).

#### Refusal, not substitution

If a kind in the request cannot be fulfilled — no double free, or only
one double free when two were asked for — the booking is **refused with
an explanation**. It does not silently substitute a bed of another kind,
and it does not quietly reduce the count.

This is the behaviour a member expects from a form that said "a double is
available": if the double was taken in the meantime, the answer is "no,
the double was just booked", not "here is a bunk instead" (§4.5, the
lock and the check).

#### No separate capacity validation

The booking is for beds. The member chooses the kinds and counts, and
the system fulfils exactly that or explains why it cannot. Capacity is a
property of each bed, not a separate party count to validate. There is
no `party_size` field and no "party too large" refusal.

#### A bed is booked whole

Two bookings never share a bed, and a booking never occupies part of a
bed. A double bed taken by one person is under-occupied, not
partially booked. This keeps occupancy in one unit — beds — and keeps
availability a single indexed lookup (§3.10).

#### Lodge rollups

With the beds assigned, the lodge state is derived:

```
lodge.beds_taken      = count of beds at the lodge assigned on that night
lodge.is_fully_booked = beds_taken == beds_active_at_lodge
```

**"Fully booked" is measured in beds, not people.** A lodge with four
bunks and one double bed is fully booked when all five beds are
occupied, even if only five of the six people it can hold are present.

The rollup compares beds *assigned* against beds *active at the time of
inquiry*. A bed deactivated after a booking was made still counts as
assigned to that booking (§3.10), so a lodge can show as fully booked
while containing a bed that is no longer offered. That is correct: the
bed is still occupied.

**A closed bed is not available.** Beds covered by a `LodgeClosure`
(§3.6) for that night are excluded from the available count — a bed that
is out for maintenance is not a bed the lodge can sell.

#### The `Policy` gate

`Policy` decides what is *offered*; availability decides what is *free*.
The booking form shows the intersection: an option that the policy
permits but which has no free beds for the requested dates is not
shown, or is shown as unavailable with the blocking dates.


### 4.7 Cancellation lifecycle

Cancellations are permitted from `pending_payment`,
`pending_admin_approval`, and `confirmed`, up to and including
`start_date`. The workflow is identical whether initiated by the booker
via their unique URL or by an admin in the admin UI; only
`BookingCancellation.cancelled_by_kind` differs.

A `draft` is **discarded**, not cancelled. It is pre-booking form state:
hard-deleted with one application-log line, no `BookingEvent`, no
`BookingCancellation`, no payment, and no email. The audit trail starts
at `requested`.

#### Steps

The refund preview (§3.15 "Booker-facing transparency") is computed and
displayed on entry to the flow, before step 1.

1. **Show the refund preview.** Amount, timing, and the matched rule's
   explanation. Displayed immediately on entering the flow.
2. **Select reason.** Required; `other` requires an explanation.
3. **Recompute and confirm.** Recompute the refund now that the reason is
   known. If the amount differs from the preview, re-display the updated
   preview and require a second confirmation — the booker must never be
   committed to a figure they weren't shown.
4. **Apply override if provided.** Admin may set `actual_refund_pct`
   to differ from `computed_refund_pct`. Self-service has no override.
5. **Create `BookingCancellation`.** `policy_snapshot` records the matched
   rule, computed percentage, and actual percentage.
6. **Release availability.** All `BedAssignment` rows for the booking
   are deleted, releasing every bed it held for every night in the
   range.
7. **Process refund.** When the rounded refund is positive, create a
   `Payment` with `kind = refund`, `status = succeeded`, and
   `amount = -(Booking.total × actual_refund_pct)` (refunds are negative,
   §3.17). A zero refund writes no `Payment`.
8. **Transition booking.** `Booking.status → cancelled`; append
   `BookingEvent` with `event_type = cancelled`.
9. **Notify.** Send the cancellation email to the booker.

Step 10 is optional and may happen at any later point: an admin may
correct the refund amount, which appends a second (correcting) `Payment`
and a `BookingEvent` of type `refund_corrected`. The original records are
never mutated.

#### Deadline

Cancellation is permitted **up to and including the check-in day**
(`start_date`). After `start_date` the stay has begun; early departure
is a different concept and is out of scope for v1.

#### When admin approval is required

Under the decided lifecycle (§4.7), a cancellation is always processed
immediately — there is no admin gate on the cancellation itself. So the
answer to "immediate or requires admin approval?" is always *immediate*.
Two cases still need careful wording in the preview, because the honest
answer is "you won't get money back" rather than an amount:

- **Bookings that never reached `confirmed`.** A booking still in
  `pending_payment` or `pending_admin_approval` has not been charged, so
  cancelling it produces no refund at all. The preview must say
  "no payment has been taken yet" rather than showing a refund amount.
- **Bookings with a 0% refund.** The policy matched but yields no money
  back. The preview must state this plainly, with the rule's
  `description` explaining why, rather than showing "NZD 0.00" with no
  context.

Anything else where an admin wants to intervene (a goodwill refund, a
disputed amount) is handled *after* the cancellation via the refund
correction path, not by gating the cancellation itself.

#### No partial or staged refunds in v1

A cancellation produces exactly one refund `Payment`, computed as
`Booking.total × actual_refund_pct`. Admin may correct the amount after
the fact by appending a second (correcting) refund `Payment` — the
original record is never mutated. This keeps the audit trail honest
without introducing a staged-refund state machine.

#### Reversal

If an admin cancels in error and restores the booking:

- The original `BookingCancellation` row **remains** (audit integrity).
- A `BookingEvent` of type `cancellation_reversed` is appended, recording
  which admin reversed it and why.
- The refund `Payment` is **not** automatically reversed; admin issues a
  second `Payment` of `kind = charge` to re-collect, or void it manually
  with the processor. Reversing a real Stripe refund is a manual
  out-of-band action in v1.
- `BedAssignment` rows are re-written if the dates are still in the
  future and the booking returns to `confirmed`. The same beds are
  re-assigned — the booking's bed set was frozen at booking time and
  does not change on reversal. If those beds are no longer available
  (someone else took them in the interim), the reversal is refused and
  the admin must either re-book on the member's behalf or cancel
  permanently.
- `Booking.status` returns to `confirmed` (or the pre-cancellation state
  if it was `pending_*`).

`BookingCancellation.booking_id` remains unique — one cancellation record
per booking, ever. Re-cancelling a reversed booking appends a **new**
`BookingEvent` but does **not** create a second `BookingCancellation`
row; instead the original row's `actual_refund_pct` is corrected via an
adjusting event, and a fresh refund `Payment` is issued. This preserves
the one-cancellation-per-booking invariant while allowing the real-world
sequence of cancel → reverse → cancel again.

#### Authorization note

The unique booking URL is the *only* credential for self-service
cancellation. Anyone holding the URL can cancel. This is a deliberate
trade-off accepted for v1: the token is 192 bits of entropy and not
guessable, but email forwarding would grant the recipient cancellation
ability. The club accepts this risk; if it becomes a problem, the fix is
a second factor (e.g. require the booker's email confirmation).

---

## 5. Booking event types

`BookingEvent.event_type` is an enum, seeded with:

```
requested, payment_succeeded, payment_failed,
admin_approved, admin_declined,
confirmed, cancelled, refund_processed,
cancellation_reversed, refund_corrected, link_resent,
contact_details_changed, dates_changed,
target_changed, price_basis_changed,
notes_updated, status_changed,
flat_rate_override_applied,
beds_released,
admin_login (admin-side), system_cleanup
```

`target_changed` and `price_basis_changed` cover an admin moving a
booking between targets — for example re-scoping a bed booking to a
whole-lodge booking, or moving it to a different lodge. Both are
business facts about the booking and are recorded in the diff (§10.2).

The `target_changed` diff records `booking_kind`, `lodge_id` and
`bed_count` — the fields that make up what was requested (§11.19). The
per-kind breakdown lives in the `BookingBedRequest` rows (§3.9a); a
change to the mix is recorded as a change to `bed_count` and to those
rows. Events written before the fields were renamed carry the older
`target_kind` and `target_id` keys instead; the trail is append-only and
is not rewritten (§11.20).

`beds_released` records the release of held beds when a booking is
cancelled or abandoned, so the audit trail shows when a bed became
available again without the audit needing to enumerate the beds
themselves.

Admins can filter the audit trail by event_type.

---

## 6. Snapshot structures (jsonb fields)

### 6.1 `Booking.discount_snapshot`

Version 2 (current), one row per work-party claim:

```json
{
  "computed_at": "2025-11-15T10:30:00Z",
  "claims": [
    {
      "credits": 6,
      "beds": 2,
      "tier_code": "RM60",
      "tier_display_name": "6 days work party",
      "tier_description": "You've done 6 working bee days this year, so you qualify for a 30% discount.",
      "percentage": 30,
      "rule_id": "uuid",
      "rule_was_default": true,
      "discount_amount": "60.00"
    }
  ]
}
```

Captures what discount was applied. `credits` records the honour-system
input, `rule_id` and `rule_was_default` flag whether a specific rule or a
system default was used, and `discount_amount` is the money that claim
saved across the stay.

`tier_description` is stored so the booker-facing explanation remains
accurate on old bookings even if the rule is later reworded or retired.

Version 1 recorded a single tier at the top level. It is still readable
through `Snapshots::DiscountSnapshotV1`; records keep the version they
were written with.

### 6.2 `Booking.pricing_snapshot`

Captures the full derivation: which `PricingTable` was used, which price
basis applied, which `MemberDiscount` tier applied, which
`PricingOverride`s matched, and the per-night line breakdown.

```json
{
  "computed_at": "2025-11-15T10:30:00Z",
  "target": {
    "kind": "bed",
    "id": "uuid",
    "label": "3 beds at Lodge X",
    "lodge_id": "uuid",
    "bed_ids": ["uuid", "uuid", "uuid"]
  },
  "price_basis": "bed",
  "beds_occupied": 3,
  "bed_capacities": [1, 1, 1],
  "accommodation_type": "self_catered",
  "flat_rate_override_applied": false,
  "base_pricing": {
    "table_id": "uuid",
    "table_name": "Lodge X — Summer 2025",
    "scope_kind": "lodge",
    "matched_cell": "bed.saturday",
    "policy_id": "uuid",
    "policy_pricing_table_id": null
  },
  "member_discount": {
    "effective_percentage": 30.0,
    "claims": [
      {
        "credits": 6,
        "beds": 3,
        "tier_code": "RM60",
        "tier_display_name": "6 days work party",
        "tier_description": "You've done 6 working bee days this year, so you qualify for a 30% discount.",
        "percentage": 30,
        "rule_id": "uuid",
        "rule_was_default": true,
        "discount_amount": "135.00"
      }
    ]
  },
  "overrides_applied": [
    {
      "override_id": "uuid",
      "name": "Labour Weekend 2025 — 50% off",
      "description": "50% off all stays at Lodge X over Labour Weekend.",
      "effect_type": "percentage_off",
      "effect_value": 50,
      "computed_discount": "28.00"
    }
  ],
  "nights": [
    {
      "date": "2025-11-15",
      "night_type": "saturday",
      "beds": 3,
      "base_price": "240.00",
      "base_price_basis": "bed_rate",
      "member_discount_pct": 30,
      "member_discount_amount": "72.00",
      "override_discount_amount": "28.00",
      "final_price": "140.00"
    },
    {
      "date": "2025-11-16",
      "night_type": "weekday",
      "beds": 3,
      "base_price": "210.00",
      "base_price_basis": "bed_rate",
      "member_discount_pct": 30,
      "member_discount_amount": "63.00",
      "override_discount_amount": "0.00",
      "final_price": "147.00"
    }
  ],
  "subtotal": "450.00",
  "member_discount_total": "135.00",
  "override_discount_total": "28.00",
  "total": "287.00",
  "currency": "NZD",
  "flat_rate_override_amount": null
}
```

**The additions that matter, and why:**

| Field | Why it is here |
|---|---|
| `target` | What was actually selected. Answers "what did the member book?" without re-deriving it from the beds. |
| `price_basis` | The basis the rate lookup used. **The single most important field** — without it, the base price is unexplainable six months later. |
| `beds_occupied` | How many beds the booking took. |
| `bed_capacities` | The capacity of each allocated bed, in allocation order. Keeps the sleeping capacity of the frozen record even though the booking no longer carries a party count. |
| `base_price_basis` | Per night: whether the rate came from a `bed` rate or a `lodge` rate. Distinguishes "240.00 because 3 beds × 80" from "240.00 because the lodge rate is 240". |
| `base_pricing.policy_id` | Which `Policy` was in force, and whether it pinned a pricing table. |
| `base_pricing.policy_pricing_table_id` | Non-null when the policy overrode the scope-based lookup — makes an unusual price traceable. |

**Amounts are strings**, not JSON numbers. This is intentional and must
be preserved exactly — it avoids float rounding ambiguity in a permanent
record.

**`base_price_basis` values:**

| Value | Meaning |
|---|---|
| `bed_rate` | `beds × cells.bed[night_type]` |
| `lodge_rate` | `cells.lodge[night_type]` for the whole lodge |
| `flat_rate` | an admin flat-rate override replaced the calculation |

The `room_rate` and `closure_override` values are gone with rooms
(§3.4) and with the closure price field (§3.6). `bed_by_type_rate` will
be added if per-kind pricing is implemented (§11.17 #3).

#### Worked example — a bed booking

A lodge with four bunks (capacity 1) and one double bed (capacity 2),
bed rate 70.00 and lodge rate 600.00:

| Target selected | Base price per night | Basis |
|---|---|---|
| 2 beds | 70.00 × 2 = **140.00** | `bed_rate` |
| 4 beds | 70.00 × 4 = **280.00** | `bed_rate` |
| Whole lodge — 5 beds | **600.00** | `lodge_rate` |

Booking 4 beds costs less than booking the whole lodge, and the
snapshot records which basis applied, so the difference is always
explainable. There is no cliff: the room rate that made one possible is
gone (§3.4, §11.14).

### 6.3 `BookingCancellation.policy_snapshot`

```json
{
  "applied_rule_id": "uuid-or-null",
  "applied_rule_name": "Half refund (7–13 days out)",
  "applied_rule_description": "Cancel between 7 and 13 days before arrival and half your booking comes back to you.",
  "matched_via": "default",
  "days_until_check_in": 9,
  "computed_refund_pct": 50,
  "refund_amount": "35.00",
  "actual_refund_pct": 50,
  "override_reason": null
}
```

`applied_rule_id`, `computed_refund_pct`, and `days_until_check_in`
reflect the rule matched by the cancellation engine (see §3.15);
`actual_refund_pct` records the admin's decision (which may differ from
the matched rule).

`applied_rule_description` and `days_until_check_in` are stored so the
cancellation record remains self-explanatory for audit and dispute
resolution, and so the booker-facing explanation shown at cancellation
time is reproducible later even if the rule is reworded or retired.

`refund_amount` is the currency amount the booker was told they would
receive (`Booking.total × actual_refund_pct`) — captured explicitly so a
dispute about "what were we promised?" has a direct answer.

`matched_via` is one of `default`, `per_lodge`, `per_type`,
`per_lodge_and_type`, `none`, or `not_applicable`. `none` means no rule
matched (the refund is zero unless an admin overrides). `not_applicable`
means the booking never reached `confirmed`, so no payment was taken and
the policy was not evaluated. Both use `applied_rule_id: null` and a
synthetic `applied_rule_name` / `applied_rule_description`.

---

## 7. Authentication and identity

### 7.0 Identity model: email as the owner identifier

There are no user accounts for members or guests. The consequence is that
**email is the only data point that identifies who a booking belongs to.**

Every booking — member or guest — therefore requires an email address.
It is not optional for members "because they're known"; the system has no
way to know who they are without it.

Email plays three distinct roles:

1. **Orchestration channel.** Every email in §8 is delivered to
   `Booking.contact_email`. Email is how the booking is confirmed,
   approved, paid for, cancelled, and refunded. If the address is
   wrong, the booking is effectively invisible to the booker.
2. **De facto owner identifier.** Because there are no accounts,
   `contact_email` is what identifies the owner. It is the basis for
   "which bookings belong to this person" lookups (§7.4) and for
   deduplication.
3. **Audit attribution.** `BookingEvent.actor_identifier` uses
   `contact_email` for guest-initiated events (see §1).

**Normalisation is required.** `contact_email` is stored trimmed and
lowercased, and all lookups and comparisons use the normalised form.
Without this, `Alice@example.com` and `alice@example.com` would be
treated as different owners and a person's bookings would appear to
belong to two different people.

**The implication to accept:** a person can have multiple bookings under
the same email, and can also be reached at that email by anyone else.
Email is a disambiguator for humans and admins, not a security
boundary. The security boundary for managing an existing booking is the
unique token link (§7.3), not the email address.

**Shared inboxes are not an edge case to be resolved.** If two people
share access to an address, they are indistinguishable for this
system's purposes, and the system does not attempt to separate them.
All bookings under that address are treated as belonging to one
principal. Making `contact_email` unique would only enforce that
fiction more strictly while breaking the legitimate case of one person
holding several bookings.

**Future member integration.** When the external member database is
integrated (§11.1), it will supply a verified email. That becomes the
authoritative owner identifier, and the honour-system
`member_work_party_credits` is replaced by a verified lookup. The
`contact_email` field remains the operational contact, but may
diverge from the member record.

### 7.1 Member access (booking flow)

- **One shared credential** for the whole club, stored in environment
  config (e.g. `MEMBER_BOOKING_CREDENTIAL`).
- Members enter it on the landing page to access "Book as member."
- No per-member accounts.
- The credential's existence grants access to the member-flow code path;
  the member's claimed credits are entered on the booking form.

### 7.2 Admin access

- Individual `AdminUser` accounts with hashed passwords.
- Authenticated via standard session.
- v1 has only the `super_admin` role; finer roles deferred.

### 7.3 Booking access (post-booking)

- Confirmation URL `/bookings/{token}` — hashed token stored, raw token
  emailed.
- Same URL grants view + cancel access.
- No account needed.
- **One active link at a time.** Re-sending rotates the token, which
  invalidates the previous link immediately. The re-send email states
  that the new link replaces any earlier one. See §3.9 "Token rotation"
  and §11.4 for the reasoning.
- **The token is a bearer credential** and appears in the URL path. See
  §11.7 for the exposure paths (logs, `Referer`, error tracking) and
  the mitigations applied.

**Token placement — decided.** The token appears in the URL **path** for
the view route, and in the **request body** for the cancellation POST:

```
GET  /bookings/{token}      token in path
POST /bookings/cancel       token in request body
```

The token is *not* placed in a query string, and the cancel route does
*not* use a path sub-segment (`/bookings/{token}/cancel`). Both were
considered and rejected; the reasoning is in `03-stack.md` §6.2 and
§6.5, and the redaction consequences are in `02-operations.md` §3.3.

The reasons, briefly:

- A query-string token would appear in nginx's `$request_uri`, which
  `02-operations.md` §3.3 explicitly forbids logging — it would force
  abandoning `$uri` and weaken the access log, in exchange for Rails'
  built-in `filter_parameters` support. That built-in support covers
  only the Rails log; it does not cover nginx, third-party components,
  or the `Referer` header.
- A path sub-segment (`/bookings/{token}/cancel`) would not be matched
  by the existing anchored redaction rule, and would therefore be logged
  with the token in full. Using the body avoids adding a second
  redaction rule and keeps the token out of the URL for that route.

The consequence to accept: **the path token requires an explicit
path-level filter in the Rails log** (Rails 8's `filtered_path` filters
the query string, not the path). This is implemented in
`03-stack.md` §6.2.

### 7.4 Finding someone's bookings

Because `contact_email` is the owner identifier (§7.0), it is the basis
for retrieving the bookings belonging to a person.

**Admin lookup.** Admins can search bookings by email address. This is
the primary way the club answers "what booking did I make?" and "has
this person booked?" — it is why every booking requires an email,
including member bookings that carry no other identifying data.

**Self-service lookup is not offered in v1.** A booker who loses their
link asks an admin, who retrieves the booking by email and re-sends the
link (rotating the token per §3.9). Providing a public "enter your
email to see your bookings" flow would mean confirming identity by
email alone, which would let anyone who knows someone's address see
their booking and cancel it — the exact risk the unique token link
exists to avoid.

If member accounts are ever introduced, this changes: the member's
authenticated identity would own the bookings, and email becomes a
contact attribute rather than the key. Until then, admin-mediated
retrieval is the deliberate trade-off.

---

## 8. Email surface

| Trigger | Recipient | Subject | Content |
|---|---|---|---|
| Booking confirmed (bed-level) | Booker | "Booking confirmed — {lodge}" | details, view/cancel link |
| Booking link re-sent | Booker | "Your booking link" | same details as confirmation, plus a note that this link replaces any previous one for this booking |
| Booking requested (whole-lodge) | Booker | "Booking request submitted" | details, "we'll be in touch" |
| Booking approved by admin | Booker | "Booking approved — please pay" | details, payment link |
| Booking declined by admin | Booker | "Booking could not be approved" | reason, contact info |
| Booking cancelled by self | Booker | "Booking cancelled" | refund amount, the rule explanation, when the money lands |
| Booking cancelled by admin | Booker | "Your booking has been cancelled" | reason, refund amount, the rule explanation or override reason, when the money lands |
| Payment succeeded | Booker | "Payment received" | receipt |
| Refund processed | Booker | "Refund processed" | amount, ETA |
| New booking (whole-lodge) | All admins | "New booking request — {lodge}" | details, approve/decline link |

Template ownership: rendered server-side; transactional provider
(Resend or Postmark) for delivery.

**Every booker-facing email goes to `Booking.contact_email`** — including
for member bookings. There is no separate member email, because there
are no member records; the address given at booking time is the only
contact the system has. See §7.0.

#### Admin-initiated cancellations

When an admin cancels on a booker's behalf, the booker never saw the
refund preview from §4.7 — so the cancellation email is the *first* place
they learn the outcome. That email must therefore carry, in full: the
refund amount, whether it's immediate or being reviewed, the reason
given, and the rule explanation or the override reason. It should read
as a considered explanation rather than a bare notification.

---

## 9. Audit trail

The `BookingEvent` table is the source of truth for booking history.

Properties:
- **Append-only.** No update, no delete. Enforced at application and DB
  level (revoke `UPDATE`, `DELETE` privileges from the app user, or use a
  DB trigger to block).
- **Comprehensive for submitted bookings.** Every state change, every
  admin edit, and every cancellation. The trail starts at `requested`: a
  draft is pre-booking form state and is not audited. Draft discard is an
  application-log line, not a DB record.
- **Includes actor.** Every event names who acted — an admin user id,
  the literal `"shared_member_credential"` for member-bookings, or the
  booker's `contact_email` for guest-initiated actions.
- **Includes diff.** Field-level old/new values where applicable.

#### What the audit trail deliberately does not capture

- **IP addresses and user agents.** Not stored on `Booking` or
  `BookingEvent`. Attribution is by `actor_identifier`, which answers
  every question the club will actually ask ("who changed this?", "when
  did they do it?"). Request IPs and user agents belong in nginx access
  logs or an error tracker, where they are retained on a short cycle and
  are purpose-built for incident tracing — not in the booking record,
  where they would persist for years as personal information with no
  operational use.
- **A verified actor identity.** `actor_identifier` for guests is an
  email string, not an authenticated identity. Anyone holding the
  booking link can act as that email. The audit trail therefore proves
  *"an action was attributed to this email address"*, not *"this person
  did this"*. That is the correct bar for a small trusted club system
  where the booking link is the only credential (§7.3). It would not be
  sufficient for a system handling commercial-scale payments or
  adversarial disputes.

Retention: indefinite (or per NZ Privacy Act requirements; see §10).

---

## 10. Privacy and PII handling

The system must comply with NZ privacy law (Privacy Act 2020). Specific
implications:

- **Storage of personal data:** Booking contact details (name, email,
  phone) are personal information. Stored in NZ (or in a jurisdiction
  with comparable privacy law).
- **Right to access:** Admin can export all data about a person on
  request.
- **Right to deletion:** Subject to retention requirements. Booking
  records may need to be retained for financial audit purposes
  (likely 7 years for tax/financial records in NZ).
- **Audit trail:** BookingEvent records are themselves personal data
  (they record who did what when). Same rules apply.
- **Data minimisation:** The system deliberately does not collect data it
  has no use for. IP addresses and user agents are not stored (§9); no
  user accounts, device identifiers, or behavioural tracking exist. The
  PII surface is limited to what the booking actually requires: contact
  details, the free text a booker or admin chooses to write, and the
  audit trail of actions.

This does not change the model significantly but constrains hosting
choices (NZ data residency) and operational procedures (admin training,
access controls, retention policy).

**This section is not a complete privacy policy.** A privacy policy
disclosing the club as controller, the processors used (email provider,
payment provider, hosting), and the rights available to members and
guests is a separate document that must exist before launch.

### 10.1 PII inventory

Every field in the system that holds personal information, by category.
This is the reference to check against when reviewing any change that
adds a field.

#### Direct identifiers (the booking owner)

| Field | Table | Notes |
|---|---|---|
| `contact_name` | Booking | always required |
| `contact_email` | Booking | always required; normalised, indexed; owner identifier (§7.0) |
| `contact_phone` | Booking | required |
| `raw_response` | Payment | processor response blob; may contain customer details (§3.17) |

Plus data derived from or referencing them:

| Field | Table | Notes |
|---|---|---|
| `confirmation_token_hash` | Booking | pseudonymous; a dump yields hashes, not usable tokens (§11.7) |
| `actor_identifier` | BookingEvent | contains `contact_email` for guest-initiated actions — see the erasure constraint below |
| `diff_snapshot` | BookingEvent | **may contain old/new values of any changed field** — see the rule below |

**The erasure constraint on `actor_identifier`.** The diff rule (§10.2)
keeps PII out of `BookingEvent.diff_snapshot`, but `actor_identifier`
is a separate field that **does** hold the guest's email address for
guest-initiated actions. Because the audit trail is append-only, that
value cannot be removed without either rewriting history or deleting
rows.

This is in tension with §10.4's claim that erasure is achievable
"without breaking the append-only audit trail". Three options:

| Option | Effect |
|---|---|
| **(a) Pseudonymise** — store a per-booking salted hash of the email as the actor identifier, keeping the email only on the `Booking` row | Erasure works: the pseudonym is not personal information once the booking's email is gone. Costs: an admin can no longer read "who did this" without joining to the booking. |
| **(b) Accept and document** — guest-initiated events retain the email, and erasure removes the booking's contact details but not the audit trail's actor identifiers | Simplest. Requires an explicit legal basis (the audit trail is an administrative record, and §26 of the Privacy Act provides an exception for information the agency is required to retain). Must be stated in the privacy policy. |
| **(c) Revise §10.4** to say erasure is partial, and document which data survives and why | Honest, but weaker than the current claim. |

**This is unresolved and must be decided before the privacy policy is
written**, because the policy has to describe what happens to a
deletion request. Option (a) is the strongest privacy position; option
(b) is the most practical. Recorded as an open item in §11.18.

#### Admin / staff personal information

| Field | Table | Notes |
|---|---|---|
| `email`, `name` | AdminUser | |
| `password_digest` | AdminUser | bcrypt digest |
| `last_login_at` | AdminUser | |

Admin identity also appears throughout the audit trail via
`approved_by_admin_id`, `flat_rate_set_by_admin_id`,
`cancelled_by_admin_id`, `created_by_admin_id`, and
`BookingEvent.actor_identifier`. **Admin personal information is
therefore as widely retained as the bookings themselves.**

#### Club contact details

`Lodge.contact_name`, `contact_phone`, `contact_email` — the club's own
contact details for each lodge. Business information, though the named
contact may be an identifiable individual (e.g. a caretaker).

#### Free-text fields — unbounded and human-authored

These cannot be constrained by schema, and may contain sensitive
information the system has no way to anticipate or classify.

| Field | Table | Author | Risk |
|---|---|---|---|
| `special_notes` | Booking | **booker** | Highest — may describe children, health, dietary needs, or accessibility requirements |
| `explanation` | BookingCancellation | **booker** | May describe personal circumstances |
| `flat_rate_reason` | Booking | admin | Usually commercial, but may reference a person |
| `notes` | BookingEvent | admin | May contain judgements about a guest |
| `notes` | LodgeClosure | admin | Operational; rarely personal |
| `notes` | PricingTable, PricingOverride, MemberDiscount, CancellationPolicyRule | admin | Commercial |

**Treatment:** all free-text fields are personal information once they
contain information about an identifiable person, and inherit the same
access, retention, and breach-notification obligations as the contact
details. The system cannot prevent a booker from writing sensitive
details into `special_notes`; it can only avoid soliciting them, warn
against it, and treat the field as PII-bearing thereafter.

#### Inferential and behavioural data

Not directly identifying, but personal information once associated with
a contactable person, and collectively they form a profile.

| Field | Table | Reveals |
|---|---|---|
| `is_member_booking` | Booking | club membership |
| `member_work_party_credits` | Booking | participation in club labour |
| `member_tier_code` | discount_snapshot | status tier |
| `booking_kind`, `lodge_id`, `start_date`, `end_date` | Booking | travel patterns |
| `bed_count`, `beds_occupied`, `bed_capacities` | Booking, pricing_snapshot | size of the sleeping party in beds |
| `applied` override + `applies_to_member_tiers` | pricing_snapshot | that a booking was member-targeted |

#### Explicitly NOT stored

Recorded so that well-meaning additions do not erode this position.

- **No card data** — the payment processor handles it entirely (PCI scope
  reduction)
- **No IP addresses or user agents** (§11.6)
- **No dates of birth, no guest postal address** — the lodge address is
  the only address held
- **No children's details** — the booking records beds, not people
- **No user accounts** for members or guests (§7.0)
- **No device identifiers, no behavioural analytics, no tracking pixels**
- **No photographs of guests**

### 10.2 Rule for audit-trail diffs

`BookingEvent.diff_snapshot` records field-level old/new values and is
append-only. Without a rule, it becomes a shadow copy of PII with no
retention policy of its own — an admin editing `contact_email` would
permanently retain the old address in the audit trail, and an admin
editing `special_notes` would permanently retain the old free text.

**Rule:** a diff records only the fields whose change is the *reason for
the event*. Specifically:

- **Include** changes to `status`, `start_date`, `end_date`,
  `booking_kind`, `lodge_id`, `bed_count`, `price_basis`,
  `is_member_booking`, `member_work_party_credits`, pricing and discount
  totals, `flat_rate_override` — the business facts an event is about.
- **Exclude** `contact_name`, `contact_email`, `contact_phone`,
  `special_notes`, `confirmation_token_hash` — record *that* they
  changed and *when*, not their values.
- For excluded fields, record the field name and a one-way fingerprint
  if a change needs to be provable:

  ```
  {"field": "contact_email", "changed": true, "fingerprint": "sha256:ab12…"}
  ```

  The fingerprint proves a value changed without retaining the value.

**Consequence:** the audit trail does not become an independent copy of
the PII it audits. This is the mechanism that makes "erase this
person's data" tractable despite append-only storage — see §11 and the
retention policy below.

### 10.3 Retention

Retention periods differ by data class. Each class has a distinct
justification, so a single blanket period would either over-retain
personal data or under-retain financial records.

| Data class | Fields | Period | Justification |
|---|---|---|---|
| **Financial records** | `Payment` rows, `Booking.total`, `base_price`, `discount_amount` | 7 years | IRD tax record-keeping requirement |
| **Booking contact details** | `contact_name`, `contact_email`, `contact_phone` | *to be decided* | Needed for the booking's operational life, then no longer |
| **Audit trail** | `BookingEvent` | *to be decided* | Evidence of admin actions; should outlive the contact details |
| **Free text** | `special_notes`, `explanation`, admin `notes` | *to be decided* | Must not outlive the contact details it describes |
| **Lodge and rule configuration** | `Lodge`, `PricingTable`, `MemberDiscount`, `CancellationPolicyRule`, etc. | Indefinite | Not personal information |

The three undecided periods are an open item; see §11. The key
constraint is that **free text and contact details must not be retained
longer than the operational need**, and that the audit trail's retention
should be justified on its own terms (evidence of admin actions) rather
than inherited from the booking record.

### 10.4 Erasure

NZ's Privacy Act provides an exception to the right to erasure for
information the agency is required by law to retain (§26), which
covers the financial record class above.

For everything else, the system is designed so that erasure is
achievable **without breaking the append-only audit trail**, because of
the diff rule in §10.2:

- **Contact details** can be deleted from the `Booking` row.
- **Audit events** retain the fact that actions occurred and who acted,
  without retaining the values of the deleted fields (§10.2).
- **Free text** can be deleted or redacted.
- **Payment records** are retained per the financial retention class,
  but can be de-identified (the payment reference is not personal
  information once the name and email are gone).

What survives erasure is therefore an anonymous record of *that
something happened, by whom, when* — which is the point of the audit
trail and is defensible under the legal-obligation exception.

**This is a designed property, not an accident.** If the diff rule in
§10.2 is weakened, erasure stops being tractable and should be
revisited.

**One exception is unresolved: `BookingEvent.actor_identifier`.** For
guest-initiated actions it holds the guest's email address, and because
the audit trail is append-only it cannot be removed without rewriting
history. So the claim above holds for the *diff* data but not
automatically for the actor identifier. See §10.1 for the three
options and §11.18. The privacy policy cannot be written until this is
settled, because the policy must describe what actually happens to a
deletion request.

---

## 11. Decisions log

This section captures decisions deferred from v1, decisions resolved
during design, and open process/workflow questions that don't materially
change the data model.

### 11.1 External member integration (deferred)

Originally planned: a `MemberProvider` interface (compat layer) for an
external member database, with `Member` data living outside this system.

**Decision for v1:** Not built. Members self-declare work-party credits.
The `MemberProvider` interface becomes a v2 enhancement when real
integration with an external member DB is needed.

When added later, the integration point would be:
- Prefill the booking form with verified member data
- Verify work-party credit count (replacing self-declaration)
- Audit who is currently a member vs. lapsed

The booking's `discount_snapshot` already captures the
honour-system claim; if real verification is added, the snapshot gains a
`verified_by: "external_member_db"` field.

### 11.2 Cancellation policy (in scope)

**Decision for v1 (Approach 3):** Configurable rules with admin
override. `CancellationPolicyRule` table is fully implemented and
seeded with default rules. See §3.15 for the full model.

Key properties:
- Rules are data; admins can edit them via UI
- Per-lodge and per-accommodation-type overrides supported
- The most-specific applicable rule wins
- Admin can override per-cancellation; both the matched rule and the
  override are recorded in `BookingCancellation.policy_snapshot`
- If no rule matches, default is no refund (admin must explicitly set
  otherwise)

### 11.3 BedAssignment (now core — decision reversed)

**Previously deferred. Now load-bearing.** The earlier model treated
beds as interchangeable slots and did not record which bed a booking
held. That was workable only while "booking a room" was a *booking mode*
rather than a *derived state*.

The bed-centric model (§11.12) makes the assignment record
indispensable:

- Availability is tracked **per bed per night**. One indexed lookup
  answers "is this bed free?".
- The lodge rollup is computed from the assigned beds.
- A `bed` or `lodge` target resolves to a set of beds, and that set is
  what gets recorded.
- The unique constraint on `(bed_id, night_date)` makes double-booking
  structurally impossible, replacing the old `pending` availability
  state entirely.

The assignment rows are frozen at booking time and never reassigned
(§3.10), so bed composition changes — a bed deactivated, a bed added —
do not alter existing bookings.

### 11.4 Confirmation link: rotation, not multiple links (decided)

The booking link must be **re-sendable** — a member who lost the email
needs a way back in.

Two designs were considered:

- **Multiple concurrent links** (a `BookingLink` entity, one row per
  issued link). More machinery: deciding which link is canonical, what
  "revoke" means when several are live, whether companion links should
  be read-only.
- **Token rotation** (chosen). One token on `Booking`, stored hashed. A
  re-send generates a new token, overwrites the hash, and invalidates the
  old link.

Rotation was chosen because the link is a *handle to* a booking, not the
booking's identity. Every issued link resolves to the same booking, so
invalidating an old one loses no data and changes no state. It also gives
per-link revocation for free — "kill the link" is "rotate it" — without
tracking multiple tokens.

**Accepted trade-off:** a user holding an older email must use the newest
link. The re-send email says so explicitly.

`Booking.confirmation_token_rotated_at` records the last rotation so
support can answer "why does my old email not work?" without digging
through the event log. A `BookingEvent` of type `link_resent` records
who requested it.

**Not supported:** sharing a booking with someone else so both links stay
live. If the club needs this (e.g. a group booking where a flatmate also
needs access), it requires a separate entity and is a future addition.

See §3.9 "Token rotation" for the full mechanism.

### 11.5 Club-made bookings (deferred to v2)

A separate use case from the booking link in §3.9: the **club** creates
the booking on someone's behalf (e.g. a committee member books a bunk
for a member who rang them), then shares the link with that person so
they can see and manage it.

Not in v1. The mechanics are close to what already exists, but the
booker identity differs:

- The booking's `contact_name` / `contact_email` / `contact_phone` would
  be the **end guest's**, while the person who actually made the booking
  is an **admin**. The current model treats `Booking` as having a single
  booker identity, so this needs a way to distinguish "who booked it"
  from "who it's for".
- `created_by_admin_id` would record the admin; `is_member_booking` and
  `member_work_party_credits` would reflect the *guest's* membership.
- The guest receives the link by whatever channel the admin used (email,
  SMS, verbal) — the system just needs a way to trigger a link send to
  an arbitrary address rather than the address that was booked.

**Implementation sketch for v2:** add `Booking.created_by_admin_id`
(nullable; set when an admin made the booking) and allow the
confirmation email to be sent to an address distinct from
`contact_email` (e.g. a `BookingLinkRecipient` table, or a
`link_sent_to` column on `Booking`). The token rotation mechanism in
§3.9 already handles re-sending to a new address.

Related but distinct: sharing a booking with a companion so **both**
links stay live is also not supported — see §11.4.

### 11.6 No IP address or user agent capture (decided)

IP addresses and user agents are **not stored** on `Booking` or
`BookingEvent`.

The usual justifications for capturing them (fraud prevention, rate
limiting, evidential value) do not apply here:

- **Fraud prevention** — the system has essentially no fraud posture.
  The shared member credential and honour-system work-party credits are
  the trust model; an IP on the booking record would not meaningfully
  improve on that.
- **Rate limiting** — an edge concern, handled at nginx or the
  framework layer without persisting IPs on booking records.
- **Evidential value** — a bunk booking is a small-value transaction
  between members of one club; the club will not pursue anyone over one.

The audit trail is already sufficient: `actor_identifier` +
`created_at` answers every question the club will actually ask.

**Where this data belongs instead:** nginx access logs and the error
tracker, both of which are purpose-built for incident tracing and can
be retained on a short cycle.

**Revisit if:** the club takes commercial bookings with real money at
stake, disputes become routine, or the system is sold to other clubs
with adversarial users. Adding the columns back is trivial — there is no
behavioural dependency on their absence.

Note the related limitation on the audit trail's attribution model:
`actor_identifier` for guest actions is an email string, not an
authenticated identity. See §9.

The full PII inventory, including where IP and user agent data is *not*
stored, is in §10.1.

### 11.7 Bearer token in the URL (decided)

The booking access token travels in the URL path
(`/bookings/{token}`). This is unavoidable — the token is emailed as a
link and must survive being pasted into a browser.

**Exposure paths this creates, and how each is handled:**

| Path | Handling |
|---|---|
| **Database compromise** | The token is stored as a SHA-256 hash, so a dump yields **hashes, not usable tokens**. The server hashes the presented token and looks it up; it cannot be reversed, so a dump alone does not yield a working bearer token. The exposure is the *other* PII in the same dump. Rotation (§3.9) is still the remedy for a token that leaked by some other route. |
| **nginx access logs** | Redact the token path at the logging layer. |
| **`Referer` header leakage** | Set `Referrer-Policy: no-referrer` on booking pages; use `rel="noreferrer"` on outbound links, especially the payment redirect. |
| **Error tracking / analytics** | Explicitly scrub the token path from event URLs. Not default behaviour in most tools. |
| **Log excerpts pasted elsewhere** | The most mundane and most likely vector. URLs are quotable; database contents are not. |
| **Browser history / shared devices** | Accepted. Mitigated by rotation. |

**Why redact tokens in logs** (the reasoning, since it is easy to
rationalise it wrongly):

- Log excerpts get pasted into chat, tickets, and issue trackers far
  more readily than database content does. A URL is quotable.
- Log retention is typically longer and reviewed less often than
  database retention, so a token can outlive any expectation that it
  would be rotated.
- Redaction is close to free — one logging directive.

**Redaction is about the token's own lifetime, not the database's
security.** It closes a path by which a *live* token can escape — a
path that is far more common than a database dump, and far more likely
to be the one that actually happens. It does not protect the PII in a
dump; that is the job of access control and disk encryption (§11.8,
`02-operations.md` §4.3).

#### Redaction happens before shipping, not in the log viewer

If logs are shipped to a hosted platform (Grafana/Loki, Better Stack,
Sentry, or similar), the redaction **must be applied at the nginx
layer, before the log leaves the host**. Scrubbing in the platform's UI
is not sufficient — the platform still stores the raw token, and the
platform's access audience is typically *broader* than the database's.

This matters because it is what makes a useful privilege boundary
possible:

| | Log platform | Database |
|---|---|---|
| **Audience** | Committee members, treasurer, developers | Developers |
| **Access** | Read-only login on the platform | SSH to the host, then `psql` |
| **Contents if compromised** | Logs with tokens already stripped | All PII and the token hashes (not the tokens) |
| **Revocable independently** | Yes | Yes |

Shipping redacted logs to a separate service therefore creates a
genuine separation of privilege that does not otherwise exist: on a
single VPS, "can read the logs" and "can reach the database" would
otherwise be the same capability (shell on the host).

The same rule applies to error tracking: the token path must be scrubbed
from event URLs before events are sent, not merely hidden in the
dashboard.

**Concrete implementation** (nginx `map` directive, applied at log write
time) is specified in `02-operations.md` §3.3, including the verification
command and the warning that every new route matching `/bookings/{token}`
requires a new redaction rule.

**Token placement — path vs. query string (decided).** A query-string
token (`/bookings?token=…`) was considered, because Rails' default
`filter_parameters` list includes `:token` and would redact it from the
Rails log out of the box. It was rejected for three reasons:

1. **The nginx access log.** A query-string token is excluded from `$uri`
   but included in `$request_uri`. `02-operations.md` §3.3 explicitly
   forbids logging `$request_uri`, so a query-string token would force a
   choice between a weaker access log and a more complex query-string
   redaction rule.
2. **Third-party components.** Any APM agent, Rack middleware, CDN, or
   error tracker that logs the URL captures a query-string token by
   default. Path tokens are captured by the same components, but a
   `?token=` value is a known-secret-shaped string that generic log
   scrubbing is more likely to miss.
3. **The built-in support covers only the Rails log.** It does not cover
   nginx, third parties, or the `Referer` header — so it relocates the
   redaction burden rather than removing it.

The path remains the narrower channel. The cost of the path choice is
that Rails' `filtered_path` does not filter path segments (verified in
`ActionDispatch::Http::FilterParameters`), so an explicit path-filter
middleware is required — specified in `03-stack.md` §6.2.

**Accepted for v1.** The system relies on the token being unguessable
(192 bits of entropy), on rotation for recovery, and on the small scale
and trust level of a club's internal booking system. This would not be
an acceptable posture for a commercial system holding real money, where
`MemberProvider`-style verified identity (§11.1) would need to replace
token-based access.

### 11.8 PII stored in plaintext, protected by access control (decided)

`contact_name`, `contact_email`, and `contact_phone` are stored
unencrypted in the database, indexed, and readable by the application and
by admins with database access.

**Email must be plaintext.** It is the delivery target (decryption at
send time leaves plaintext in memory regardless), the lookup key for
admin search-by-email (§7.4 — a hash cannot support lookup), and a
data-subject access and correction target. It is also not a secret: the
club already holds it in its email provider and membership records.

**Hardening one field would be security theatre.** In a database dump,
the name, phone, dates, free-text notes, and audit trail would all be
readable. Encrypting `contact_email` alone would not meaningfully reduce
the exposure of the record as a whole.

**Protection comes from access control, not column types:** disk-level
encryption, encrypted backups, Postgres not exposed publicly, a
least-privilege app role, SSH-only human access, and `REVOKE UPDATE,
DELETE` on the append-only `booking_events` table. See
`02-operations.md` §4.2 and §4.3.

**Revisit triggers:** a material change in the club's risk appetite, a
field identified as sensitive enough to isolate (`contact_phone` is the
cheapest candidate — never queried; free-text fields would be the most
valuable if the club starts recording health or accessibility
information), or the database moving to a separate host.

**Do not encrypt `contact_email` in isolation** without revisiting both
the search-by-email feature and the email sending path.

### 11.9 Children pricing (decided)

Children same price as adults. No child-pricing logic. The booking is
for beds, not people, so there is no party-size or adults/children
field.

### 11.10 Cancellation lifecycle (decided)

See §4.7 for the full lifecycle. Summary of decisions:

| Dimension | Decision |
|---|---|
| **Who can cancel** | Both booker (self-service via unique URL) and admin |
| **Self-service mode** | Immediate and final; no admin gate |
| **Refund timing** | Automatic on cancellation (stub in v1); admin can correct afterward |
| **Refund granularity** | Single refund per cancellation; corrections via appending new `Payment` rows |
| **Deadline** | Up to and including check-in day (`start_date`); mid-stay early departure out of scope |
| **Reversal** | Allowed; original `BookingCancellation` preserved, `BookingEvent` appended |
| **Re-booking** | Always allowed; cancelled dates release their beds |

These choices keep the model simple while allowing admin override as the
catch-all for exceptional cases.

### 11.11 Cancellation policy match ordering (corrected)

The lookup in §3.15 orders by an expression over `lodge_id` and
`accommodation_type_id`. The expression must be written out in the
`ORDER BY` — it cannot reference an aliased column:

```sql
ORDER BY
  (CASE WHEN lodge_id IS NOT NULL THEN 2 ELSE 0 END) +
  (CASE WHEN accommodation_type_id IS NOT NULL THEN 1 ELSE 0 END) DESC,
  days_before_check_in_min DESC,
  priority ASC
```

### 11.12 Beds are the unit of inventory; targets are the unit of pricing (decided)

**This is the central structural decision, and it replaced the earlier
"booking mode" model.**

The earlier model made "per bunk", "whole room", and "whole lodge"
*booking modes* — a single enum on `Booking`. That conflated two
independent things:

- **What is taken** — a set of beds, for a set of nights.
- **What it costs** — which rate applies.

The conflation produced two problems that had no clean answer:

1. A whole-lodge booking has no single room, but `Booking` had no
   `lodge_id` — so the pricing lookup, the cancellation-policy lookup,
   the availability fan-out, and the advisory-lock granularity all
   needed a lodge identity the record did not have.
2. A booking that happened to fill a room would have to be *detected*
   as such after the fact, which meant the price depended on an
   arithmetic accident rather than on anything the member selected or
   the admin configured.

The resolved model separates the two:

| Concept | Owner | Where |
|---|---|---|
| What is taken | `BedAssignment` | §3.10 |
| What was requested | `Booking.booking_kind` + `lodge_id` + `BookingBedRequest` rows | §3.9, §3.9a, §11.19, §11.21 |
| What it costs | `Booking.price_basis` | §3.9, §3.7 |
| Whether it may be offered | `Policy` | §3.6a |
| Whether it is free | `BedAssignment` + `LodgeClosure` | §3.10, §3.6 |

Every request — bed-kind or whole-lodge — resolves to a set of beds, and occupancy
is recorded uniformly at that level. Conflicts between requests are
therefore impossible by construction: there is only one kind of row.

### 11.13 The price basis follows the target, not the arithmetic (decided)

A member who books most of the beds at a lodge is charged **per bed**,
because that is the kind of booking they selected. The lodge rate applies
only when the lodge itself is selected.

This was chosen over the automatic alternative because an automatic
trigger makes the price unpredictable for the member and ungovernable
for the admin: two members booking at the same lodge on different days
could be charged different amounts for the same beds, with no
configuration involved.

The admin controls which targets exist via `Policy` (§3.6a):

| `allows_whole_target` | `allows_bed_target` | Effect |
|---|---|---|
| false | true | Per bed only |
| true | true | Either offered, at different prices |
| true | false | Whole lodge only |

### 11.14 Rooms are not part of v1 (decided)

The earlier revision of this document decided that a `room` cell in a
`PricingTable` is the price of the space, **not** a discount against the
sum of its bed rates, and that the resulting price cliff was deliberate
— the club was selling the space, not the beds (§3.7, §11.12).

**That decision is now superseded.** Rooms have been removed from the
model entirely (§3.4). The club operates self-serve on arrival: guests
are allocated to beds and rooms by whoever checks them in, and the
booking does not name a room. A room is therefore not a thing the club
sells, and there is no room rate to price.

**What this gives up.** Per-room price differentiation is not
expressible — a lodge cannot say "the good room costs more", because
the guest is not told which room they are in, so such a promise could
not be kept. The price cliff disappears with it. The middle granularity
between "a bed" and "the whole lodge" goes too.

**What this buys.** The booking model loses its third target kind, its
third price basis, its room-grid availability view, and the whole-room
admin-approval flow. Availability becomes a bed count per lodge-night,
allocation becomes a single lodge-scoped decision, and the advisory lock
becomes one level rather than a hierarchy. The service layer can be
written against the simplified model from the start, rather than being
retrofitted later.

**Rooms may return.** See §3.4 for what would need to change, and for
why the polymorphic `scope_kind`/`scope_id` and `Policy.target_kind`/
`Policy.target_id` pairs are kept in their current shape so that
returning them is a data change rather than a schema change. The booking's
own target is not one of these pairs — see §11.19.

### 11.15 A bed is booked whole; pricing is per bed, not per person (decided)

A bed has a `capacity` (people it sleeps). A booking occupies a bed
entirely — two bookings never share a bed, and a booking never occupies
part of one.

Consequently:

- **Pricing is per bed.** A double bed is priced as one bed, not two.
  This keeps `Booking.total` and the refund arithmetic (§3.15) simple.
- **The booking is for beds.** There is no stored party count and no
  separate people field. The requested kinds and counts are the whole
  request; the allocated beds record what the member occupies.
- **No capacity validation.** A bed is booked whole and its capacity is
  a property of the bed. The system does not compare a party count to
  the beds because there is no party count to compare.

### 11.16 Bed allocation (decided)

A member requests a **mix** of bed kinds and counts (§3.9a). The system
allocates them: **for each kind in the request, take that many free beds
of that kind**, smallest-capacity first within the kind.

```
Lodge X: 4 × bunk (capacity 1), 1 × double (capacity 2)

Request: 1 double + 2 bunks → 1 double (cap 2) + 2 bunks (cap 2) = capacity 4
Request: 3 bunks           → 3 bunks (cap 3)
```

The member names the kinds, so the system does not second-guess them
across kinds. Preferring the smallest bed *within* a kind keeps the
larger beds of that kind free, and matters only where one kind has beds
of differing capacity.

**A kind that cannot be fulfilled is a refusal, not a substitution.** If
the request asked for two doubles and only one is free, the booking is
refused with an explanation. It does not fall back to another kind and
it does not quietly reduce the count.

There is no separate party count. The requested kinds and counts are
the allocation rule. An earlier revision used a party size as the
driver and then as a capacity constraint; both are removed. The guest
chooses the kinds and the counts, and the system fulfils exactly that
or explains why it cannot (§11.21).

### 11.17 Open questions (bed-centric model)

| # | Question | Notes |
|---|---|---|
| 1 | **`flat_per_stay`** — a flat charge for the whole stay regardless of night count. Dropped from v1; it is a *pricing axis* (per-stay rather than per-night), not a price basis, and it multiplies the combinatorics. | Reconsider if the club wants "one price for a weekend". |
| 2 | **`BedAssignment` shape** — per bed per night is the v1 choice (§3.10). Per bed with a date range plus a Postgres `EXCLUDE USING gist` constraint is fewer rows and arguably cleaner. | A performance optimisation, not a correctness one. |
| 3 | **Per-kind pricing** — a double bed priced differently from a bunk. The request names kinds (§11.21) but the price does not yet vary by them. | The `cells` blob can carry a `bed_by_type` section with no schema change; only the resolver and the admin form would change. |
| 4 | **`BedKind` as a lookup table** — `kind` is a string column with an inclusion validation for v1. | Promote to a table if the club needs admin-editable kinds. |
| 5 | **Snapshot schema drift** — the jsonb snapshot shapes have no enforced schema. | Needs a version field or shape validation. |
| 6 | **`Policy` on beds** — beds do not carry a policy; per-bed pricing comes from the lodge. | Revisit if per-bed or per-kind pricing is introduced. |
| 7 | **Does a request ever name no kind?** The request names kinds explicitly (§11.21), which means the form's generic "1 bed / 2 beds" options have no representation — a request must say *which* beds. | Either the form always names kinds (the UI shows what is available), or a request-only `"any"` kind is introduced and the allocator fills it by ascending capacity across kinds. Not yet decided. |
| 8 | **Per-kind availability in the booking form** — §4.5's form shows which kinds are available for the chosen dates, which is a per-kind availability query. §4.5's availability check is written per bed. | The query is straightforward (the same anti-join as the allocator, grouped by kind) but the public booking flow slice will need it specified. |
| 9 | **Booking-kind windows** — the admin needs to designate date periods where **only whole-lodge bookings** are allowed, and periods where **only individual bed bookings** are allowed. | Neither existing mechanism can express it: `LodgeClosure` is absolute (it closes the covered beds for every booking kind, §3.6), and `Policy` is one row per lodge with no per-kind date ranges (§3.6a). Needs a date-ranged offering rule — or an `applies_to` scope on `LodgeClosure` — plus matching changes to the availability check (§4.5), the booking form, and the admin UI. |

### 11.18 Open questions (privacy and operations)

| # | Question | Notes |
|---|---|---|
| 1 | **`actor_identifier` vs. erasure** — guest-initiated audit events hold the guest's email, which cannot be removed from an append-only trail. | Three options set out in §10.1: pseudonymise, accept with a documented legal basis, or revise the erasure claim. **Blocks the privacy policy.** |
| 2 | **`MemberDiscount` seed overlap** — resolved: `non_member` covers `[0,0)` and `RM30` starts at 1. | Fixed in §3.14. |
| 3 | **Rate limiting on the public booking form** — nothing prevents automated bulk bookings or a brute-force attempt on `MEMBER_BOOKING_CREDENTIAL`. | `02-operations.md` §3.5 assumes "handled at nginx or the framework layer" but no mechanism is specified. Needs `rack-attack` or an nginx rule. |
| 4 | **Email delivery failure** — ten emails carry the bearer token and are the only channel to the booker. Bounce handling is unspecified. | A bounced booking email leaves the booking invisible to the booker. Needs a bounce webhook that flags the booking. |
| 5 | **Admin edits vs. snapshot immutability** — if an admin changes the dates or the bed mix of a confirmed booking, the frozen `pricing_snapshot` no longer matches the booking. | Either a "re-price" action that supersedes the snapshot with a versioned replacement, or an explicit rule that prices are locked at booking time and corrections go through `flat_rate_override`. |
| 6 | **Timezone for `days_until_check_in`** — the cancellation preview (§3.15) computes days to check-in, which is date-based. | Compute "today" in Pacific/Auckland, not UTC. |

### 11.19 The booking target is a kind and a lodge, not a polymorphic pointer (decided)

`Booking` records **what was requested**: which lodge, which kind of
booking, and which beds of which kinds. It does not record a polymorphic
pointer to "the thing that was booked".

| Field | Records | Values |
|---|---|---|
| `booking_kind` | the **kind of booking** — what product the member selected | `"bed"` \| `"lodge"` |
| `lodge_id` | the **lodge** the booking is for | a Lodge id, always |
| `booking_bed_requests` | **which beds of which kinds** were asked for | one row per kind (§3.9a, §11.21) |
| `bed_count` | how many beds were asked for in total | an integer |

`booking_kind` is **not** a discriminator for "which table to look in".
Every booking is at exactly one lodge, so there is no table to
discriminate. `booking_kind` selects instead:

- which `Policy` switch applies — `allows_bed_target` or
  `allows_whole_target` (§3.6a:405-407);
- which approval route the booking takes — a whole-lodge booking is the
  only one that reaches `pending_admin_approval` (§4.2:1461-1462);
- which request shape applies — a per-kind mix for a bed-kind booking,
  every active bed at the lodge for a whole-lodge one (§4.5:1523-1529).

The `price_basis` remains a separate field for the reason given in
§3.9:808-816: it is the axis the rate lookup and the overrides key off,
and keeping it distinct lets a future policy express "this lodge is sold
as a unit but priced per bed" without a schema change. The two usually
agree, but `price_basis` is **not derivable** from `booking_kind` and
must be set explicitly by the booking-creation path.

#### `lodge_id` is an input, not a derived field

An earlier revision of this document described `lodge_id` and
`bed_count` as "derived from the beds assigned" (§3.9, former §3.9
"Derived location fields"). That was wrong, and it contradicted the
rest of the model:

- **The workflow knows the lodge first.** The booking form offers the
  member a lodge and a mix of bed kinds before any bed is allocated
  (§4.5:1492-1507). A draft booking must be locatable, filterable and
  priceable before it holds any beds.
- **The lock is lodge-scoped and taken before allocation.** "The lodge is
  known from the start, and it is the scope of the decision" (§4.5:1569-1576).
  If the lodge were only known after allocation, the lock could not be
  taken.
- **The policy and the pricing lookup are lodge-scoped.** Both need the
  lodge at booking-creation time.
- **The derivation is a no-op.** Every `BedAssignment` row carries a
  `bed_id`, and every `Bed` carries a `lodge_id`. The stored column is a
  cache of a join that the admin list would otherwise make per row — an
  argument for caching, not for deriving.

So `lodge_id` is written when the booking is created, is required, and
is audited: moving a booking to another lodge is a `target_changed`
event (§5:1820-1829).

`bed_count` is the **total the member asked for** — the sum of the
`BookingBedRequest` rows (§3.9a). It is an input, written when the
booking is created alongside those rows, and never changed. It is the
same number as the number of beds eventually allocated, because
allocation fulfils the request exactly (§11.16, §11.21).

#### What this replaces

The earlier shape was `target_kind` (string, `"bed"` / `"lodge"`) plus
`target_id` (uuid), described as a polymorphic pair whose `target_id`
held "the Lodge selected" (§3.9, former field table). That was
confusing in two ways:

1. `target_kind` looked like a table discriminator, and the code
   dutifully wrote a `case` that resolved it to a `Bed` for the `"bed"`
   value — which the domain never meant. The member does not choose
   "Bed 4" (§3.9:828-836); they choose a count.
2. `target_id` was redundant with `lodge_id` once `lodge_id` stopped
   being derived.

The pair survives in the *policy* tables, where it does real work:
`Policy.target_kind` / `Policy.target_id` is a genuine polymorphic
pointer whose discriminator is currently always `"lodge"` and which
gains `"room"` as a data change if rooms return (§3.6a:416-420). The
booking target is not the same thing and is no longer shaped like it.

#### If rooms return

The room-era shape would have been `Booking.target_kind` gains `room`
and the same pair carries a room id. Under the current shape it is
instead:

- `Booking.booking_kind` gains `"room"`;
- `bookings.room_id` is added as a new column;
- `Booking.lodge_id` stays as the location of the room's lodge, or
  becomes derived from the room — a decision for that day.

`Booking.booking_kind` remains a *product* descriptor, so a
room-targeted booking would be a third product alongside "some beds" and
"the whole lodge", priced on a `room` price basis (§3.7).

### 11.20 The audit trail may hold two vocabularies (decided)

`booking_events` is append-only at both the model and the database
layer (§9), so an event written before a field was renamed keeps the old
key names forever. Renaming `target_kind` to `booking_kind` and
retiring `target_id` in favour of `lodge_id` therefore leaves two
vocabularies in the trail:

- events written before the change diff `"target_kind"` and
  `"target_id"`;
- events written after it diff `"booking_kind"` and `"lodge_id"`.

This is correct and intended: the trail records what was true at the
time, and rewriting it would destroy the very evidence the trail
exists to hold. The admin audit view renders diffs as they were stored
and does not normalise them. The only consequence is that a reader
which aggregates diff keys across the whole trail must handle both
spellings.

### 11.21 The request names the bed kinds and counts (decided)

A booking records **what was asked for**: which lodge, which kind of
booking, and **which beds of which kinds**. The request lives in
`BookingBedRequest` rows — one row per bed kind, with a count (§3.9a).

```
booking_id | bed_kind | bed_count
────────────────────────────────
       1   | double  |    1
       1   | bunk    |    2
```

One booking, one request, one mix.

#### Why the member names the kinds

The alternative was a bare count — "3 beds" — with the system choosing
the kinds by ascending capacity. That was rejected because it produced
two bad outcomes:

1. **The system second-guessed the member.** A member who needed a
   double for themselves and two bunks for the rest of the party could
   not say so; they would get whatever the capacity sort produced.
2. **The refusal was baffling.** A member asking for "1 bed" for two
   people was refused when a double sat free, because the sort had
   picked a bunk. The refusal was an artefact of "prefer smaller", not
   a rule anyone would have chosen.

Naming the kinds makes the capacity check validate **the member's own
selection** rather than a choice made for them, and makes a refusal
explainable: "no double is free" is something the member can act on.

#### The form shows what is available

The booking form knows which kinds the lodge has and which are free for
the chosen dates, and shows only what is actually available. So the
member is choosing from a set of real options, not guessing. This also
means the form needs a **per-kind availability query** — see §11.17
question 8.

#### The request is an input; the allocation is the result

The request says "one double and two bunks". The allocation decides
*which* double and *which* bunks, and is recorded in `BedAssignment`
rows (§3.10). The request is frozen at booking creation and never
changes; the allocation is made once, at submit.

#### A whole-lodge booking has no request rows

`booking_kind = "lodge"` means "every active bed at the lodge" — a rule,
not a list the member composed. The rows are written only for a
`bed`-kind booking.

#### Why a table and not a jsonb column

The mix is atomic — it arrives and leaves as one thing — which argues
for a jsonb column on `bookings`. A table was chosen because:

- admin reporting will want to ask "which bookings asked for a double?",
  which is a plain indexed join rather than a jsonb containment
  expression;
- the database can enforce the constraints the project relies on
  elsewhere: a unique index on `(booking_id, bed_kind)` and a check that
  `bed_count > 0`;
- the request is read on nearly every path that touches a booking, and a
  table keeps it a first-class relation rather than a blob to be parsed.

The cost is that the request is split across rows, so the rows must be
written together in one transaction and validated as a set —
`bed_count` on the booking must equal the sum of the rows.

#### Not the same shape as `BedAssignment`

`BedAssignment` rows record a **fact about the world** — this bed is
occupied on this night — and their unique index on `(bed_id,
night_date)` is the structural double-booking guarantee (§3.10).
`BookingBedRequest` rows record a **wish**, and their unique index
prevents a malformed request. The asymmetry is deliberate: one is the
authority, the other is the record of an intention.

---

## 12. What was deliberately *not* transferred from riparide

For reference, concepts from riparide that were considered and rejected:

| Concept | Reason rejected |
|---|---|
| Conflated `users` table for members and guests | We split: members external, guests in-line on booking |
| STI listing hierarchy (`Accommodation` / `Experience` / etc.) | We use a flat hierarchy (Lodge → Bed) |
| Double-entry accounting (`accounting_*` tables) | Stripe's reports are sufficient |
| In-app messaging (`conversations`, `messages`) | Email only for v1 |
| Marketplace features (hosts, host payouts, ratings) | N/A — single owner (the club) |
| `assignments` (internal use-of-property workflow) | Out of scope for v1 |
| `change_requests` as separate workflow | v1: cancel + rebook; admin can edit bookings with audit |

---

## 13. Source mapping (reference)

The following riparide tables were studied as concept reference. Listed
here for traceability.

- `listings`, `listings/accommodation.rb` → Lodge (concept)
- `availabilities`, `availabilities/status.rb` → BedAssignment (concept);
  riparide's availability rows are the ancestor of the old
  `RoomAvailability`, which the bed-centric model replaced (§3.6)
- `bookings`, `bookings/status.rb` → Booking + state machine
- `long_stay_discounts`, `promotional_discounts` → MemberDiscount (concept)
- `cancellation_policies/*`, `bookings/cancellation.rb` → BookingCancellation
- `line_items/*` → LineItem
- `versions` (PaperTrail) → BookingEvent (domain-specific audit;
  *not* implemented with PaperTrail — see `03-stack.md` §4.3)
- `change_requests` → consider for v2
- `bookings_guests` → contact fields inlined on Booking
- `users` → split: external Member (compat layer, v2) + Guest inlined