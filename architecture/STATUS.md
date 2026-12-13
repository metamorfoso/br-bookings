# Project Status

**Last updated:** 2026-12-04

**Scope:** High-level implementation status and next work. See `01-domain-model.md` for the domain, `03-stack.md` for the stack, and `TODO.md` for detailed decisions and open items.

## Current status

The **domain model layer is complete**: the roomless v1 schema, models, validations, associations, enums, AASM booking state machine, append-only audit trail, versioned snapshot readers, reference seeds, and model tests are implemented.

The **service layer is built for allocation, pricing, cancellation, and booking creation**. A cancellation resolves the policy rule, computes the refund, writes the frozen snapshot and a stub refund `Payment`, releases the beds, and records the audit trail in one transaction. Drafts are discarded rather than cancelled, and the audit trail starts at `requested`. `BookingCreator` turns a validated intake into a draft `Booking` and its `BookingBedRequest` rows, and an hourly sweep abandons `pending_payment` holds once their 24-hour window lapses. The **public booking flow is built**: lodge list, availability, live server-priced quote, guarded submit, access link, and self-service cancellation. The **payments seam is built** (`10-payments-plan.md`): a bed submit lands on a tokenless payment screen, `Payments::Capture` writes the one succeeded charge and confirms the booking under a row lock, and the bearer-token access page is now the confirmation page. The stub is development/test only; Stripe, refunds through a provider, and payment emails are still to come. **The admin UI is in progress** (`13-admin-ui-workflow-plan.md`): the per-bed first slice is built through booking actions, closures, inventory, policies, rate tables, and the price checker. The **Amazon SES delivery path is configured** (ActionMailer `:ses_v2`, Solid Queue, credentials and a probe); the email templates are still to come.

A booking records **what was requested**: `booking_kind` (the kind of booking), `lodge_id` (where), and a mix of `BookingBedRequest` rows — which bed kinds and how many of each. `lodge_id` is an input, not a derived field, and the allocator fulfils the requested mix exactly rather than choosing kinds by capacity (domain §11.19, §11.21). **The code now matches the domain model.**

Current verification: **642 tests / 2315 assertions**, RuboCop clean, Zeitwerk clean, Brakeman 0 warnings (`bundle exec`; the `bin/brakeman` wrapper's `--ensure-latest` check is separately red because 8.1.0 is behind 8.1.1), the schema builds successfully from a fresh database, and the full parallel suite is **stable** (three consecutive green runs — the libpq GSSAPI crash is fixed). `bin/bundler-audit` reports **no vulnerabilities** (puma 8.1.4, net-ssh 7.3.10, brakeman 8.1.1) and Ruby is 3.4.13 (CVE-2026-132825), so the full `bin/ci` gate is green.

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
- **Service layer: cancellation services** — `Cancellation::PolicyResolver`,
  `Cancellation::RefundCalculator`, `Cancellation::Preview`,
  `Cancellation::SnapshotBuilder`, and `BookingCanceller`. The rule is
  resolved by date, lodge, accommodation type, and specificity; the refund
  is computed in Pacific/Auckland and frozen into the §6.3 snapshot; a stub
  refund `Payment` is written only for a confirmed booking with a succeeded
  charge; beds are released and the booking transitions in one transaction
  (domain §3.11, §3.15, §4.7, §6.3)
- **Draft discard** — `DraftDiscarder` hard-deletes a clean draft with one
  PII-free application-log line and no audit or cancellation row. `draft`
  was removed from the `cancel` transition; the audit trail starts at
  `requested`, and `BookingPricer` now writes its own `status_changed` event
  explicitly (decisions D1–D2 in `07-cancellation-services-plan.md`)
- **Actor attribution** — `Booking#with_audit_actor` makes admin
  cancellations record the admin id on `cancelled`, `beds_released`, and
  `refund_processed` events
- **Booking creation** — `BookingCreator` builds a draft `Booking` and its
  `BookingBedRequest` rows in one save, with an explicit `price_basis`, the
  `bed_count` invariant enforced at the write, a confirmation token minted
  once, and the policy gate applied before the row exists. Bed requests are
  normalised and duplicates summed; whole-lodge bookings take the active bed
  count and no request rows (domain §3.9, §3.9a, §4.2, §4.5, §11.19, §11.21)
- **Hold expiry** — `AbandonStaleHolds` (hourly via
  `AbandonPendingPaymentJob`) abandons a `pending_payment` booking past its
  window, releases its beds, and attributes the events to
  `system`/`abandon_pending_payment`. `Booking#approve` now starts the same
  24-hour window, so approved whole-lodge requests also lapse (domain §4.4)
- **Public booking flow** — lodge list, date-validated availability page,
  read-only `Pricing::Quote` (with `Calculator#bed_count`), debounced
  Turbo Stream quote, `BookingSubmitter#expected_total` price guard,
  tokenless confirmation with the access link, bearer-token access page,
  and self-service cancellation. The submit path discards a clean draft on
  every handled failure, so the member stays on the form with no orphan
  row. The booking is for beds only; `party_size` is removed from the
  schema, the form, the allocator and the pricing snapshot. Token
  redaction, `no-store`/`no-referrer` headers, rate limits, and the shared
  member credential are in place (`09-public-booking-flow-plan.md`)

- **Payments seam** — `Payments::Capture` is the single writer of succeeded
  charges and the only payment caller of `Booking#confirm!`; the stub and a
  future hosted provider share the same recording path. One succeeded charge
  per booking is enforced by a partial unique index and an idempotent service
  guard. The tokenless payment screen, stub pay endpoint, token-bearing
  confirmation page, payment audit events, and redirect-log token redaction
  are in place (`10-payments-plan.md`)
- **Payments next** — Stripe hosted checkout and webhooks, provider refunds,
  and payment/receipt emails

## Next work

1. **Stripe and refunds** — hosted checkout, webhook signature verification,
   provider refunds, and the deferred late-charge policy.
2. **Payment and receipt emails** — payment received, refund processed, and
   the access link delivery.
3. **Admin UI**: in progress per `13-admin-ui-workflow-plan.md`. The
   per-bed first slice is built: admin auth, dashboard, booking console and
   actions, audit, availability calendar, day sheet, closures, lodge and bed
   inventory, policies, rate tables, and the price checker. Remaining:
   member discount tiers, pricing overrides, cancellation rules, refund
   owed/sent tracking, and hardening.
4. **Transactional email** — implement the transactional email surface defined in the domain model.
5. **Launch readiness** — privacy policy, retention periods, provider decisions, and operational procedures.

## Not started

- Stripe hosted checkout, webhooks, and provider refunds
- Payment and receipt emails
- Admin UI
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
- **Cancelling through `BookingReleaser#cancel!` bypasses the cancellation
  record.** Production callers must use `BookingCanceller`, which writes the
  `BookingCancellation`, refund `Payment`, snapshot, and audit events.
- **Cancellation reversal and refund correction are not built.** Reversing a
  cancellation, re-writing beds, and correcting a refund are a later admin
  slice (decision D13 in `07-cancellation-services-plan.md`). Until then a
  reversed booking still carries its original cancellation row and cannot be
  cancelled again.
- **A draft discard is log-only.** The row is deleted and the only trace is
  one application-log line; there is no durable answer to "what happened to
  this draft?" beyond the log retention window.
- **Submit retry and discard now live in the public form.** `BookingCreator`
  still writes a draft and the caller submits it; `Public::BookingForm`
  discards the clean draft on a handled failure, so no orphan row is left
  (follow-up 6 in `08-booking-creation-plan.md` closed by the public flow).
- **The public flow has a stub payment but no real provider, email, or
  admin approval UI.** A `pending_payment` hold can be paid through the
  development/test stub; Stripe, provider refunds, receipt emails, and the
  admin approval queue are later slices (`10-payments-plan.md` §2, §14).
  The access link is shown once and not sent.
- **Double-submit protection is cheap, not durable.** A session nonce plus
  the lodge lock and rate limit make a true concurrent replay unlikely, but
  a durable idempotency key is follow-up F1.
- **The hold sweep and payment confirmation are serialised.** The sweep and
  `Payments::Capture` both take the booking row lock and re-check the state,
  so only one can win (decision D11 in `08-booking-creation-plan.md`,
  `10-payments-plan.md` §7).
- **`requires_admin_approval` is recorded but not authoritative.**
  `BookingCreator` derives it from `booking_kind`, while `BookingSubmitter`
  still routes on `booking_kind`. The submitter must switch to the flag when
  an admin override lands (decision D6 in `08-booking-creation-plan.md`).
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
- **`bin/ci` is green.** The 9 bundler-audit advisories are cleared (puma
  8.0.2 → 8.1.4, net-ssh 7.3.8 → 7.3.10) and Ruby moved 3.4.12 → 3.4.13 for
  CVE-2026-132825, which Brakeman 8.1.1 flags as a high-confidence RCE in the
  runtime.
- ActiveAdmin and `scenic` are selected but not installed; they belong to later
  implementation slices. `with_advisory_lock` is now installed.

