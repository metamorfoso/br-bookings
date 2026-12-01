# Project Status

**Last updated:** 2026-11-30  
**Scope:** High-level implementation status and next work. See `01-domain-model.md` for the domain, `03-stack.md` for the stack, and `TODO.md` for detailed decisions and open items.

## Current status

The **domain model layer is complete**: the roomless v1 schema, models, validations, associations, enums, AASM booking state machine, append-only audit trail, versioned snapshot readers, reference seeds, and model tests are implemented.

The **service layer is partially built**. Target resolution, bed allocation, and pricing are implemented: the requested mix of bed kinds is resolved, allocated, priced by the three-layer engine, and written as `BedAssignment` rows under a lodge-scoped lock. The **cancellation services are not yet built**, and there is no public booking flow, admin UI, or transactional email.

A booking records **what was requested**: `booking_kind` (the kind of booking), `lodge_id` (where), and a mix of `BookingBedRequest` rows — which bed kinds and how many of each. `lodge_id` is an input rather than a derived field, and the allocator fulfils the requested mix exactly rather than choosing kinds by capacity (domain §11.19, §11.21). **The code now matches the domain model.**

Current verification: **291 tests / 801 assertions** (148 model, 143 service), RuboCop clean, Zeitwerk clean, Brakeman clean, the schema builds successfully from a fresh database, and the full parallel suite is **stable** (three consecutive green runs — the libpq GSSAPI crash is fixed). `bin/bundler-audit` still reports 9 pre-existing advisories (puma 8.0.2, net-ssh 7.3.8; the Critical/High Rails advisories were cleared by the 8.1.4.1 upgrade) — see `05-service-layer-plan.md`.

## Completed

- Architecture and domain decisions, including removal of rooms from v1
- Rails application foundation and deployment configuration
- Roomless schema: lodges own beds; closures cover a lodge or individual bed
- Domain models and booking state machine
- Append-only `BookingEvent` audit trail with PII-safe diffs
- Versioned pricing, discount, and cancellation snapshot readers
- Idempotent accommodation, member-discount, and cancellation-rule seeds
- Model test suite and static-analysis checks
- Booking target reframed to `booking_kind` + `lodge_id` + `BookingBedRequest`
- **Service layer: target resolution and bed allocation** — the policy gate, the
  allocation rule (exact mix, smallest-capacity-first within a kind, refusal
  rather than substitution), the capacity check, and the lodge-scoped
  advisory lock around the check-and-write (domain §4.4–§4.6, §11.16)
- **Whole-lodge availability** — a whole-lodge booking is refused unless every
  active bed is free (`WholeLodgeUnavailable`), rather than booking a closed
  bed or colliding with the unique index
- **Inactive lodges refused** — the policy gate also checks `Lodge#active`
  (the soft-delete toggle), so a deactivated lodge cannot be booked even if
  its policy row is still active
- **Bed hold lifecycle** — assignments written on submit, released on
  cancel / abandon / decline, with a `beds_released` audit event
- **Concurrency guarantee** — two bookings racing for the last bed: the
  lodge-scoped lock serialises them, one wins, the other is refused with a
  domain error rather than a `RecordNotUnique`
- **Service layer: pricing engine** — `Pricing::TableResolver`,
  `Pricing::DiscountResolver`, `Pricing::OverrideResolver`,
  `Pricing::Calculator`, `Pricing::SnapshotBuilder` and
  `Pricing::LineItemBuilder`, with `BookingPricer` as the single writer.
  Base → member tier → stacked overrides, half-up per-night rounding,
  frozen `pricing_snapshot` / `discount_snapshot` validated against their
  versioned readers, one line item per night, and one `status_changed`
  audit event carrying the three totals (domain §3.7, §3.8, §3.12, §3.14,
  §6.1, §6.2)
- **Pricing decisions D1–D8** — overrides stack in precedence order (D1);
  a zero- or nil-credit member gets 0% via `non_member` (D2); the check-in
  date selects the table and tier while overrides apply per night (D3);
  flat-rate pricing is deferred with `FlatRateUnsupported` (D4); one line
  item per night (D5); `target.id` is the lodge id (D6); pricing reuses the
  `status_changed` audit event with the snapshot blobs excluded from its
  diff (D7); all arithmetic is `BigDecimal` with half-up per-night rounding
  (D8)
- **Pricing runs at submit** — `BookingSubmitter` allocates, prices, then
  transitions inside the lodge-lock transaction; a pricing failure rolls
  back the bed hold and leaves the booking in `draft` with no trace
- Demo lodge seed: a worked example with a bed mix, a rate card, and a policy

## Next work

1. **Cancellation services** — resolve policy rules, compute refunds, write the cancellation snapshot.
2. **Admin UI** — ActiveAdmin registrations for lodges, beds, policies, pricing, closures, bookings, and the approval queue.
3. **Public booking flow** — availability, booking, confirmation, access-link, and cancellation pages.
4. **Transactional email** — implement the transactional email surface defined in the domain model.
5. **Launch readiness** — privacy policy, retention periods, provider decisions, and operational procedures.

## Not started

- Cancellation services
- Admin UI
- Public booking UI
- Transactional email
- Privacy and retention implementation
- Production deployment validation

## Known limitations

- `Booking#submit` still does not reserve beds by itself. `BookingSubmitter` owns
  the allocation and fires the transition; the model has no dependency on
  `app/services`. Callers must go through the service.
- `Booking#cancel!` / `abandon!` / `decline!` still do not release beds by
  themselves. `BookingReleaser` owns the release; calling the AASM event
  directly moves the status but leaves the assignments behind.
- **Nothing yet writes `BookingBedRequest` rows** — the booking-creation path
  does not exist yet. The service layer reads the request; something upstream
  must create the booking and its request rows, and enforce that `bed_count`
  equals the sum of those rows (domain §3.9a).
- **The 24-hour hold window is set but nothing lapses it.** `AbandonPendingPaymentJob`
  (domain §4.4) does not exist, so a `pending_payment` booking holds its beds
  indefinitely.
- **Flat-rate overrides are not priced.** `BookingPricer` refuses a booking
  with `flat_rate_override` set (`FlatRateUnsupported`); the admin slice
  must decide what `nights[]` and discounts mean before it is supported
  (decision D4).
- **A priced booking cannot be re-priced.** `BookingPricer` refuses a booking
  that already carries a snapshot or is no longer `draft`; re-pricing is the
  unresolved §11.18.5 question.
- **A submit now requires a price list.** `BookingSubmitter` prices before
  transitioning, so a lodge with a policy but no usable `PricingTable` (or
  no `non_member` tier) is refused with a pricing error rather than
  submitting unpriced.
- **Admin approval does not start the hold window.** `Booking#approve` moves a
  whole-lodge request from `pending_admin_approval` to `pending_payment` but
  leaves `pending_expires_at` nil; the admin flow must set it when that slice
  is built (domain §4.4).
- **`bin/bundler-audit` still has 9 pre-existing advisories** — 7 in `puma`
  (8.0.2 → 8.0.3) and 2 in `net-ssh` (7.3.8 → 7.3.10, via the deploy
  toolchain). The Critical/High Rails advisories were cleared by upgrading
  Rails to 8.1.4.1. Patch bumps remain — see `05-service-layer-plan.md`.
  Unrelated to the service layer.
- ActiveAdmin and `scenic` are selected but not installed; they belong to later
  implementation slices. `with_advisory_lock` is now installed.

