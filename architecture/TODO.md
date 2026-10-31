# Architecture — Progress Tracker

Tracks decisions made and work remaining across the architecture docs.

**Last updated:** during discovery & planning

---

## Status summary

| Area | State |
|---|---|
| Domain model | **Complete** — 17 entities, no open design questions |
| Operations / logging / access | **Draft** — 10 open items (§9) |
| Stack decision | **Decided** — Rails 8.1 + Ruby 3.4 + Postgres + Kamal (`03-stack.md`) |
| Privacy policy | **Not started** — required before launch |
| Retention schedule | **Draft** — periods identified, values undecided |

**Docs:**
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

- [x] `Lodge → Room → Bunk` hierarchy
- [x] Booking modes: `per_bunk` (self-serve), `whole_room` /
      `whole_lodge` (admin approval)
- [x] No per-user accounts — shared member credential, email identifies
      the booking owner (§7.0)
- [x] Unique emailed link for booking access; token rotation on re-send
      (§3.9, §11.4)
- [x] Availability as per-night data rows, not a rules engine; `pending`
      state prevents double-booking (§3.6)
- [x] Pricing as three layers: `PricingTable` → `MemberDiscount` →
      `PricingOverride` (§3.7, §3.8, §3.14)
- [x] Cancellation as a configurable rules engine with admin override
      (§3.15, §4.4)
- [x] Append-only audit trail via `BookingEvent` (§9, §13)
- [x] Snapshot fields capture rule IDs, descriptions, and computed figures
      at booking time (§6)
- [x] Email surface enumerated (§8)

### Stack

- [x] **Rails 8.1 (LTS line) + Ruby 3.4 + PostgreSQL** — decided; see
      `03-stack.md`
      - Rationale: Rails 8 ships a complete deployment story
        (`rails new` generates Dockerfile, `config/deploy.yml`, Kamal,
        Solid Queue, Thruster), and ActiveAdmin + AASM match the
        domain's admin surface and state machine
      - `03-stack.md` §2 records the comparison against Django,
        SvelteKit+TS, and Phoenix
- [x] **Gem set** — ActiveAdmin 3.5, AASM 6.0, Solid Queue 1.1,
      `fx` 0.12 (booking_events immutability trigger),
      `with_advisory_lock` 7.6, `scenic` 1.9, Propshaft, Kamal 2.12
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
- [x] **Storage location for lodge/room photos** — **object storage**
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
- [ ] Named/individual bunks — `BunkAssignment` population; possibly
      `BunkAvailability`
- [ ] Partial / staged refunds; mid-stay early departure
- [ ] Hosted log platform (Grafana/Loki, Better Stack) — escape hatch if
      the forced-command SSH wrapper proves too fiddly
- [ ] Error tracking (Sentry) — requires URL scrubbing + privacy-policy
      mention
- [ ] Log alerting, multi-host deploy, read replica

---

## Suggested next steps

1. **Ruby 3.4 / Rails 8.1 toolchain upgrade** — prerequisite to
   everything; the local toolchain is on Ruby 2.7.6 / Rails 6.1.7
   (both EOL) and cannot run Rails 8.1 (stack doc §3.2)
2. **Retention schedule** — propose specific periods with reasoning
   (self-contained, no dependencies)
3. **Schema / migrations** — first buildable artifact; 17 entities with
   UUID keys, enums, jsonb snapshots (stack doc §10 step 3)
4. **Admin UI design** — ActiveAdmin registrations; the workflows the
   model implies (availability calendar, pricing tables, override
   creation, approval queue) — stack doc §4.11
5. **Email templates** — §8 enumerates ten transactional emails
6. **Privacy policy** — must exist before launch

---

## Open questions from the model

Things the domain model deliberately left undecided, for reference.

| # | Question | Where |
|---|---|---|
| 1 | Are bunks within a room fully interchangeable, or meaningfully different? | §3.5 |
| 2 | Does the club need to share a booking with a companion, both links live? | §11.4 |
| 3 | Does the club need structured dietary / accessibility fields? | §10.1 |
| 4 | What are the actual work-party credit tiers beyond the seeded defaults? | §3.14 |
| 5 | Should member tier discounts vary by night-type? | §3.14 |
| 6 | Is `whole_lodge` priced as sum-of-rooms, flat per-night, or flat per-stay? | §3.7 |
