# Domain Model — Bookings System

**Last updated:** during initial discovery & planning
**Status:** Domain model complete. All design decisions resolved.

This document describes the domain model for a club bookings system serving
several lodges with rooms containing bunk beds. It is stack-agnostic — only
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

---

## 2. Entity overview

```
Lodge ─< Room ─< Bunk (initially informational; bunks are interchangeable)
Lodge ─< LodgeAccommodationType >─ AccommodationType
Room ─> AccommodationType
Room ─< RoomAvailability
Lodge ─< PricingTable (scope_kind: lodge)
Room ─< PricingTable (scope_kind: room)
AccommodationType ─< PricingTable (scope_kind: accommodation_type)

Lodge ─< PricingOverride (scope_kind: lodge)
Room ─< PricingOverride (scope_kind: room)
AccommodationType ─< PricingOverride (scope_kind: accommodation_type)

Lodge ─< CancellationPolicyRule (per-lodge overrides)
Lodge ─< MemberDiscount (per-lodge tier overrides)

Booking ─> AccommodationType
Booking ─< BookingCancellation
Booking ─< BunkAssignment >─ Bunk (v1: optional; not populated)
Booking ─< LineItem
Booking ─< BookingEvent


AdminUser (separate identity, password auth)
Payment (stub processor; will be Stripe later)
```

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
- `Lodge has many Room`
- `Lodge has many LodgeAccommodationType` (which types it offers)
- `Lodge has many PricingTable` (when scope_kind = lodge)
- `Lodge has many CancellationPolicyRule` (per-lodge overrides)
- `Lodge has many MemberDiscount` (per-lodge tier overrides)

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

### 3.4 Room

A bookable space within a lodge. Has bunks.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `lodge_id` | FK → Lodge | |
| `name` | string | "Room 1", "Main bunkroom", "Lake view" |
| `description` | text | |
| `photos` | array (refs to assets) | |
| `capacity` | int | number of bunks |
| `accommodation_type_id` | FK → AccommodationType | each room belongs to one type |
| `active` | bool | |
| `created_at`, `updated_at` | datetime | |

Relationships:
- `Room belongs to Lodge`
- `Room belongs to AccommodationType`
- `Room has many Bunk`
- `Room has many RoomAvailability`

### 3.5 Bunk

A specific bed within a room. Initially interchangeable; modeled for
future flexibility (named bunks, "quiet end", "near heater", etc.).

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `room_id` | FK → Room | |
| `label` | string | "Bunk 1", "Top", "Bottom" |
| `active` | bool | |

**v1 behaviour:** Bunks are interchangeable. A `per_bunk` booking gets one
of `room.capacity` indistinguishable slots for the date range; no
`BunkAssignment` is recorded. The `Bunk` and `BunkAssignment` tables
exist for forward compatibility but are not populated in v1.

### 3.6 RoomAvailability

Per-night availability row. Source of truth for "is this room free?"

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `room_id` | FK → Room | |
| `date` | date | single calendar night |
| `status` | enum | `available` \| `pending` \| `booked` \| `blocked` |
| `booking_id` | FK → Booking, nullable | set when `status = pending` or `booked` |
| `reason` | enum | `manual` \| `booking` \| `admin_block` \| `maintenance` |
| `custom_price_per_night` | decimal, nullable | overrides PricingTable for this single night (per-night admin override) |
| `notes` | text, nullable | admin-only |
| `created_at`, `updated_at` | datetime | |

Composite unique index on `(room_id, date)`.

When a booking enters `pending_payment` or `pending_admin_approval`,
one `RoomAvailability` row per night is written with `status = pending`
(soft hold). When the booking reaches `confirmed`, those rows transition
to `booked`. When cancelled or abandoned, they revert to `available` (or
stay `blocked` if the cancellation reason was an admin action that left
the dates closed). When admin manually blocks a date, a row is written
with `status = blocked` and no `booking_id`.

The `pending` state is critical for whole-room / whole-lodge bookings:
without it, two concurrent pending requests could both think the dates
are free and both reach `confirmed`, double-booking the lodge. With it,
the second request sees `status = pending` for those nights and is
blocked (or queued behind the first).

`reason` describes **why this date is in this state**, not how the row
was created or edited. Within `status = blocked`, the admin UI does not
distinguish bulk vs. single edits — both produce rows with the same
`reason`. Audit detail about *who* blocked and *when* is captured via
the general admin-side audit trail (see §9).

#### Modelling approach: data rows, not a rules engine

Availability is modelled as **explicit per-night rows**, not as
configurable rules. The trade-off is deliberate.

A rules engine (e.g. "closed every Sunday", "closed 20 Dec – 15 Jan
yearly") would be more expressive but adds significant software
complexity and admin configuration overhead. For v1, simpler is better:
admins block/unblock dates explicitly via UI.

If availability patterns become significantly more complex in the
future (e.g. "open next Sunday except when it falls on a long weekend"),
that's the trigger to introduce a rules engine. Not in scope now.

### 3.7 PricingTable

Base price table. Defines what a booking costs *before* any member tier
discount and any specials/overrides.

The model is intentionally simple: a `PricingTable` row is a named price
list scoped to a specific bookable target (a room, a lodge, or an
accommodation type), valid for a date range, with rates stored as a
jsonb `cells` structure keyed by booking mode and night type.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `name` | string | "Lodge X — Summer 2025", "Room 3 (premium) — all year" |
| `scope_kind` | enum | `room` \| `lodge` \| `accommodation_type` |
| `scope_id` | FK (polymorphic by `scope_kind`) | the bookable target this table prices |
| `valid_from` | date | |
| `valid_to` | date, nullable | null = open-ended |
| `active` | bool | |
| `cells` | jsonb | see structure below |
| `notes` | text, nullable | admin notes |
| `created_at`, `updated_at` | datetime | |

#### `cells` structure

```json
{
  "per_bunk": {
    "weekday": 70.00,
    "saturday": 80.00
  },
  "per_room": {
    "weekday": 140.00,
    "saturday": 160.00
  },
  "whole_lodge": {
    "per_night_weekday": 600.00,
    "per_night_saturday": 700.00,
    "flat_per_stay": 4000.00
  }
}
```

Each booking mode has its own rate(s) inside the same `cells` blob.
A mode with no entry in `cells` is *not available* for booking.

`night_type` is currently `weekday` (Sun–Fri) or `saturday`. If the
club ever wants a finer split (e.g. "long weekend Friday"), the cells
extend with new keys; no schema change needed.

#### Lookup at booking time

```
SELECT cells FROM pricing_tables
WHERE active = true
  AND valid_from <= :booking_date
  AND (valid_to IS NULL OR valid_to >= :booking_date)
  AND (
    (scope_kind = 'room'              AND scope_id = :room_id) OR
    (scope_kind = 'lodge'             AND scope_id = :lodge_id) OR
    (scope_kind = 'accommodation_type' AND scope_id = :accom_type_id)
  )
ORDER BY
  CASE scope_kind
    WHEN 'room'              THEN 3
    WHEN 'lodge'             THEN 2
    WHEN 'accommodation_type' THEN 1
  END DESC,
  valid_from DESC
LIMIT 1
```

**Specificity wins.** A room-scoped table overrides a lodge-scoped table
overrides an accommodation-type-scoped table. This lets premium rooms
("Room 3 has a lake view, +$10") be priced differently from other rooms
in the same lodge without changing the lodge's overall pricing.

#### Why a `cells` blob and not separate rows per (mode, night_type)?

- **One row per pricing scenario.** An admin setting "summer rates"
  creates one row, not 6 rows. Editing a single rate touches one
  field, not multiple rows. Reasoning is simpler.
- **Mode flexibility.** New booking modes can be supported without
  schema changes — just add a new key to `cells`.
- **The lookup doesn't care.** Specificity is determined by `scope_kind`,
  not by which cells are populated.

The trade-off: querying "which tables have a Saturday rate over $100?"
is harder (requires jsonb path expressions) than it would be with
separate columns. This is acceptable because admin reports don't need
this kind of cross-cutting query.

---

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
| `scope_kind` | enum | `lodge` \| `room` \| `accommodation_type` |
| `scope_id` | FK (polymorphic by `scope_kind`) | the bookable target this override applies to |
| `date_from` | date | inclusive |
| `date_to` | date | inclusive |
| `effect_type` | enum | `percentage_off` \| `fixed_price` \| `free` |
| `effect_value` | decimal, nullable | percentage (0–100) for `percentage_off`; price amount for `fixed_price`; null for `free` |
| `applies_to_member_tiers` | jsonb array, nullable | list of tier codes (`"RM30"`, `"RM40"`, ...); null = applies to all (members and non-members) |
| `priority` | int | higher wins when multiple overrides match; default 0 |
| `active` | bool | |
| `notes` | text, nullable | admin-internal notes; not shown to bookers |
| `created_at`, `updated_at` | datetime | |
| `created_by_admin_id` | FK → AdminUser | |

#### Lookup at booking time

Find all overrides matching the booking's scope, dates, and member tier:

```
SELECT * FROM pricing_overrides
WHERE active = true
  AND date_from <= :booking_end_date
  AND date_to >= :booking_start_date
  AND (
    (scope_kind = 'lodge'              AND scope_id = :lodge_id) OR
    (scope_kind = 'room'               AND scope_id = :room_id) OR
    (scope_kind = 'accommodation_type' AND scope_id = :accom_type_id)
  )
  AND (
    applies_to_member_tiers IS NULL OR
    :member_tier_code = ANY(applies_to_member_tiers) OR
    :is_member_booking = false AND cardinality(applies_to_member_tiers) > 0
        -- (tier-specific overrides only apply to members; non-members pay full price)
  )
ORDER BY priority DESC
```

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

1. **Base price** from `PricingTable` (most-specific applicable table).
2. **Member tier discount** from `MemberDiscount` (percentage off).
3. **Pricing override(s)** from `PricingOverride` (one or more).

So "50% off Labour Weekend at Lodge X" means 50% off the
*already-member-discounted* price. This is the natural reading and the
simpler mental model for admins.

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
| `booking_mode` | enum | `per_bunk` \| `whole_room` \| `whole_lodge` |
| `accommodation_type_id` | FK → AccommodationType | nullable if not applicable |
| `room_id` | FK → Room, nullable | set for per_bunk and whole_room |
| `bunk_count` | int, nullable | number of bunks reserved; set for `whole_room` and `whole_lodge` (capacity of rooms booked); null for `per_bunk` (implicit: 1) |
| `requires_admin_approval` | bool | derived from booking_mode; admin can override |
| `approved_by_admin_id` | FK → AdminUser, nullable | |
| `approved_at` | datetime, nullable | |
| `status` | enum (state machine) | see §4 |
| `start_date` | date | inclusive |
| `end_date` | date | exclusive (i.e. checkout day) |
| `nights` | int (computed) | `end_date - start_date` |
| `party_size` | int | total (adults + children; children same price) |
| `contact_name` | string | always required |
| `contact_email` | string | **always required, for every booking including members** — normalised (trimmed, lowercased). The orchestration channel for the booking *and* the de facto identifier of the booking owner. |
| `contact_phone` | string | required |
| `is_member_booking` | bool | true if shared credential was used |
| `member_work_party_credits` | int, nullable | self-declared; honour system |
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

**Indexes:** `contact_email` is indexed but **not unique** — one person
may hold multiple bookings. `confirmation_token_hash` is unique and
indexed. `status` and `start_date` are indexed for the admin booking list.

Non-uniqueness of `contact_email` is intentional, not an oversight.
Several bookings under one address is normal (a member booking for
their household, repeat visits). Two *people* sharing one address is
also fine: if they share access to the inbox they are indistinguishable
for the booking system's purposes, so the system does not pretend to
tell them apart. Admin-facing search by email returns everything
associated with that address.

Relationships:
- `Booking belongs to Room` (nullable)
- `Booking belongs to AccommodationType` (nullable)
- `Booking has many LineItem`
- `Booking has many BookingEvent`
- `Booking has one BookingCancellation`
- `Booking has many BunkAssignment` (v1: empty)
- `Booking has many Payment`

**Confirmation token:** Generated at booking creation via cryptographically
secure source (~32 URL-safe chars). Stored as SHA-256 hash. Raw token
emailed once. URL: `/bookings/{token}`. The same URL grants access to
view and cancel.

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

### 3.10 BunkAssignment

Join: which bunk is assigned to which booking on which night.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `booking_id` | FK → Booking | |
| `bunk_id` | FK → Bunk | |
| `night_date` | date | |

**v1 behaviour:** Not populated. All bunks interchangeable. Model exists
for forward compatibility.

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
the real-world sequence of cancel → reverse → cancel again. See §4.4 for
the full lifecycle.

### 3.12 LineItem

Itemised bill line.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `booking_id` | FK → Booking | |
| `description` | string | "Sat night × Bunk 1", "10-day-member discount" |
| `quantity` | decimal | nights or bunks |
| `unit_price` | decimal | effective price after tier discount |
| `base_price` | decimal, nullable | pre-discount price (null for non-room items) |
| `discount_amount` | decimal, nullable | per-line discount |
| `amount` | decimal (signed) | positive for charges, negative for discounts |
| `kind` | enum | `room_charge` \| `discount` \| `fee` \| `extra` \| `refund` |
| `display_order` | int | for presentation |

Sum of `amount` should equal `Booking.total` (with `discount` lines
contributing negatively).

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

Lookup (most specific match wins):
```
WHERE active = true
  AND (lodge_id IS NULL OR lodge_id = :lodge_id)
  AND (accommodation_type_id IS NULL OR accommodation_type_id = :type_id)
  AND min_credits <= :claimed_credits
  AND (max_credits IS NULL OR max_credits > :claimed_credits)
  AND valid_from <= :booking_date
  AND (valid_to IS NULL OR valid_to >= :booking_date)
ORDER BY (per-lodge specificity + per-type specificity) DESC,
         min_credits DESC
LIMIT 1
```

#### Default seed data

Based on the pricing table provided. Seeded on first deploy; **every
field including `description` stays fully admin-editable** — the club is
expected to reword these to match how it actually talks about working
bee days.

| Code | Display name | Credits range | Discount % | Sample `description` |
|---|---|---|---|---|
| `non_member` | Non-member | 0–0 | 0% | — |
| `RM30` | 0 days work party | 0–2 | 5% | "You're a member, so you get 5% off." |
| `RM40` | 2 days work party | 2–4 | 10% | "You've done 2 working bee days this year — that's 10% off." |
| `RM50` | 4 days work party | 4–6 | 20% | "You've done 4 working bee days this year — that's 20% off." |
| `RM60` | 6 days work party | 6–8 | 30% | "You've done 6 working bee days this year — that's 30% off." |
| `RM70` | 8 days work party | 8–10 | 40% | "You've done 8 working bee days this year — that's 40% off." |
| `RM80` | 10+ days work party | 10+ | 50% | "Thanks for all your help — 10+ working bee days earns you 50% off." |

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
explicitly override). The audit trail records "no rule matched; refund
set to 0."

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

The admin (or self-service flow, if enabled) can override the matched
rule when creating a `BookingCancellation`. The override is recorded
alongside the matched rule:

```
BookingCancellation.policy_snapshot = {
  applied_rule_id: <uuid>,
  applied_rule_name: "Full refund (14+ days out)",
  matched_via: "default" | "per_lodge" | "per_type" | "per_lodge_and_type",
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
pick a different reason in step 2 of §4.4 — and the confirmed amount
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
| `password_hash` | string | argon2 or bcrypt |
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

---

## 4. Booking state machine

### 4.1 Per-bunk booking (self-serve)

```
                    payment_failed (auto)
                          ↓
draft → pending_payment ────────────────→ abandoned (timeout, ~24h)
   │             ↓
   │         succeeded
   │             ↓
   │         confirmed ─────→ completed (auto after end_date)
   │             ↓
   └─────→ cancelled (by self or admin)
```

States:
- `draft` — form being filled, not yet submitted
- `pending_payment` — submitted, awaiting payment success
- `confirmed` — payment succeeded, room availability locked
- `completed` — `end_date` has passed
- `cancelled` — booking cancelled (with `BookingCancellation` record)
- `abandoned` — left in `pending_payment` too long, auto-finalised

### 4.2 Whole-room and whole-lodge bookings (admin approval)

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

### 4.3 Common transitions

- `confirmed → cancelled` (always allowed; cancellation record required)
- Any state can transition to `cancelled` (with a `BookingCancellation` record); the audit trail preserves the prior state

All transitions write to `BookingEvent` with the relevant `event_type`.

### 4.4 Cancellation lifecycle

Cancellations are permitted from any state except `completed`, `abandoned`,
and `cancelled`. The workflow is identical whether initiated by the booker
via their unique URL or by an admin in the admin UI; only
`BookingCancellation.cancelled_by_kind` differs.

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
6. **Release availability.** All `RoomAvailability` rows for the
   booking's nights transition from `pending` or `booked` back to
   `available`.
7. **Process refund.** Create a `Payment` with `kind = refund`,
   `status = succeeded`, `amount = Booking.total × actual_refund_pct`.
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

Under the decided lifecycle (§4.4), a cancellation is always processed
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
- `RoomAvailability` rows are re-blocked (`status = booked`) if the dates
  are still in the future and the booking returns to `confirmed`.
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
contact_details_changed, dates_changed, party_size_changed,
notes_updated, status_changed,
flat_rate_override_applied,
admin_login (admin-side), system_cleanup
```

Admins can filter the audit trail by event_type.

---

## 6. Snapshot structures (jsonb fields)

### 6.1 `Booking.discount_snapshot`

```json
{
  "tier_code": "RM60",
  "tier_display_name": "6 days work party",
  "tier_description": "You've done 6 working bee days this year, so you qualify for a 30% discount.",
  "claimed_credits": 6,
  "percentage": 30,
  "rule_id": "uuid",
  "rule_was_default": true,
  "computed_at": "2025-11-15T10:30:00Z"
}
```

Captures what discount was applied. `claimed_credits` records the
honour-system input. `rule_id` and `rule_was_default` flag whether a
specific override or a system default was used.

`tier_description` is stored so the booker-facing explanation remains
accurate on old bookings even if the rule is later reworded or retired.

### 6.2 `Booking.pricing_snapshot`

```json
{
  "computed_at": "2025-11-15T10:30:00Z",
  "lodge_id": "uuid",
  "accommodation_type": "self_catered",
  "booking_mode": "per_bunk",
  "flat_rate_override_applied": false,
  "base_pricing": {
    "table_id": "uuid",
    "table_name": "Lodge X — Summer 2025",
    "scope_kind": "lodge",
    "matched_cell": "per_bunk.saturday"
  },
  "member_discount": {
    "tier_code": "RM60",
    "tier_display_name": "6 days work party",
    "tier_description": "You've done 6 working bee days this year, so you qualify for a 30% discount.",
    "percentage": 30,
    "rule_id": "uuid",
    "rule_was_default": true,
    "claimed_credits": 6
  },
  "overrides_applied": [
    {
      "override_id": "uuid",
      "name": "Labour Weekend 2025 — 50% off",
      "description": "50% off all stays at Lodge X over Labour Weekend.",
      "effect_type": "percentage_off",
      "effect_value": 50,
      "computed_discount": "27.50"
    }
  ],
  "nights": [
    {
      "date": "2025-11-15",
      "night_type": "saturday",
      "base_price": "80.00",
      "member_discount_pct": 30,
      "member_discount_amount": "24.00",
      "override_discount_amount": "28.00",
      "final_price": "28.00"
    },
    {
      "date": "2025-11-16",
      "night_type": "weekday",
      "base_price": "70.00",
      "member_discount_pct": 30,
      "member_discount_amount": "21.00",
      "override_discount_amount": "24.50",
      "final_price": "24.50"
    }
  ],
  "subtotal": "150.00",
  "member_discount_total": "45.00",
  "override_discount_total": "52.50",
  "total": "52.50",
  "currency": "NZD",
  "flat_rate_override_amount": null
}
```

Captures the full derivation: which `PricingTable` was used, which
`MemberDiscount` tier applied, which `PricingOverride`s matched and
their computed effects, and the per-night line breakdown.

Useful for: transparency on receipts, refund calculations, dispute
resolution, audit.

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
| Booking confirmed (per-bunk) | Booker | "Booking confirmed — {lodge}" | details, view/cancel link |
| Booking link re-sent | Booker | "Your booking link" | same details as confirmation, plus a note that this link replaces any previous one for this booking |
| Booking requested (whole-room/whole-lodge) | Booker | "Booking request submitted" | details, "we'll be in touch" |
| Booking approved by admin | Booker | "Booking approved — please pay" | details, payment link |
| Booking declined by admin | Booker | "Booking could not be approved" | reason, contact info |
| Booking cancelled by self | Booker | "Booking cancelled" | refund amount, the rule explanation, when the money lands |
| Booking cancelled by admin | Booker | "Your booking has been cancelled" | reason, refund amount, the rule explanation or override reason, when the money lands |
| Payment succeeded | Booker | "Payment received" | receipt |
| Refund processed | Booker | "Refund processed" | amount, ETA |
| New booking (whole-room/lodge) | All admins | "New booking request — {lodge}" | details, approve/decline link |

Template ownership: rendered server-side; transactional provider
(Resend or Postmark) for delivery.

**Every booker-facing email goes to `Booking.contact_email`** — including
for member bookings. There is no separate member email, because there
are no member records; the address given at booking time is the only
contact the system has. See §7.0.

#### Admin-initiated cancellations

When an admin cancels on a booker's behalf, the booker never saw the
refund preview from §4.4 — so the cancellation email is the *first* place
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
- **Comprehensive.** Every state change, every admin edit, every
  cancellation.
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

Plus data derived from or referencing them:

| Field | Table | Notes |
|---|---|---|
| `confirmation_token_hash` | Booking | pseudonymous; still usable as a bearer token if the database leaks (§11.7) |
| `actor_identifier` | BookingEvent | contains `contact_email` for guest-initiated actions |
| `diff_snapshot` | BookingEvent | **may contain old/new values of any changed field** — see the rule below |

#### Admin / staff personal information

| Field | Table | Notes |
|---|---|---|
| `email`, `name` | AdminUser | |
| `password_hash` | AdminUser | argon2 or bcrypt |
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
| `notes` | RoomAvailability | admin | Operational; rarely personal |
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
| `booking_mode`, `party_size`, `start_date`, `end_date` | Booking | travel patterns, group composition |
| `applied` override + `applies_to_member_tiers` | pricing_snapshot | that a booking was member-targeted |

#### Explicitly NOT stored

Recorded so that well-meaning additions do not erode this position.

- **No card data** — the payment processor handles it entirely (PCI scope
  reduction)
- **No IP addresses or user agents** (§11.6)
- **No dates of birth, no guest postal address** — the lodge address is
  the only address held
- **No children's details** — `party_size` is a count only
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

- **Include** changes to `status`, `start_date`, `end_date`, `party_size`,
  `booking_mode`, `is_member_booking`, `member_work_party_credits`,
  pricing and discount totals, `flat_rate_override` — the business facts
  an event is about.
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

### 11.3 BunkAssignment (deferred)

Modeled. **Booking insertion does not populate `BunkAssignment` rows.**
When bunks are interchangeable, a `per_bunk` booking just consumes
"one slot" from `room.capacity` for the date range. No specific bunk
is assigned.

If bunk individuality is introduced (named bunks), `BunkAssignment`
becomes populated and `RoomAvailability` may need to become
`BunkAvailability`.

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
| **Database compromise** | The token is stored hashed, so a dump yields hashes — still usable as bearer tokens. This is the primary exposure and it is *not* fully mitigated. Rotation (§3.9) is the practical remedy: re-send the link, and the old token dies. |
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

Note this does **not** materially reduce the primary exposure: a
database compromise exposes every live token regardless of whether the
logs are redacted. Closing the log path is about removing a *second*,
smaller and much more common vector — not about making the token
secure.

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
| **Contents if compromised** | Logs with tokens already stripped | All PII and every live token hash |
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

Children same price as adults. No child-pricing logic. `party_size` is
total. The booking form has a single "Party size" field, not separate
adults/children fields.

### 11.10 Cancellation lifecycle (decided)

See §4.4 for the full lifecycle. Summary of decisions:

| Dimension | Decision |
|---|---|
| **Who can cancel** | Both booker (self-service via unique URL) and admin |
| **Self-service mode** | Immediate and final; no admin gate |
| **Refund timing** | Automatic on cancellation (stub in v1); admin can correct afterward |
| **Refund granularity** | Single refund per cancellation; corrections via appending new `Payment` rows |
| **Deadline** | Up to and including check-in day (`start_date`); mid-stay early departure out of scope |
| **Reversal** | Allowed; original `BookingCancellation` preserved, `BookingEvent` appended |
| **Re-booking** | Always allowed; cancelled dates released back to `available` |

These choices keep the model simple while allowing admin override as the
catch-all for exceptional cases.

---

## 12. What was deliberately *not* transferred from riparide

For reference, concepts from riparide that were considered and rejected:

| Concept | Reason rejected |
|---|---|
| Conflated `users` table for members and guests | We split: members external, guests in-line on booking |
| STI listing hierarchy (`Accommodation` / `Experience` / etc.) | We use proper hierarchy (Lodge → Room → Bunk) |
| Double-entry accounting (`accounting_*` tables) | Stripe's reports are sufficient |
| In-app messaging (`conversations`, `messages`) | Email only for v1 |
| Marketplace features (hosts, host payouts, ratings) | N/A — single owner (the club) |
| `assignments` (internal use-of-property workflow) | Out of scope for v1 |
| `change_requests` as separate workflow | v1: cancel + rebook; admin can edit bookings with audit |

---

## 13. Source mapping (reference)

The following riparide tables were studied as concept reference. Listed
here for traceability.

- `listings`, `listings/accommodation.rb` → Lodge, Room (concept)
- `availabilities`, `availabilities/status.rb` → RoomAvailability
- `bookings`, `bookings/status.rb` → Booking + state machine
- `long_stay_discounts`, `promotional_discounts` → MemberDiscount (concept)
- `cancellation_policies/*`, `bookings/cancellation.rb` → BookingCancellation
- `line_items/*` → LineItem
- `versions` (PaperTrail) → BookingEvent (domain-specific audit;
  *not* implemented with PaperTrail — see `03-stack.md` §4.3)
- `change_requests` → consider for v2
- `bookings_guests` → contact fields inlined on Booking
- `users` → split: external Member (compat layer, v2) + Guest inlined