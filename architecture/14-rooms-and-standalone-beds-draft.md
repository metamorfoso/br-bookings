# Draft: rooms alongside standalone beds

**Status:** Draft for review. Amends `01-domain-model.md`; does not replace it.

**Goal:** a lodge can hold both individually bookable beds and bookable
rooms. A room is one bookable unit with its own price. The beds inside a
room are not modelled at all: no bed rows, no bed count, no capacity, no
per-bed assignment. A room booking records only which room was booked.

This reverses the "rooms are not part of v1" decision (§3.4, §11.14) in a
narrower shape than the old room model. The old model put beds inside
rooms; this one keeps rooms and beds as sibling inventory units.

---

## 1. Core model

A lodge owns two kinds of bookable unit:

| Unit | Table | Bookable as | Price basis | Occupancy row |
|---|---|---|---|---|
| Standalone bed | `beds` | a requested mix of bed kinds | `bed` | `BedAssignment` |
| Room | `rooms` | one named room | `room` | `RoomAssignment` |

A lodge may have *n* rooms and *m* standalone beds at the same time. The
two pools are independent apart from sharing the lodge.

`Bed` does **not** gain `room_id`. Beds in `beds` are standalone inventory,
the bunks and doubles the club already sells by kind. A room's internal
sleeping arrangements are an operational detail and never enter the
booking data.

Whole-lodge booking remains a third product, selecting every active
standalone bed **and** every active room at the lodge.

The three booking kinds are therefore:

| `booking_kind` | Selects | `price_basis` |
|---|---|---|
| `bed` | a mix of standalone beds by kind | `bed` |
| `room` | one named room | `room` |
| `lodge` | every active standalone bed and every active room | `lodge` |

---

## 2. Entities

### 2.1 Room (new)

A named, individually bookable room belonging to a lodge.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `lodge_id` | FK → Lodge | not null |
| `name` | string | non-empty, e.g. "Bunk room 1", "Family room"; unique within a lodge |
| `active` | bool | default true; soft-delete / stop-selling toggle |
| `created_at`, `updated_at` | datetime | |

Index on `(lodge_id, active)`, unique index on `(lodge_id, name)`.

**No bed count, no capacity, no nested beds.** The room is opaque to the
booking model. Admins who want more context put it in the name.

This follows the two confirmed requirements: "room with 4 beds" is not
recorded, and pricing attaches to the room, not to a collection of beds
inside it.

### 2.2 Bed (unchanged in shape)

`Bed` stays lodge-owned. **No `room_id` column is added.** A bed row is a
standalone bookable bed, not a bed inside a room. The existing `kind`,
`label`, `capacity`, and `active` fields keep their meaning.

In admin and public copy the lodge's `beds` are described as standalone
beds or bunks, to distinguish them from rooms. The schema name stays
`beds`.

### 2.3 Lodge

Adds `has_many :rooms`.

Derived quantities become:

| Derived quantity | Meaning |
|---|---|
| `standalone_beds_total` | count of active standalone beds (`beds_total` today) |
| `people_capacity` | sum of standalone bed capacities |
| `bookable_units_total` | active standalone beds + active rooms |

`people_capacity` remains a bed-only number because a room has no
modelled capacity. Admin views should report rooms and standalone beds
as separate counts rather than folding rooms into `people_capacity`.

`Lodge#active_beds` and `Lodge#active_rooms` are the two pools whole-lodge
resolution draws from.

### 2.4 Booking

Adds `room_id` (FK → Room, nullable) and widens two enums:

| Field | Values |
|---|---|
| `booking_kind` | `bed` \| `room` \| `lodge` |
| `price_basis` | `bed` \| `room` \| `lodge` |

`bookings.room_id` is required when `booking_kind = "room"` and null for
`bed` and `lodge` bookings. When present, `room.lodge_id` must equal
`booking.lodge_id`. `lodge_id` stays required for every booking, including
room bookings, because it is the lock key, the policy scope, and the
admin filter.

A room booking has:

- no `BookingBedRequest` rows;
- `bed_count = 0`, because it asks for no standalone beds;
- one request unit, the named room, recorded by `room_id`.

A whole-lodge booking has:

- no `BookingBedRequest` rows, as today;
- `room_id = nil`; the rooms it takes are recorded in `RoomAssignment`
  rows, not in a single column, because there may be many.

`target_changed` audit diffs gain `room_id`. A draft may move between
products before submit; after submit, changing the booked room is a
`target_changed` event exactly like moving a booking between lodges.

### 2.5 BookingCreator

Gains a `room:` parameter (or `room_id:`). Product rules:

| `booking_kind` | Inputs required | Refused inputs |
|---|---|---|
| `bed` | `requests` mix | `room` |
| `room` | `room` belonging to the lodge, active | `requests` |
| `lodge` | none | `room`, `requests` |

`PRICE_BASES` gains `"room" => "room"`. `requires_admin_approval` stays
false for room bookings; rooms, like beds, are self-service. Whole-lodge
remains the only approval route.

`room_id` and `bed_count = 0` are written at creation and frozen.

### 2.6 RoomAssignment (new)

The occupancy record for rooms, parallel to `BedAssignment`.

| Field | Type | Notes |
|---|---|---|
| `id` | UUID | |
| `booking_id` | FK → Booking | not null |
| `room_id` | FK → Room | not null |
| `night_date` | date | not null |

Unique index on `(room_id, night_date)`. Indexes on `(booking_id)` and
`(room_id, night_date)`.

A room booking for seven nights writes seven rows. A whole-lodge booking
writes one row per active room per night, plus its `BedAssignment` rows
for every active standalone bed.

**Why a second table instead of generalising `BedAssignment`.** A
polymorphic `(unit_kind, unit_id)` assignment table loses foreign keys
and per-unit uniqueness at the database layer. Two narrow tables keep the
structural double-booking guarantee:
`(bed_id, night_date)` unique on `BedAssignment`, `(room_id, night_date)`
unique on `RoomAssignment`. A whole-lodge booking participates in both,
so a concurrent room booking and whole-lodge booking collide on the same
room unique index.

### 2.7 LodgeClosure

Adds `room_id` (FK → Room, nullable). A closure now covers one of three
targets:

| `bed_id` | `room_id` | Meaning |
|---|---|---|
| null | null | whole lodge: every bed and every room |
| set | null | one standalone bed |
| null | set | one room |

A check constraint refuses both columns set. A closure's `room_id` must
belong to `lodge_id`, mirroring the existing bed-lodge validation.

Uniqueness is enforced per target shape:

- unique `(lodge_id, bed_id, date)` where `bed_id IS NOT NULL`;
- unique `(lodge_id, room_id, date)` where `room_id IS NOT NULL`;
- unique `(lodge_id, date)` where `bed_id IS NULL AND room_id IS NULL`.

The partial index for whole-lodge nights is adjusted so it does not
exclude a room-only closure.

A whole-lodge closure covers both pools. A room closure makes that room
unavailable; it does not affect the standalone beds.

### 2.8 Policy

`Policy` stays lodge-scoped. It gains one boolean switch:

| Field | Type | Notes |
|---|---|---|
| `allows_room_target` | bool | default false, not null; may named rooms at this lodge be booked? |
| `allows_bed_target` | bool | unchanged |
| `allows_whole_target` | bool | unchanged |

This gives the lodge three independent product switches, matching the
three booking kinds. `TargetResolver#permitted_policy!` checks the switch
for the booking's `booking_kind`.

Default false means enabling rooms is an explicit admin action on each
lodge, preserving existing lodge behaviour after migration.

**Why not a room-targeted Policy.** Per-room pricing is already
expressible through room-scoped `PricingTable` and `PricingOverride`
rows, and taking a room out of sale is `Room#active`. A separate room
policy adds a second place to answer "may this room be sold?" without a
requirement that needs it. The polymorphic `target_kind`/`target_id`
columns are kept as they are, so room-targeted policies remain a data
change later if they earn their place.

Accommodation type, cancellation rules, and member discounts keep their
existing lodge/type scoping; they are not widened to rooms in this change.

### 2.9 Pricing

#### Price basis `room`

A room's rate is the price of the room per night. It is never derived
from beds, and there is no room rate versus bed-sum comparison.

`PricingTable` changes:

- `SCOPE_KINDS` gains `"room"`;
- `PRICE_BASES` gains `"room"`;
- specificity becomes `room` 3 > `lodge` 2 > `accommodation_type` 1;
- `cells` may carry a `room` section:

```json
{
  "bed":  { "weekday": 70.00, "saturday": 80.00 },
  "room": { "weekday": 140.00, "saturday": 160.00 },
  "lodge": { "weekday": 600.00, "saturday": 700.00 }
}
```

`PricingOverride` gains `"room"` in `SCOPE_KINDS` with the same
specificity tier, and `applies_to_price_bases` accepts `"room"`.

#### Lookup scope by booking kind

The lookup candidates depend on what is being booked:

| Booking kind / basis | Scope candidates, most specific first |
|---|---|
| `bed` | lodge → accommodation_type |
| `lodge` | lodge → accommodation_type |
| `room` | the booked room → its lodge → accommodation_type |

A room-scoped table prices only that room. It is not a candidate for bed
or whole-lodge bookings at the same lodge. A lodge-scoped table remains
a fallback for room bookings, so an admin can set one room rate card for
the lodge and override individual rooms where needed.

A `Policy.pricing_table_id` pin still wins outright, unchanged. The
policy remains the lodge policy for all three products.

#### Calculation and line items

`room` is a flat per-night unit rate, like `lodge`, not multiplied by
beds. Each night:

```
base = cells["room"][night_type]
```

`LineItem.kind` gains `room_charge`. Line shape: one line per night,
`quantity = 1`, `unit_price` at the room rate.

The member tier discount and stacked overrides apply to the room base
price by the same rules as any other basis.

#### Credit claims on room bookings

Room bookings should support member tier discounts. Reuse
`BookingCreditClaim` with the room treated as one unit:

- a room booking may carry at most one claim;
- that claim's coverage count is `1` (the room itself);
- a room booking with no claim prices at `non_member`.

This is the smallest change that keeps members discounted on rooms
without inventing a second claim model. Renaming `bed_count` to a unit
count is deferred; the model comment should say that for a room booking
the count is the number of rooms, which is always 1.

The existing `credit_claims_cover_bed_count` validation applies its
coverage rule to `booking_kind = "bed"` only, as it already does. Add the
room rule (one claim, count 1). `Pricing::Calculator` coverage guard
extends the same way for `price_basis = "room"`.

### 2.10 PricingSnapshot

Bump the pricing snapshot to version 3 with a reader alongside v1/v2.
Changes:

- `target` gains `room_id` and `room_name` for a room booking;
- whole-lodge `target` gains `room_ids` for the rooms it took;
- `rooms_occupied` records the number of rooms held (1 for a room
  booking, all active rooms for a whole-lodge booking, 0 otherwise);
- `beds_occupied` and `bed_capacities` remain bed-only (`0` and `[]` for
  a room booking);
- `base_price_basis` gains `room_rate`;
- `base_pricing.matched_cell` can read `room.weekday` / `room.*`.

A whole-lodge snapshot now records both `bed_ids` and `room_ids`, so the
frozen record states what the request actually covered.

---

## 3. Availability, resolution, and allocation

### 3.1 What "free" means

A standalone bed is free when no `BedAssignment` holds it and no
`LodgeClosure` covers it (whole lodge or that bed). Unchanged.

A room is free when no `RoomAssignment` holds it and no `LodgeClosure`
covers it (whole lodge or that room).

A whole-lodge request requires every active standalone bed **and** every
active room to be free on every night in the range. One held or closed
unit refuses the whole request.

Add `Availability::RoomAvailability` mirroring `BedAvailability`, or a
small combined facade that queries both. The rule lives in one place so
the public form, quote, submit, and admin availability grid agree.

### 3.2 Target resolution by booking kind

| `booking_kind` | Resolves to |
|---|---|
| `bed` | requested mix of bed kinds, allocated from the lodge's free standalone beds |
| `room` | the named room, checked free |
| `lodge` | every active standalone bed and every active room |

A room booking bypasses bed allocation entirely. The room is known from
the form, so there is no allocation choice or fallback. If the room is
inactive or closed or held, the booking is refused with a room-specific
domain error rather than substituted with another room.

A whole-lodge booking produces both pools: a bed group containing every
active standalone bed, and a room group containing every active room.
Either pool having a conflict refuses the whole request.

### 3.3 Allocation

`BedAllocator` keeps its existing job for standalone beds. Add a
`RoomAllocator` (or a small `InventoryAllocator` dispatching by booking
kind) that:

1. checks the booked room is active and free for every night;
2. writes one `RoomAssignment` row per room per night;
3. for a whole-lodge booking, also writes `RoomAssignment` rows for every
   active room, then delegates the beds to `BedAllocator`.

`BookingSubmitter` still takes one lodge-scoped advisory lock around the
check and write. The lock scope stays `lodge:#{lodge.id}` because room and
bed inventory at the same lodge can contend during a whole-lodge booking.
Room requests at different lodges proceed concurrently.

### 3.4 Hold lifecycle

Room assignments follow the same hold lifecycle as bed assignments:

| Transition | Effect |
|---|---|
| `draft → pending_payment` | rows written; beds and/or room held |
| `draft → pending_admin_approval` | whole-lodge rows written; both pools held |
| any → `cancelled` | rows deleted; units released |
| `pending_payment → abandoned` | rows deleted; units released |
| `pending_payment → confirmed` | rows retained |
| decline | rows deleted; units released |

`BookingReleaser` deletes both `BedAssignment` and `RoomAssignment` rows
for the booking. Audit release events gain `rooms_released` beside the
existing `beds_released`; the old event name is kept for the append-only
trail. A whole-lodge booking records whichever releases actually occurred.

---

## 4. Verification invariants

The schema and services should be checked against these:

1. A `Room` has no `bed_count`, `capacity`, or child bed rows.
2. A `Bed` has no `room_id`; standalone beds and rooms are siblings under
   `Lodge`.
3. A room booking has `booking_kind = "room"`, `price_basis = "room"`,
   non-null `room_id`, null `room_id` on the room's lodge mismatch, and no
   `BookingBedRequest` rows.
4. Two bookings cannot hold the same room on the same night
   (`RoomAssignment` unique index).
5. A whole-lodge booking holding every room and every bed blocks both a
   room booking and a bed booking at that lodge for the same night.
6. A room booking writes one `RoomAssignment` per night and no
   `BedAssignment`.
7. A room rate is read from `cells["room"]`, not summed from bed rates,
   and a room-scoped pricing table does not price a bed or whole-lodge
   booking.
8. A closed room refuses a room booking; a whole-lodge closure refuses
   room and bed bookings; a room closure does not refuse bed bookings.
9. Cancelling or abandoning a room booking deletes its room assignments.
10. An existing bed or whole-lodge booking still prices and behaves as
    before; existing data needs no backfill beyond `allows_room_target`
    defaulting to false and snapshot versioning.

---

## 5. Schema changes

| Change | Detail |
|---|---|
| new table `rooms` | `id`, `lodge_id` FK not null, `name` not null, `active` default true, timestamps; indexes `(lodge_id, active)` and unique `(lodge_id, name)` |
| new table `room_assignments` | `id`, `booking_id` FK, `room_id` FK, `night_date`, timestamps; unique `(room_id, night_date)`, indexes on `booking_id` and `(room_id, night_date)` |
| `bookings` | add nullable `room_id` FK; widen `price_basis` integer enum with `room` (next integer value) |
| `lodge_closures` | add nullable `room_id` FK; check constraint `NOT (bed_id IS NOT NULL AND room_id IS NOT NULL)`; replace/expand unique indexes for the three target shapes |
| `policies` | add `allows_room_target` boolean default false, not null |
| `pricing_tables` | no column change; widen `scope_kind` accepted values; existing `cells` jsonb takes `room` key |
| `pricing_overrides` | no schema change; widen `scope_kind` accepted values |
| `booking_kind` | string column, widen `BOOKING_KINDS` in code |
| `line_items` | widen `kind` enum with `room_charge` |
| `booking_events` | widen `event_type` enum with `rooms_released` |

Existing data: all current beds remain standalone beds; all current
bookings remain `bed` or `lodge`; all existing policies get
`allows_room_target = false`; no backfill creates rooms.

---

## 6. Touch points in the current code

Not an implementation plan, but the areas the change reaches:

- **Models**: new `Room`, `RoomAssignment`; adapt `Lodge`, `Booking`,
  `BookingCreator`, `Policy`, `PricingTable`, `PricingOverride`,
  `LodgeClosure`, `BedAssignment`, `LineItem`, `BookingEvent`,
  `BookingCreditClaim`, and the snapshot readers.
- **Resolution and allocation**: `TargetResolver` (room branch, whole-lodge
  both pools), `BedAllocator` (unchanged for standalone beds), new room
  path, `BookingSubmitter` ordering and transition, `Availability`.
- **Pricing**: `Pricing::TableResolver` (room scope candidates and
  specificity), `OverrideResolver`, `Calculator` (flat room basis),
  `SnapshotBuilder`, `LineItemBuilder`.
- **Lifecycle**: `BookingReleaser`, `BookingCanceller`, `DraftDiscarder`,
  abandonment sweep, admin booking edit paths and audit diffs.
- **Admin UI**: lodge inventory (rooms CRUD beside beds), closures
  targeting room vs bed vs whole lodge, policy form room switch, pricing
  table/override scope and room cell entry, booking console and booking
  creation forms, availability grid and day sheet.
- **Public flow**: lodge inventory list showing room options and
  standalone bed mix separately, availability and quote for rooms,
  booking form room selection, confirmation copy.

---

## 7. Deferred questions

| # | Question | Suggested v1 answer |
|---|---|---|
| 1 | Should a room booking support more than one work-party claim? | No: one claim covering the single room unit. More rooms per booking can come later. |
| 2 | Do rooms need per-room cancellation rules or member discounts? | No: lodge and accommodation-type scoping already applies to room bookings. |
| 3 | Do rooms need a people capacity for admin display? | No: not recorded. Put it in the room name if needed. |
| 4 | Can a booking include both a room and standalone beds in one record? | No: one booking selects one product kind. Separate bookings for a mixed group. |
| 5 | Should `bed_count` be renamed to something product-neutral? | Defer. Document the room and whole-lodge meanings now; rename only if the code starts confusing callers. |
| 6 | Should room booking availability appear in the same grid as beds? | Yes, as separate room and bed sections, not one mixed count. |
