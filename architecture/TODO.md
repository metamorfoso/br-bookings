# Architecture — Progress Tracker

Tracks decisions made and work remaining across the architecture docs.

**Last updated:** after implementing the payments slice

---

## Status summary

| Area | State |
|---|---|
| Domain model | **Implemented** — roomless bed-centric model; 19 entities in the roomless schema, 8 open items (§11.17) |
| Service layer | **Implemented** — target resolution, bed allocation, pricing, draft discard, cancellation, booking creation, hold expiry, the public booking flow, and the stub payments seam are built; Stripe, provider refunds, admin UI, and email are not |
| Operations / logging / access | **Draft** — 4 open items (§9) |
| Stack decision | **Decided** — Rails 8.1 + Ruby 3.4 + Postgres + Kamal (`03-stack.md`) |
| Privacy policy | **Not started** — required before launch |
| Retention schedule | **Draft** — periods identified, values undecided |

**Docs:**
- `STATUS.md` — brief high-level status and next-work summary
- `01-domain-model.md` — entities, state machines, snapshots, auth model, PII inventory, decisions log (§11)
- `02-operations.md` — logging, access control, backups, secrets, deployment
- `03-stack.md` — application stack: framework, runtime, DB, deployment tooling, entity mapping
- `05-service-layer-plan.md` — the allocation slice: what was built, what was decided, and the open test-suite problem
- `06-pricing-services-plan.md` — the pricing slice: the three-layer engine, snapshots, line items, and decisions D1–D8
- `07-cancellation-services-plan.md` — the cancellation slice: draft discard, policy resolution, refunds, snapshots, and decisions D1–D13
- `08-booking-creation-plan.md` — the booking-creation slice: draft creation, the request rows, the `bed_count` invariant, and the 24-hour hold expiry on submit and approval (built)
- `09-public-booking-flow-plan.md` — the public flow: availability, live quote, guarded submit, access link, cancellation, Hotwire, token redaction, and rate limits (built; D7 and the tokenless confirmation page superseded by `10-payments-plan.md`)
- `10-payments-plan.md` — the payment seam: `Payments::Capture`, the stub processor, the tokenless payment screen, the token-bearing confirmation page, one-charge enforcement, and redirect-log redaction (built)
- `13-admin-ui-workflow-plan.md`: the admin workflow and UI design: the daily loop, approval queue, manual payments, cancellation overrides, link re-send, safe edits, configuration CRUD, availability calendar, and the phased implementation plan (proposed)

---

## Completed

### Discovery

- [x] Reviewed legacy `riparide` Rails codebase as domain reference
      (118 tables; concepts extracted, structure deliberately not copied)
- [x] Established key architectural constraints: web-accessible, stubbed
      payments, member vs. guest flexibility, member privileges by tier,
      NZ law compliance, self-hosted VPS, no vendor lock-in
- [x] Confirmed scale: 2–5 lodges now, dozens later; no hard bottleneck

### Domain model

- [x] `Lodge → Bed` hierarchy, with `kind` and explicit
      `capacity` on the bed (§3.4, §3.5)
- [x] **Beds are the unit of inventory; targets are the unit of pricing**
      — every target (bed / lodge) resolves to a set of beds, and
      occupancy is recorded uniformly at that level (§11.12)
- [x] **Price basis follows the selected target, not the arithmetic** —
      filling a lodge by accident does not change the price (§11.13)
- [x] **`Policy` entity on Lodge** — the admin decides which
      targets are offered; availability is decided separately (§3.6a)
- [x] **Rooms removed from v1** — the club operates self-serve on
      arrival, so the booking does not name a room; a lodge holds a flat
      pool of beds and the guest books a count (§3.4, §11.14). Rooms may
      return; what would change is recorded in §3.4.
- [x] **`BedAssignment` promoted from deferred to core** — the occupancy
      record, with a unique constraint on `(bed_id, night_date)` (§3.10)
- [x] **Bed allocation** — each requested kind and count is fulfilled
      exactly (§4.6)
- [x] **A bed is booked whole**; pricing is per bed, not per person.
      There is no party-size field or capacity check (§11.15)
- [x] `RoomAvailability` replaced by `LodgeClosure` — admin-blocked dates
      only; whole lodge or specific beds; pricing specials belong to
      `PricingOverride` (§3.6)
- [x] No per-user accounts — shared member credential, email identifies
      the booking owner (§7.0)
- [x] Unique emailed link for booking access; token rotation on re-send
      (§3.9, §11.4)
- [x] Availability as per-bed-per-night data rows, not a rules engine;
      the unique constraint prevents double-booking (§3.10)
- [x] Pricing as three layers: `PricingTable` → `MemberDiscount` →
      `PricingOverride` (§3.7, §3.8, §3.14)
- [x] Cancellation as a configurable rules engine with admin override
      (§3.15, §4.4)
- [x] Append-only audit trail via `BookingEvent` (§9, §13)
- [x] Snapshot fields capture rule IDs, descriptions, and computed figures
      at booking time (§6)
- [x] Email surface enumerated (§8)

### Domain model layer

Built per `04-implementation-plan.md`.

- [x] **Schema** — 18 roomless entities in 8 migrations, UUID primary
      keys with `gen_random_uuid()` defaults, `pgcrypto` enabled,
      `decimal(10,2)` money, `jsonb` snapshots (plan Phase 1)
- [x] **Append-only audit trail at the database level** — `fx`-managed
      function and trigger blocking `UPDATE`/`DELETE` on `booking_events`;
      verified against both the app role and raw SQL (plan Phase 1, step 7)
- [x] **Models** — 19 models with validations, associations, and
      integer-backed Rails enums; `Bed.kind` stays a string with an
      inclusion validation; the `Policy.target_kind`/`scope_kind`
      discriminator pairs stay strings because they are discriminators,
      not value vocabularies (plan Phase 2)
- [x] **Booking target reframed** — `booking_kind` + `lodge_id` +
      `bed_count` record what was requested; `target_kind`/`target_id`
      are retired, and `lodge_id` is an input rather than a derived
      field (domain §11.19). **Applied in code** by migration
      `20251122000001_refactor_booking_target_to_booking_kind`.
- [x] **The request names the bed kinds** — a booking's request is a mix
      of kinds and counts, held in `booking_bed_requests` rows; the
      allocator fulfils that mix exactly or explains why it cannot
      (domain §3.9a, §11.21). **Applied in code** by the same
      migration.
- [x] **Rooms removed from the implementation** — `Room` and `RoomClosure`
      are gone; `Bed` belongs directly to `Lodge`, and `LodgeClosure`
      covers either the whole lodge or one bed (domain §3.4, §3.6)
- [x] **Booking state machine** — AASM with 7 states and 10 events,
      `whiny_persistence: true`, every transition appending a
      `BookingEvent` (plan Phase 2)
- [x] **Audit diff rule** — PII fields record a SHA-256 fingerprint and
      never their value; business fields record old and new (plan Phase 2,
      domain §10.2)
- [x] **Token rotation** — SHA-256 hash stored, raw token returned once,
      previous link invalidated immediately, `link_resent` event appended
      (domain §3.9, §11.4)
- [x] **Snapshot value objects** — versioned readers behind a dispatcher;
      an unregistered version raises loudly rather than yielding `nil`
      fields; amounts parse as decimals from string payloads (plan Phase 3)
- [x] **Seeds** — 2 accommodation types, 7 member discount tiers
      (non-overlapping ranges, `non_member` = `[0,0)`, `RM30` from 1), 3
      cancellation policy rules; idempotent, and shared with the test
      suite so tests exercise the rows a fresh deployment would have
      (plan Phase 4)
- [x] **Tests** — 134 model tests covering the diff rule, append-only
      enforcement, state machine legality, token rotation, rule-model
      specificity ordering, and snapshot shape validation (plan Phase 5)
- [x] **Verification** — `db:prepare` + stable `db:schema:dump`,
  `db:schema:load` round-trip preserving the trigger, `bin/rails test`
  green, `bin/rubocop` (omakase) clean, `bin/rails zeitwerk:check`
  clean

### Service layer

Built per `05-service-layer-plan.md`. This slice covers target resolution
and bed allocation only.

- [x] **Availability is defined in one place** — `Availability::BedAvailability`
      is the single definition of "free": no `BedAssignment` for that bed
      and date, and no `LodgeClosure` covering it (domain §4.5)
- [x] **Target resolution** — `TargetResolver` applies the `Policy` gate
      (`allows_bed_target` / `allows_whole_target`, honouring `active`,
      `valid_from` and `valid_to`) and refuses an inactive lodge
      (`Lodge#active` is the soft-delete toggle), then turns the request
      into groups: one per `BookingBedRequest` row for a bed-kind booking,
      every active bed for a whole-lodge one (domain §3.1, §3.9a, §4.5)
- [x] **Bed allocation** — for each request row, that many free beds **of
      that kind**, smallest capacity first **within** a kind, with a
      deterministic tiebreak (domain §4.6, §11.16)
- [x] **Refusal, not substitution** — a kind that cannot be fulfilled
      raises `BedRequestUnfulfillable` carrying the kind and both counts;
      the count is never quietly reduced and a bed of another kind is never
      substituted (domain §4.6, §11.21)
- [x] **No capacity check** — the booking is for beds, not people. The
      member's request is fulfilled exactly or refused for availability,
      with no separate party count (domain §4.6, §11.15)
- [x] **Lodge-scoped lock** — `with_advisory_lock!("lodge:<id>",
      transaction: true)`, taken inside the transaction so it runs on the
      same connection as the reads and the writes. The lock serialises; the
      availability check produces the error; the unique index on
      `(bed_id, night_date)` remains the correctness guarantee (domain §4.5)
- [x] **Bed hold lifecycle** — assignments written on submit and deleted on
      cancel / abandon / decline, with a `beds_released` audit event
      (domain §4.4)
- [x] **Ordering** — allocation runs *before* the state transition, so a
      refused booking stays in `draft` with no assignments and no
      `requested` event
- [x] **Model stays clean** — the model has no dependency on `app/services`.
      `BookingSubmitter` and `BookingReleaser` own the sequencing
- [x] **Domain error hierarchy** — `BookingServiceError` and its subclasses
      are the first domain errors in the app
- [x] **Demo lodge seed** — a worked example with a bed mix (two bunks, two
      doubles of differing capacity, a triple), a rate card with both
      bases, and a policy permitting both products
- [x] **Tests** — 64 service tests covering the availability rules, the
      policy gate, the allocation rule and its refusals, the capacity
      check, the hold lifecycle, and the ordering guarantee
- [x] **Whole-lodge availability** — a whole-lodge booking is refused
      unless **every** active bed is free, with `WholeLodgeUnavailable`;
      previously it could book a closed bed or raise `RecordNotUnique`
      against a held one
- [x] **Concurrency test** — two threads racing for the last bed at one
      lodge: one succeeds, the other gets a domain error rather than a
      `RecordNotUnique`. A second, deterministic test holds the lodge lock
      on a separate connection and proves the submission waits for it
      (verified to fail when the lock is bypassed)
- [x] **Full parallel suite is intermittent** — a native SIGSEGV inside
      libpq's GSSAPI path (macOS Kerberos, during `connect_start`) under
      some full-suite runs. Root cause found: libpq attempts GSSAPI
      negotiation for the TCP host `localhost` and the macOS Kerberos
      implementation crashes; `pg` 1.7.0 is the latest release, so no gem
      upgrade fixes it.
      **Fix applied: `gssencmode: disable` in the `default:` block of
      `config/database.yml`** (all environments — production connects over
      a Unix socket and uses role auth, so the setting is inert there).
      Verified with six consecutive green full-suite runs. See
      `05-service-layer-plan.md` for the bisect evidence.

### Pricing services

Built per `06-pricing-services-plan.md`.

- [x] **Pure three-layer calculator** — `Pricing::Calculator` applies the
      base rate, the member tier percentage, then every matching override
      in precedence order, and writes nothing (domain §3.7, §3.8, §3.14)
- [x] **Table resolution** — `Policy.pricing_table_id` pin is
      authoritative; otherwise lodge-scoped tables beat accommodation-type
      tables, newer `valid_from` beats older, and a table lacking the basis
      falls through to the next candidate. No table means not bookable,
      never a zero price (domain §3.6a, §3.7)
- [x] **Discount resolution** — guests ignore claimed credits and receive
      `non_member` at 0%; members resolve by the half-open credit range
      with lodge/type specificity; zero or nil credits are 0% (D2)
- [x] **Override resolution** — active rows overlapping the stay, scoped to
      the lodge/type, filtered by price basis and member tier in Ruby, and
      stacked by priority → scope specificity → recency (D1). Overrides
      apply per night by their own date range (D3)
- [x] **Rounding** — `BigDecimal` throughout; half-up to cents per night;
      totals are the sums of the rounded nights (D8)
- [x] **Frozen snapshots** — `pricing_snapshot` and `discount_snapshot`
      written once at submit, round-tripped through the versioned readers
      before save; string amounts preserved (domain §6.1, §6.2)
- [x] **Line items** — one per night, `bed_charge` / `lodge_charge`,
      derived from the snapshot, with `sum(amount) == total` (D5)
- [x] **Audit** — one `status_changed` event carrying `base_price`,
      `discount_amount` and `total`; snapshot blobs excluded from the
      diff (D7)
- [x] **Submit ordering** — allocate → price → transition inside the
      lodge-lock transaction; a pricing failure rolls back the assignments
      and leaves the booking in `draft` with no `requested` event
- [x] **Guards** — `BookingNotPriceable`, `AlreadyPriced` and
      `FlatRateUnsupported` (D4); no schema change
- [x] **Tests** — 81 new tests (resolvers, calculator, pricer, submitter
      integration, model diff exclusion); full suite 291 runs / 801
      assertions, green

### Cancellation services and draft discard

Built per `07-cancellation-services-plan.md`.

- [x] **Draft discard** — `DraftDiscarder` hard-deletes a clean draft with
      one PII-free application-log line and no audit, cancellation, or
      payment row. `draft` is no longer a cancellable state
      (domain §4.3, §4.7)
- [x] **Audit boundary** — draft edits and draft token rotation write no
      `BookingEvent`; the trail starts at `requested`. `BookingPricer`
      writes its pricing `status_changed` event explicitly so the D7
      totals survive the change
- [x] **Policy resolution** — `Cancellation::PolicyResolver` matches by
      cancellation date, lodge, accommodation type, day range, validity,
      and specificity, and reports `matched_via` (domain §3.15)
- [x] **Refund computation** — `Cancellation::RefundCalculator` and
      `Cancellation::Preview` compute the Pacific/Auckland day count and
      the refund percentage/amount with `BigDecimal` half-up rounding.
      Pending bookings have nothing to refund; confirmed bookings require
      a succeeded charge (domain §4.7)
- [x] **Frozen snapshot** — `Cancellation::SnapshotBuilder` writes the
      §6.3 shape with `none` / `not_applicable` for “no rule” / “no
      payment” and round-trips through the versioned reader
- [x] **Cancellation writer** — `BookingCanceller` creates the
      `BookingCancellation`, stub refund `Payment`, bed release, status
      transition, and audit events in one transaction. Admin overrides
      require a reason; a stale preview is refused (domain §4.7)
- [x] **Actor attribution** — `Booking#with_audit_actor` records the admin
      id on every cancellation event; self-service stays guest/member
- [x] **Races** — the canceller takes the booking row lock; draft discard
      and submit share the lodge lock, with the submitter re-checking
      `draft?` after acquiring it
- [x] **Tests** — 90 new tests (resolvers, refund calculator, preview,
      snapshot builder, canceller, draft discard, cancellation and
      discard/submit races); full suite 384 runs / 1021 assertions, green

### Booking creation and hold expiry

Built per `08-booking-creation-plan.md`.

- [x] **Draft creation** — `BookingCreator` normalises the requested mix,
      derives `price_basis`, `bed_count`, and `requires_admin_approval`,
      mints the confirmation token, and saves the booking with its
      `BookingBedRequest` rows in one write. `#build` returns the unsaved
      form record (domain §3.9, §3.9a, §11.19, §11.21)
- [x] **Intake rules** — duplicate kinds sum, string counts parse, and zero,
      negative, fractional, or unknown requests raise `InvalidBedRequest`.
      Empty mixes raise `EmptyBedRequest`; whole-lodge bookings take no
      requests and use the active bed count (decisions D4–D5)
- [x] **Guards** — the policy gate runs before the row exists, and an
      accommodation type the lodge does not offer is refused (D9–D10)
- [x] **No draft audit** — creation writes no `BookingEvent`; the trail
      still starts at `requested`, so `DraftDiscarder` accepts the draft (D8)
- [x] **Hold window on approval** — `Booking#approve` sets
      `pending_expires_at` 24 hours out in the same update (D13)
- [x] **Hold expiry sweep** — `AbandonStaleHolds` locks each expired
      `pending_payment` booking, re-checks under the lock, releases the
      beds, and records `status_changed` + `beds_released` as
      `system`/`abandon_pending_payment` (D11–D12)
- [x] **Recurring schedule** — hourly `AbandonPendingPaymentJob` in
      `config/recurring.yml` (production only)
- [x] **Tests** — creation, normalisation, guards, submit/approve and draft
      discard integration, model hooks, sweep idempotency, and the job;
      full suite 420 runs / 1175 assertions, green

### Public booking flow

Built per `09-public-booking-flow-plan.md`.

- [x] **Hotwire foundation** — `turbo-rails`, `stimulus-rails`, and
      `importmap-rails` installed with no Node or bundler; Turbo Drive for
      navigation, HTTP Turbo Streams for the summary region, and Stimulus
      for debounce and the whole-lodge toggle
- [x] **Availability** — active lodge list, date-range validation (past,
      reversed, over 60 nights), `Public::LodgeAvailability` as a read-only
      presenter over `Availability::BedAvailability`, and an initial
      server-rendered quote
- [x] **Live quote** — `Pricing::Quote` and `Calculator#bed_count` price the
      requested mix without allocating; `POST /bookings/review` writes
      nothing and returns a Turbo Stream summary or the no-JS review page
- [x] **Guarded submit** — `BookingSubmitter#expected_total` compares the
      locked total with the quoted total, raises `PriceChanged`, and rolls
      back the assignments, snapshot, line items, and event. A handled
      failure discards the clean draft and streams the new summary
- [x] **Confirmation and access** — tokenless `GET /bookings/confirmation`
      backed by the session, bearer `GET /bookings/:token`, truthful status
      copy that never claims a payment was taken
- [x] **Self-service cancellation** — preview and form on the access page,
      token in the body, `expected_refund_amount` staleness guard,
      post-cancel redirect to the tokenless confirmation
- [x] **Security** — shared member credential with a 12-hour session,
      `filtered_path` token redaction, `no-store`/`no-referrer` headers,
      no Turbo prefetch on the access link, and per-action rate limits
- [x] **Tests** — quote, submitter guard, availability presenter, form
      object, availability/quote/flow/cancellation integration, and token
      redaction; full suite 479 runs / 1446 assertions, green

### Payments seam

Built per `10-payments-plan.md`.

- [x] **Processor seam** — `Payments::Capture` is the only writer of
      succeeded charge `Payment` rows and the only payment caller of
      `Booking#confirm!`; `Payments::StubProcessor` is synchronous and
      side-effect free; a future provider returns the same
      `Payments::Result`
- [x] **Payment-first flow** — a bed submit redirects to the tokenless
      payment screen (token in the session and form body), and payment
      success redirects to the bearer-token access page, now the
      confirmation page. A whole-lodge request still goes to the access
      page for approval
- [x] **One charge per booking** — `Booking#with_lock` and state/expiry
      guards serialise payment against the hold sweep; a partial unique
      index on `(booking_id) WHERE kind = 0 AND status = 1` is the database
      backstop; a second capture returns the first charge
- [x] **Audit ordering** — `payment_succeeded` (with payment id, amount
      string, and external id) is recorded before the `confirmed`
      transition; an admin capture is attributed to the admin
- [x] **Token redaction** — the request path filter leaves the static
      booking routes alone, and a redirect log filter rebuilds the event
      for both log subscribers so absolute and relative
      `/bookings/<token>` locations log as `/bookings/[FILTERED]`
- [x] **Configuration** — `PAYMENT_PROCESSOR=stub` in development and test;
      the stub screen and endpoint are absent in production
- [x] **Tests** — processor, capture success/idempotency/state guards/
      expiry/actor attribution, row-lock and sweep/payment races, payment
      and confirmation integration, model validation and the unique index,
      and end-to-end redirect-log redaction; full suite 513 runs / 1655
      assertions, green
- [ ] **Next:** Stripe hosted checkout and webhooks, provider refunds,
      payment/receipt emails

### Stack

- [x] **Rails 8.1 (LTS line) + Ruby 3.4 + PostgreSQL** — decided; see
      `03-stack.md`
      - Rationale: Rails 8 ships a complete deployment story
        (`rails new` generates Dockerfile, `config/deploy.yml`, Kamal,
        Solid Queue, Thruster), and ActiveAdmin + AASM match the
        domain's admin surface and state machine
      - `03-stack.md` §2 records the comparison against Django,
        SvelteKit+TS, and Phoenix
- [x] **Gem set** — AASM 6.0, Solid Queue 1.1, `fx` 0.12
  (booking_events immutability trigger), Propshaft, Kamal 2.12, and
  `with_advisory_lock` 7.6 are installed. ActiveAdmin 3.5 and `scenic`
  1.9 remain selected for their later implementation slices.
- [x] **Explicitly excluded** — GraphQL, Action Cable, Redis/Sidekiq,
      Devise, `acts_as_paranoid`, PaperTrail, Shrine, error trackers,
      JS runtime in the image (stack doc §8)
- [x] **Container, not bare metal** — resolves ops §9 item 10
- [x] **Solid Queue in-Puma** — no second service, no Redis
- [x] **Audit trail** — custom `BookingEvent` + `fx` DB trigger; not
      PaperTrail (domain §9 shape does not map onto versioning)
- [x] **Auth** — no Devise; shared env credential + session +
      hashed bearer token (domain §7)
- [x] **Token placement** — path for the view route
      (`GET /bookings/{token}`), request body for the cancel POST
      (`POST /bookings/cancel`). Query string rejected — would force
      abandoning `$uri` in nginx; path sub-segment rejected — would
      not match the existing redaction rule (domain §7.3, stack
      §6.2/§6.5)
- [x] **Rails path filter middleware** — required because Rails'
      `filtered_path` filters the query string, not the path
      (stack §6.2)

### Privacy

- [x] No IP address or user agent capture (§11.6)
- [x] PII inventory across all entities (§10.1)
- [x] Plaintext contact fields, protected by access control not column
      encryption (§11.8, ops §4.3)
- [x] Bearer-token exposure paths and mitigations (§11.7)
- [x] Audit-trail diff rule — keep PII out of `diff_snapshot` (§10.2)
- [x] Erasure tractability designed around the diff rule (§10.4)
- [x] Explicit "not stored" list recorded to prevent erosion (§10.1)

### Operations

- [x] Lightweight logging: local files over SSH, no shipping (§3.1)
- [x] Token redaction at nginx layer, before any shipping (§3.3)
- [x] Privilege separation via forced-command SSH key, no hosted log
      platform needed (§3.4)
- [x] Postgres roles, incl. `REVOKE UPDATE, DELETE` on `booking_events`
      (§4.2)
- [x] Encrypted backups, bounded retention, restore testing (§6)
- [x] Secrets handling — `/etc/bookings/bookings.env`, mode 0600 (§5)
- [x] Zero-downtime deploy via Kamal; expand/contract migrations (§8)

---

## Open items

### Blocking

- [ ] **Retention periods** — contact details, audit trail, free text
      - Constraint: free text must not outlive the contact details it
        describes; audit trail retention justified on its own terms
      - Financial records already settled: 7 years (IRD)

### Needed before launch

- [x] **Upgrade Rails 8.1.4 → 8.1.4.1 for security fixes** — `bin/bundler-audit`
      reported **50 pre-existing findings** (1 Critical: GHSA-f3w6-w445-fwh9
      arbitrary file write/read in Active Storage; 4 High; plus the
      rails-html-sanitizer 1.7.1 issue). `bundle update rails` → 8.1.4.1
      cleared **41** of them, including all the Critical/High Rails ones.
      Done — suite, RuboCop, Zeitwerk, Brakeman all green
      - Note: pre-existing, not introduced by any slice
- [x] **Clear the remaining 9 bundler-audit advisories** — 7 in `puma`
      (8.0.2 → 8.1.4) and 2 in `net-ssh` (7.3.8 → 7.3.10; pulled in by
      kamal/net-scp/net-sftp/sshkit). `bin/bundler-audit` now reports no
      vulnerabilities
      - Note: pre-existing, not introduced by any slice
      - Fix: `bundle update puma net-ssh`
- [x] **Fix the Brakeman runtime check** — `bin/ci` was also red because the
      `bin/brakeman` wrapper demanded 8.1.1, which then flagged
      CVE-2026-132825 (Ruby 3.4.12 RCE). Bumped brakeman 8.1.0 → 8.1.1 and
      Ruby 3.4.12 → 3.4.13. Full `bin/ci` now green
      - Note: `.ruby-version`, `Dockerfile`, and README setup updated to match
- [ ] **Privacy policy** — club as controller, processors (host, email
      provider, payment provider), categories of personal information,
      rights of access and correction, retention periods
      - Note: must disclose that the email provider receives booking
        details and the bearer token on every booking email
- [ ] **VPS provider + data residency** — NZ availability, disk
      encryption, processor disclosure
      - Note: must support Docker (Kamal requires it)
- [ ] **Email provider** — retention of message content matters (tokens)
      - Decided: Amazon SES v2 in `ap-southeast-2`; transport, probe, retry
        job and deploy config are in place (`docs/deployment.md`)
      - Left: domain verification, IAM key, sandbox exit, `MAILER_FROM`,
        and `APP_HOST`
- [x] **Storage location for lodge photos** — **object storage**
      (Active Storage + S3-compatible), not local disk (stack doc §4.10)

### Public booking UX follow-ups

- [ ] **Price summary breakdown** — return to this. The current summary
      shows only base price and total, which are identical without a
      discount. Decide whether to show per-night lines, the night-type
      rate, member/special discounts, and any fees before the total.
- [ ] **Unavailable-date recovery** — future feature. When a lodge has no
      beds for the chosen range, suggest nearby free dates or other lodges
      instead of only "Try another date range."

### Operations decisions

- [ ] **Who gets log access?** — if developer-only, the forced-command
      wrapper in ops §3.4 may be unnecessary complexity
- [x] **Container or bare metal?** — **container**, via Kamal (Rails 8's
      generated Dockerfile and Kamal assume Docker; stack doc §5.1)
- [ ] **Admin roster and count** — determines whether `AdminUser` needs
      more than `super_admin`, and how seriously to treat access control
      - Note: no longer affects the stack — ActiveAdmin serves both
        technical and non-technical admins
- [ ] **Log retention period** — currently 30 days proposed; confirm
      - Note: container logs need an exact retention mechanism, not just
        Docker's size-based rotation (stack doc §5.6)

### Policy / process (no code needed)

- [ ] **Free-text guidance** — what admins and bookers are told about
      writing sensitive details into `special_notes` / `explanation`
- [ ] **Children's data** — confirm only the adult's contact is recorded,
      never children's; state explicitly in the model
- [ ] **Erasure workflow** — operational procedure for a data-deletion
      request, including admin-run steps
- [ ] **Breach notification process** — who does what, and when

---

## Deferred to v2

Recorded in `01-domain-model.md` §11 with implementation sketches where
relevant.

- [ ] External member DB integration (`MemberProvider` interface)
      — replaces honour-system credits with verified lookup
- [ ] Club-made bookings (admin books on someone's behalf, then shares
      the link) — needs `created_by_admin_id` + link recipient handling
- [ ] Companion links (share a booking, both links stay live) — needs a
      real `BookingLink` entity with a `can_cancel` flag
- [ ] Named beds ("quiet end", "near heater") — now only a `label` on
      `Bed`; no schema change needed, but a member-facing "pick your
      bed" flow would need allocation to be member-driven (§3.5)
- [ ] Partial / staged refunds; mid-stay early departure
- [ ] Hosted log platform (Grafana/Loki, Better Stack) — escape hatch if
      the forced-command SSH wrapper proves too fiddly
- [ ] Error tracking (Sentry) — requires URL scrubbing + privacy-policy
      mention
- [ ] Log alerting, multi-host deploy, read replica

---

## Suggested next steps

1. ~~**Ruby 3.4 / Rails 8.1 toolchain upgrade**~~ — **done**: Ruby 3.4.12,
   Bundler 2.6.9, Rails 8.1.4, PostgreSQL 17.11 (stack doc §3.2)
2. ~~**Generate the application**~~ — **done**: `rails new` in the repo
   root, with Solid Queue/Cache, Kamal, Thruster, Propshaft, Dockerfile
   and Active Storage generated (stack doc §10 step 2)
3. ~~**Schema / migrations**~~ — **done**: 19 roomless entities, UUID
   keys, enums, jsonb snapshots, 9 migrations, `fx`-managed append-only
   trigger on `booking_events` (stack doc §10 step 3; plan
   `04-implementation-plan.md` Phase 1)
4. ~~**Domain model layer**~~ — **done**: 19 models with validations,
   associations, enums, the AASM state machine, the audit trail with the
   PII-excluding diff rule, and versioned snapshot value objects
   (plan Phase 2–3). 146 model tests green.
5. ~~**Service layer** — pricing calculator, target resolver, bed allocator,
   cancellation resolver. The `Booking#submit` transition is a marked
   seam: it moves the state graph and records the event, but does not yet
   write `BedAssignment` rows, so a booking in `pending_payment` does not
   actually hold beds.
   — **done**: the target resolver, bed allocator, and `BookingSubmitter`
   are built; pricing and cancellation are now built too.
6. ~~**Target resolution and bed allocation** — the piece with the most
   new mechanics and the least prior art (§4.5–§4.6). The request model
   is settled: `booking_kind` + `lodge_id` + a mix of
   `booking_bed_requests` rows (§3.9a, §11.21).
   — **done**: see the Service layer section above.
7. ~~**Pricing services** — the three-layer computation (base price from
   `PricingTable` → member tier discount → `PricingOverride`s) and the
   frozen snapshot writers (domain §3.7, §3.8, §6). The demo lodge's rate
   card is seeded and waiting. The `Policy.pricing_table_id` override, the
   fall-through when the most specific table lacks a cell for the basis,
   and the `applies_to_member_tiers` filtering are all still unimplemented.~~
   — **done**: see the Pricing services section above and
   `06-pricing-services-plan.md`.
8. ~~**Cancellation services** — resolve the policy rule, compute the
   refund, write the cancellation snapshot, and release the beds (domain
   §3.15, §4.7).~~
   — **done**: see the Cancellation services section above and
   `07-cancellation-services-plan.md`.
9. ~~**Booking creation and hold expiry** — draft creation, request rows,
   `bed_count`, and the 24-hour sweep.~~
   — **done**: see the Booking creation section above and
   `08-booking-creation-plan.md`.
10. **Admin UI design** — done in `13-admin-ui-workflow-plan.md`:
    the workflow, screens, services, guardrails, decisions, and a phased
    implementation plan (Phase 0-5). The per-bed first slice is built
    through Phase 3 plus policies, rate tables, and the price checker.
    Whole lodge is off in every policy. Remaining: member discounts,
    pricing overrides, cancellation rules, refund tracking, and hardening.
    The admin is a custom surface on the existing Hotwire stack instead of
    ActiveAdmin (asset pipeline incompatibility, and booking writes are
    service-backed anyway); `03-stack.md` §4.11 is superseded where it
    conflicts.
11. **Email templates** — §8 enumerates ten transactional emails
12. **Privacy policy** — must exist before launch

---

## Open questions from the model

Things the domain model deliberately left undecided, for reference.

| # | Question | Where |
|---|---|---|
| 1 | Does the club need to share a booking with a companion, both links live? | §11.4 |
| 2 | Does the club need structured dietary / accessibility fields? | §10.1 |
| 3 | What are the actual work-party credit tiers beyond the seeded defaults? | §3.14 |
| 4 | Should member tier discounts vary by night-type? | §3.14 |
| 5 | Is a flat-per-stay price wanted ("one price for a weekend")? | §11.17 |
| 6 | Should `Bed.kind` become an admin-editable lookup table? | §11.17 |
| 7 | Does a double bed need a different rate from a bunk? | §11.17 |
| 8 | Should the member be able to choose specific beds, rather than a count? | §3.5 |
| 9 | Should admins be able to designate whole-lodge-only and individual-bed-only booking periods? | §11.17 |
