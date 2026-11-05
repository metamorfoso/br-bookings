# Architecture — Progress Tracker

Tracks decisions made and work remaining across the architecture docs.

**Last updated:** after the roomless v1 model implementation

---

## Status summary

| Area | State |
|---|---|
| Domain model | **Implemented** — roomless bed-centric model; 19 entities in the roomless schema, 8 open items (§11.17) |
| Operations / logging / access | **Draft** — 4 open items (§9) |
| Stack decision | **Decided** — Rails 8.1 + Ruby 3.4 + Postgres + Kamal (`03-stack.md`) |
| Privacy policy | **Not started** — required before launch |
| Retention schedule | **Draft** — periods identified, values undecided |

**Docs:**
- `STATUS.md` — brief high-level status and next-work summary
- `01-domain-model.md` — entities, state machines, snapshots, auth model, PII inventory, decisions log (§11)
- `02-operations.md` — logging, access control, backups, secrets, deployment
- `03-stack.md` — application stack: framework, runtime, DB, deployment tooling, entity mapping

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
- [x] **Bed allocation** — ascending capacity, taken until the party is
      accommodated (§4.6)
- [x] **A bed is booked whole**; pricing is per bed, not per person;
      `party_size` is people and is a capacity constraint (§11.15)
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
      (booking_events immutability trigger), Propshaft, and Kamal 2.12 are
      installed. ActiveAdmin 3.5, `with_advisory_lock` 7.6, and `scenic`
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

- [ ] **Privacy policy** — club as controller, processors (host, email
      provider, payment provider), categories of personal information,
      rights of access and correction, retention periods
      - Note: must disclose that the email provider receives booking
        details and the bearer token on every booking email
- [ ] **VPS provider + data residency** — NZ availability, disk
      encryption, processor disclosure
      - Note: must support Docker (Kamal requires it)
- [ ] **Email provider** — retention of message content matters (tokens)
      - Note: Rails Action Mailer supports Resend or Postmark
- [x] **Storage location for lodge photos** — **object storage**
      (Active Storage + S3-compatible), not local disk (stack doc §4.10)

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
5. **Service layer** — pricing calculator, target resolver, bed allocator,
   cancellation resolver. The `Booking#submit` transition is a marked
   seam: it moves the state graph and records the event, but does not yet
   write `BedAssignment` rows, so a booking in `pending_payment` does not
   actually hold beds.
6. **Target resolution and bed allocation** — the piece with the most
   new mechanics and the least prior art (§4.5–§4.6). The request model
   is settled: `booking_kind` + `lodge_id` + a mix of
   `booking_bed_requests` rows (§3.9a, §11.21).
7. **Admin UI design** — ActiveAdmin registrations; the workflows the
   model implies (`Policy`, `Bed`, availability calendar, pricing
   editors, approval queue) — stack doc §4.11
8. **Email templates** — §8 enumerates ten transactional emails
9. **Privacy policy** — must exist before launch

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
