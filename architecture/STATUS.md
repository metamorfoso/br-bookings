# Project Status

**Last updated:** 2026-11-06  
**Scope:** High-level implementation status and next work. See `01-domain-model.md` for the domain, `03-stack.md` for the stack, and `TODO.md` for detailed decisions and open items.

## Current status

The **domain model layer is complete**: the roomless v1 schema, models, validations, associations, enums, AASM booking state machine, append-only audit trail, versioned snapshot readers, reference seeds, and model tests are implemented.

The **application layer is not yet built**. There is no public booking flow, admin UI, transactional email, or service layer.

A booking records **what was requested**: `booking_kind` (the kind of booking), `lodge_id` (where), and a mix of `BookingBedRequest` rows — which bed kinds and how many of each. `lodge_id` is an input rather than a derived field, and the allocator will fulfil the requested mix exactly rather than choosing kinds by capacity (domain §11.19, §11.21). **The code now matches the domain model.**

Current verification: **146 tests / 425 assertions**, RuboCop clean, Zeitwerk clean, Brakeman clean, and the schema builds successfully from a fresh database.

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

## Next work

1. **Target resolution and bed allocation** — create `BedAssignment` rows transactionally when a booking enters a pending state, fulfilling the requested mix of bed kinds.
2. **Pricing and cancellation services** — resolve policies, pricing tables, discounts, and overrides; write frozen snapshots.
3. **Admin UI** — ActiveAdmin registrations for lodges, beds, policies, pricing, closures, bookings, and the approval queue.
4. **Public booking flow** — availability, booking, confirmation, access-link, and cancellation pages.
5. **Transactional email** — implement the transactional email surface defined in the domain model.
6. **Launch readiness** — privacy policy, retention periods, provider decisions, and operational procedures.

## Not started

- Service layer
- Admin UI
- Public booking UI
- Transactional email
- Privacy and retention implementation
- Production deployment validation

## Known limitations

- `Booking#submit` changes state and records an audit event but does not yet reserve beds.
- Nothing yet writes `BookingBedRequest` rows or reads them; the request is recorded by the model and validated, but the booking-creation path does not exist yet.
- ActiveAdmin, `with_advisory_lock`, and `scenic` are selected but not installed; they belong to later implementation slices.
