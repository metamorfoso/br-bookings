# Project Status

**Last updated:** 2026-11-08  
**Scope:** High-level implementation status and next work. See `01-domain-model.md` for the domain, `03-stack.md` for the stack, and `TODO.md` for detailed decisions and open items.

## Current status

The **domain model layer is complete**: the roomless v1 schema, models, validations, associations, enums, AASM booking state machine, append-only audit trail, versioned snapshot readers, reference seeds, and model tests are implemented.

The **service layer is partially built**. Target resolution and bed allocation are implemented: the requested mix of bed kinds is resolved, allocated, and written as `BedAssignment` rows under a lodge-scoped lock. The **pricing and cancellation services are not yet built**, and there is no public booking flow, admin UI, or transactional email.

A booking records **what was requested**: `booking_kind` (the kind of booking), `lodge_id` (where), and a mix of `BookingBedRequest` rows — which bed kinds and how many of each. `lodge_id` is an input rather than a derived field, and the allocator fulfils the requested mix exactly rather than choosing kinds by capacity (domain §11.19, §11.21). **The code now matches the domain model.**

Current verification: **204 tests / 550 assertions** (146 model, 58 service), RuboCop clean, Zeitwerk clean, Brakeman clean, and the schema builds successfully from a fresh database. **The full parallel test run is intermittent** — see `05-service-layer-plan.md` for the open problem and the workaround.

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
- **Bed hold lifecycle** — assignments written on submit, released on
  cancel / abandon / decline, with a `beds_released` audit event
- Demo lodge seed: a worked example with a bed mix, a rate card, and a policy

## Next work

1. **Pricing services** — resolve pricing tables, discounts, and overrides; write frozen snapshots. The demo lodge's rate card is seeded and ready.
2. **Cancellation services** — resolve policy rules, compute refunds, write the cancellation snapshot.
3. **Admin UI** — ActiveAdmin registrations for lodges, beds, policies, pricing, closures, bookings, and the approval queue.
4. **Public booking flow** — availability, booking, confirmation, access-link, and cancellation pages.
5. **Transactional email** — implement the transactional email surface defined in the domain model.
6. **Launch readiness** — privacy policy, retention periods, provider decisions, and operational procedures.

## Not started

- Pricing and cancellation services
- Admin UI
- Public booking UI
- Transactional email
- Privacy and retention implementation
- Production deployment validation

## Known limitations

- `Booking#submit` still does not reserve beds by itself. `BookingSubmitter` owns
  the allocation and fires the transition; the model has no dependency on
  `app/services`. Callers must go through the service.
- **Nothing yet writes `BookingBedRequest` rows** — the booking-creation path
  does not exist yet. The service layer reads the request; something upstream
  must create the booking and its request rows.
- **The 24-hour hold window is set but nothing lapses it.** `AbandonPendingPaymentJob`
  (domain §4.4) does not exist, so a `pending_payment` booking holds its beds
  indefinitely.
- **The full parallel test suite is intermittent.** A native `pg` segfault in
  `connect_start` occurs under some runs; the service and model suites pass
  reliably on their own and together. See `05-service-layer-plan.md`.
- ActiveAdmin and `scenic` are selected but not installed; they belong to later
  implementation slices. `with_advisory_lock` is now installed.

