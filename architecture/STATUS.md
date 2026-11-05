# Project Status

**Last updated:** 2026-11-05  
**Scope:** High-level implementation status and next work. See `01-domain-model.md` for the domain, `03-stack.md` for the stack, and `TODO.md` for detailed decisions and open items.

## Current status

The **domain model layer is complete**: the roomless v1 schema, models, validations, associations, enums, AASM booking state machine, append-only audit trail, versioned snapshot readers, reference seeds, and model tests are implemented.

The **application layer is not yet built**. There is no public booking flow, admin UI, transactional email, or service layer.

Current verification: **134 tests / 393 assertions**, RuboCop clean, Zeitwerk clean, and the schema builds successfully from a fresh database.

## Completed

- Architecture and domain decisions, including removal of rooms from v1
- Rails application foundation and deployment configuration
- Roomless schema: lodges own beds; closures cover a lodge or individual bed
- Domain models and booking state machine
- Append-only `BookingEvent` audit trail with PII-safe diffs
- Versioned pricing, discount, and cancellation snapshot readers
- Idempotent accommodation, member-discount, and cancellation-rule seeds
- Model test suite and static-analysis checks

## Next work

1. **Target resolution and bed allocation** — create `BedAssignment` rows transactionally when a booking enters a pending state.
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
- ActiveAdmin, `with_advisory_lock`, and `scenic` are selected but not installed; they belong to later implementation slices.
