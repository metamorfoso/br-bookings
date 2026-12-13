# Technical Design — Application Stack

**Status:** Decided
**Companion to:** `01-domain-model.md`, `02-operations.md`

This document records the application stack decision: the framework,
runtime, database, deployment tooling, and the specific libraries chosen
for each part of the domain model.

**Decision:** Rails 8.1 (latest LTS line) + Ruby 3.4 + PostgreSQL,
deployed via Kamal as a container behind nginx, with Solid Queue for
background email delivery.

**Date of decision:** during stack selection
**Supersedes:** nothing. Fills the gap left by `02-operations.md` §9 item 1.

---

## 1. Summary

| Layer | Choice | Version |
|---|---|---|
| Framework | Rails | 8.1.x (LTS line) |
| Language | Ruby | 3.4.x (requires ≥ 3.2.0) |
| Database | PostgreSQL | 16 or 17 |
| Web server | Puma (via Thruster) | bundled with Rails 8 |
| Reverse proxy | nginx | OS package, in front of Thruster |
| Admin UI | ActiveAdmin | 3.5.x |
| State machine | AASM | 6.0.x |
| Background jobs | Solid Queue | 1.1.x |
| DB functions/triggers | `fx` | 0.12.x |
| Advisory locks | `with_advisory_lock` | 7.6.x |
| DB views (optional) | `scenic` | 1.9.x |
| Asset pipeline | Propshaft | 1.3.x |
| HTML over the wire | turbo-rails + stimulus-rails | bundled with Rails 8 |
| JS modules | importmap-rails (no Node) | bundled with Rails 8 |
| Deployment | Kamal | 2.12.x |
| Templates | ERB + Rails mailer | — |
| Tests | Minitest | bundled |
| Lint | rubocop-rails-omakase | bundled |

**Deliberately excluded:** GraphQL, Action Cable, a Hotwire/Turbo-driven
SPA (server-rendered Hotwire is used; see §4.12), Redis/Sidekiq, a JS
runtime in the image, Devise token auth,
`acts_as_paranoid`, PaperTrail, Sentry/Rollbar/Scout, Shrine, Griddler,
Prawn. Rationale in §8.

---

## 2. Why Rails

The decision was made against four candidates: Django, Rails,
SvelteKit+TypeScript, and Phoenix. The deciding factors were not
framework elegance but **operational surface** and **admin-surface fit**.

### 2.1 The admin surface is the largest single body of work

The domain model (§2 of `01-domain-model.md`) implies a substantial
admin interface: availability calendar, pricing table editing, pricing
override creation, member discount tiers, cancellation policy rules,
approval queue, cancellation override, admin lookup by email, and a
booking detail view composed of many panels (pricing, payments,
cancellation, refunds, audit trail).

ActiveAdmin is purpose-built for exactly this shape. The reference
codebase `riparide` (Rails 6.1) contains **80 ActiveAdmin registrations
and ~5,200 lines of admin code**, including a `Booking` resource that
demonstrates the required patterns directly:

- `scope`-based index filters matching a booking state machine
  (`requested`, `payment_pending`, `accepted`, `declined`, `cancelled`)
- `show` pages composed from many `panel` / `attributes_table` blocks
  (Pricing, Payments, Cancellation, Refunds, Audit)
- `action_item` blocks with `if:` guards for approve / decline / cancel /
  resend — the approval queue and link re-send, already solved

The `riparide` code is used as **pattern reference only**. Its structure
is deliberately not copied (see `01-domain-model.md` §12).

### 2.2 The state machine is a solved, proven problem

Domain §4 defines a booking state machine with two variants
(per-bed self-serve; whole-lodge with admin approval),
guards, and auto-transitions (`payment_failed`, `abandoned` timeout,
`completed` after `end_date`).

AASM (6.0) is the established Rails solution and is already in use in
`riparide` with the exact features needed: `whiny_persistence: true`
(fails loudly on an invalid transition), `before`/`after` hooks, and
per-transition guards. There is no equivalent Django library with this
ergonomics.

### 2.3 Rails 8 ships a complete deployment story

This was the decisive factor.

`rails new` in Rails 8.1 generates a working deployment configuration,
not just a web framework. Verified against the actual 8.1.4 generator
templates:

**Generated `config/deploy.yml`** — Kamal configuration with
`proxy: ssl: true` (Let's Encrypt auto-certification), registry
credentials, `env.secret` / `env.clear` separation, and aliases for
`console`, `shell`, `logs`, `dbc`.

**Generated `Dockerfile`** — multi-stage build on `ruby:<version>-slim`,
bootsnap precompile, non-root `rails` user (uid 1000), and
`BUNDLE_DEPLOYMENT=1`.

**Generated `bin/docker-entrypoint`** — database preparation at boot.

**Generated `bin/kamal`** — the remote-management CLI. The complete
command surface available from a development machine:

```
kamal setup              # setup accessories, push env, deploy app
kamal deploy             # deploy
kamal redeploy           # deploy without re-bootstrapping servers
kamal rollback VERSION   # roll back to a previous image
kamal details            # show details about all containers
kamal audit              # show audit log from servers
kamal config             # show combined config (including secrets)
kamal app exec CMD       # run a command inside the app container
kamal app logs -f        # tail app logs from the server
kamal app boot | start | stop | version | images | containers
kamal app live           # set the app to live mode
kamal app maintenance    # set the app to maintenance mode
kamal server exec CMD    # run a command on the server
kamal server bootstrap   # set up Docker on a server
kamal accessory ...      # manage db/redis/search accessories
kamal prune              # prune old application images and containers
kamal registry login|logout
kamal secrets            # secret helpers
kamal docs [SECTION]     # show Kamal configuration documentation
```

`kamal app exec` and `kamal server exec` are the "run on the remote
server from the development machine" capability. `kamal app logs`
satisfies `02-operations.md` §3.1 (log access over SSH).

**Built-in Solid Queue** — `rails new` installs Solid Queue, Solid Cache,
and Solid Cable, generating `bin/jobs`, `config/queue.yml`,
`config/recurring.yml`, and `db/queue_schema.rb`. The default
configuration is `SOLID_QUEUE_IN_PUMA: true`, meaning the job worker runs
**inside the Puma process on the same host**. No second service, no
Redis, no additional secret, no additional backup.

**Built-in Thruster** — HTTP/2 and TLS handling in-process, used as the
container entrypoint.

This is a materially stronger position than Django (needs Django admin
plus separate admin tooling, Kamal bolted on separately), SvelteKit
(builds an admin UI from scratch, two processes, a Node build step), or
Phoenix (no Elixir toolchain present, and LiveView is not needed).

### 2.4 Prior art is directly relevant

The reference codebase `riparide` is a Rails 6.1 application with
PostgreSQL, ActiveAdmin, AASM, `fx`, `scenic`, `with_advisory_lock`,
`bulk_insert`, `paper_trail`, Stripe integration, and transactional mail.
It demonstrates the shape of this class of system working in production
at scale. The lessons are taken; the multi-tenant marketplace
machinery is not.

---

## 3. Version decisions

### 3.1 Rails 8.1 (LTS line)

Rails 8.1.4 is the current release in the 8.1 series (released
2026-09-24). The 8.1 line is the current long-term-support line and is
the version targeted here.

Version constraints and what they imply:

| Rails line | Requires Ruby | Status | Chosen |
|---|---|---|---|
| 8.1.x | ≥ 3.2.0 | Current LTS | **Yes** |
| 8.0.x | ≥ 3.2.0 | Previous, security fixes | Fallback |
| 7.2.x | ≥ 3.1.0 | Older LTS | No |

**Rationale.** 8.1 is the line that ships Solid Queue, Solid Cache,
Kamal, and Thruster as first-class integrated components with generated
configuration. Choosing 8.0 would mean hand-assembling the same
components. Choosing 7.2 would mean the same plus a Ruby upgrade
afterwards.

Rails 8.1 also generates the deployment scaffolding by default
(`kamal init` runs automatically during `rails new` unless
`--skip-kamal` is passed).

### 3.2 Ruby 3.4

Rails 8.1 requires Ruby ≥ 3.2.0. Ruby 3.4 is the current stable release
and is selected.

**The local toolchain is currently behind and must be upgraded first.**
Current state on the development machine:

| Tool | Installed | Required |
|---|---|---|
| Ruby | 2.7.6 (EOL, March 2023) | 3.4.x |
| Rails | 6.1.7 (EOL) | 8.1.x |
| Bundler | 2.2.12 | 2.6+ |

This upgrade is the **first task** in implementation. It is
prerequisite to generating the application and is not optional
work-around-able: Ruby 2.7 cannot run Rails 8.1.

Note that `riparide` is pinned to Rails 6.1 and Ruby 2.7. It remains a
read-only reference; its patterns are re-implemented against Rails 8.1
idioms rather than copied forward.

### 3.3 Gem versions

Pinned at the time of writing:

```ruby
gem "rails", "~> 8.1.4"
gem "pg", "~> 1.7"
gem "puma", "~> 7.0"          # bundled with Rails 8.1
gem "propshaft", "~> 1.3"     # bundled with Rails 8.1
gem "solid_queue", "~> 1.1"   # bundled with Rails 8.1
gem "solid_cache", "~> 1.0"   # bundled with Rails 8.1
gem "thruster", require: false # bundled with Rails 8.1
gem "kamal", require: false    # bundled with Rails 8.1
gem "bootsnap", require: false # bundled with Rails 8.1
gem "activeadmin", "~> 3.5"
gem "aasm", "~> 6.0"
gem "fx", "~> 0.12"
gem "with_advisory_lock", "~> 7.6"
gem "scenic", "~> 1.9"
```

All of the above require Ruby ≥ 3.x. ActiveAdmin 3.5.2 requires Ruby
≥ 3.0.

---

## 4. How the domain model maps to Rails

### 4.1 Entity mapping

The 19 entities in the roomless `01-domain-model.md` §2 model map onto
ActiveRecord models with no structural compromise:

| Domain entity | Model | Notes |
|---|---|---|
| `Lodge` | `Lodge` | `has_many :beds`, `:pricing_tables`, `:cancellation_policy_rules`, `:member_discounts` |
| `Bed` | `Bed` | `belongs_to :lodge`; `kind` string with inclusion validation, `capacity` int |
| `AccommodationType` | `AccommodationType` | Seeded with `catered`, `self_catered` |
| `LodgeAccommodationType` | `LodgeAccommodationType` | Join model, composite unique index |
| `LodgeClosure` | `LodgeClosure` | Admin-blocked dates; whole lodge or specific beds; composite unique `(lodge_id, bed_id, date)` |
| `Policy` | `Policy` | Polymorphic `target_kind` / `target_id`; gates which kinds of booking are offered (domain §3.6a) |
| `PricingTable` | `PricingTable` | Polymorphic `scope_kind` / `scope_id`; `cells` jsonb blob keyed by price basis |
| `PricingOverride` | `PricingOverride` | Polymorphic `scope_kind` / `scope_id`; `applies_to_member_tiers` and `applies_to_price_bases` jsonb arrays |
| `MemberDiscount` | `MemberDiscount` | Per-lodge tier overrides |
| `CancellationPolicyRule` | `CancellationPolicyRule` | Per-lodge overrides; rule engine in §4.4 |
| `Booking` | `Booking` | Central record; `booking_kind` / `lodge_id` / `bed_count` / `price_basis`; see §4.2 |
| `BookingBedRequest` | `BookingBedRequest` | What was asked for: one row per bed kind, with a count; composite unique `(booking_id, bed_kind)` (domain §3.9a) |
| `BedAssignment` | `BedAssignment` | **Occupancy record**; composite unique `(bed_id, night_date)` (domain §3.10) |
| `BookingCancellation` | `BookingCancellation` | `booking_id` uniquely indexed — one per booking, ever |
| `LineItem` | `LineItem` | |
| `BookingEvent` | `BookingEvent` | Append-only; see §4.3 |
| `AdminUser` | `AdminUser` | `has_secure_password`; v1 role `super_admin` only |
| `Payment` | `Payment` | Stub processor in v1; Stripe later |

### 4.2 Conventions

**UUIDs.** Every primary key is a UUID (domain §3.1–§3.16 specifies UUID
throughout). Rails 8 supports this natively:

```ruby
# config/application.rb
config.generators do |g|
  g.orm :active_record, primary_key_type: :uuid
end
```

Use `gen_random_uuid()` (pgcrypto is built in from PostgreSQL 13) as the
database default rather than generating UUIDs in Ruby, so inserts from
raw SQL and bulk operations also get keys.

**Enums.** `booking_kind`, `price_basis`, `status`, `reason`, `event_type`,
`scope_kind`, `effect_type`, `night_type`, and `Bed.kind` are all
enumerations. Rails enums are integers by default; the domain model
specifies symbolic values and integer statuses for `LodgeClosure`.
Use Rails' integer-backed enums consistently and document the mapping,
matching the `riparide` convention (`enum status: { initiated: 0, ... }`).

`booking_kind` and `Policy.target_kind` are strings with inclusion
validations, not Rails enums: both are discriminator halves of a pair
whose companion is a UUID, and the domain matches them as string literals.
`booking_kind` is not a discriminator in the polymorphic sense — see §4.2.

**`Bed.kind` is deliberately not a Rails enum.** It is a string column
with an inclusion validation against `Bed::KINDS`, because the
vocabulary is short and stable and a Rails enum would define a class
method per value (`Bed.bunk` reads like a class, not a filter). See
domain §3.5.

**Money.** `base_price`, `discount_amount`, `total`, and snapshot
amounts are decimals. Use `decimal` columns with `precision: 10,
scale: 2` and store currency in a separate `currency` column (NZD).
The domain model's snapshot JSON stores amounts as **strings**
(`"total": "52.50"`) — this is intentional and must be preserved
exactly, since snapshots are frozen audit records. See §4.5.

**Normalised email.** `contact_email` is stored trimmed and lowercased
(domain §7.0). Normalise on write, in the model, not just in the form:

```ruby
before_validation :normalize_contact_email

def normalize_contact_email
  self.contact_email = contact_email.to_s.strip.downcase.presence
end
```

The index is non-unique by design (one person may hold multiple
bookings).

**Free-text fields.** `special_notes`, `explanation`, `notes`,
`description`, `flat_rate_reason` are plain text columns. Per the domain
model's "not stored" list (domain §10.1), do **not** add IP address,
user agent, or any behavioural tracking to these.

**The location on `Booking` is an input.** `lodge_id` is the lodge the
booking is for, and it is known from the moment the member selects it in
the booking form (domain §3.9, §11.19). It is a required foreign key, not
a field derived from the `BedAssignment` rows.

The direction of derivation runs the other way: the assignment rows are
resolved *from* `lodge_id` and the allocation rule. This is what lets a
draft booking be located, filtered and priced before it holds any beds,
and it is why the advisory lock is taken on the lodge before allocation
runs (domain §4.5).

`bed_count` is the **total** number of beds requested — the sum of the
booking's `BookingBedRequest` rows (domain §3.9a). It is written with
those rows, in the same transaction, and never changed. It exists so the
admin list can filter and group by booking size without an aggregate,
and so the pricing line quantity (domain §3.12) and the pricing
snapshot's `beds_occupied` (domain §6.2) have a column to read.

**`BookingBedRequest` is the request, not the allocation.** One row per
bed kind in the request, with how many of that kind were wanted. The
rows are written together in one transaction and validated as a set —
`bed_count` on the booking must equal their sum. A whole-lodge booking
has no request rows: "every active bed at the lodge" is a rule, not a
list the member composed.

This is not the same shape as `BedAssignment`. `BedAssignment` rows
record a fact about the world — this bed is occupied on this night — and
their unique index on `(bed_id, night_date)` is the structural
double-booking guarantee (domain §3.10). `BookingBedRequest` rows record
a wish; their unique index on `(booking_id, bed_kind)` prevents a
malformed request. One is the authority, the other is the record of an
intention (domain §11.21).

**`Bed.kind`** is a plain string column with an inclusion validation
against `Bed::KINDS` — not a Rails enum, and not a lookup table in v1
(domain §3.5). `BookingBedRequest.bed_kind` is validated against the
same constant, so a request can only ask for a kind the inventory model
knows about.

**`Booking.booking_kind` is not a polymorphic discriminator.** It is a
*product descriptor*: `"bed"` (a mix of beds at the lodge) or `"lodge"`
(the whole lodge). Every booking is at exactly one lodge, so there is no
table to discriminate — the field selects the `Policy` switch, the
approval route and which request shape applies instead (domain §11.19).

The genuinely polymorphic pairs in the model are `Policy.target_kind` /
`Policy.target_id` and `PricingTable.scope_kind` / `PricingTable.scope_id`
(and the same on `PricingOverride`). Those use a `case` on the
discriminator rather than a Rails polymorphic association, because the
discriminator is read far less often than it is written and the set of
kinds is fixed. `Booking` is not one of them.

### 4.3 The append-only audit trail

Domain §9 requires `booking_events` to be append-only: never updated,
never deleted, enforced at **both** the application and the database
layer. `02-operations.md` §4.2 specifies the database enforcement
(`REVOKE UPDATE, DELETE` plus a trigger).

**Do not use PaperTrail.** The `riparide` codebase uses it, but the
domain's `BookingEvent` is a custom, domain-specific audit shape:
`actor_identifier` semantics (admin id / `shared_member_credential` /
`contact_email`), a diff rule that excludes PII (domain §10.2), and
domain-specific event types (domain §5). PaperTrail's versioning model
does not map onto this and would add a second, redundant history table.

**Implementation:**

1. A plain `BookingEvent` ActiveRecord model with `readonly?` semantics
   for `update` and `destroy` overridden at the model level.
2. `fx` for the database-level enforcement, since `fx` versions SQL
   functions and triggers as Rails migrations:

```ruby
# db/migrate/XXXX_create_booking_events_immutability.rb
class CreateBookingEventsImmutability < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL
      CREATE FUNCTION booking_events_immutable() RETURNS trigger AS $$
      BEGIN
        RAISE EXCEPTION 'booking_events is append-only';
      END;
      $$ LANGUAGE plpgsql;
    SQL

    execute <<~SQL
      CREATE TRIGGER booking_events_no_update
        BEFORE UPDATE OR DELETE ON booking_events
        FOR EACH ROW EXECUTE FUNCTION booking_events_immutable();
    SQL
  end

  def down
    execute "DROP TRIGGER IF EXISTS booking_events_no_update ON booking_events"
    execute "DROP FUNCTION IF EXISTS booking_events_immutable()"
  end
end
```

3. The `REVOKE UPDATE, DELETE ON booking_events FROM bookings_app;`
   statement is applied as a separate migration, **but only by the
   migrator role** — not by the runtime role. The runtime role's grants
   are applied out-of-band by the operator as described in
   `02-operations.md` §4.2, because the app role cannot be assumed by a
   migration that runs with elevated privileges.

4. Every mutation of a **submitted** `Booking` must append a
   `BookingEvent`. Drafts are pre-booking form state and are not audited.
   Enforce this in the model layer (a `BookingEvent` appended in an
   `after_update` callback, or explicitly in service objects) — not via a
   database trigger, so the event carries correct Rails-level context
   (actor, diff, request metadata).

**Diff rule.** `diff_snapshot` must not contain PII (domain §10.2).
When computing a diff of a `Booking`, redact `contact_name`,
`contact_email`, and `contact_phone` before writing the diff — record
that a change occurred, not what it changed to.

### 4.4 The rules engine (data, not code)

Domain §1 principle 3: discounts, cancellation rules, pricing tables,
and overrides are **data**, editable by admins, applied by generic code.

This maps to plain ActiveRecord models with query objects — no
rule-composition framework, no DSL, no gem. The generic code lives in
`app/services/`:

```
app/services/pricing/calculator.rb      # three-layer pricing
app/services/pricing/table_resolver.rb  # specificity-ordered lookup
app/services/pricing/override_resolver.rb
app/services/cancellation/policy_resolver.rb
```

The polymorphic `scope_kind` / `scope_id` lookup specified in
domain §3.7 and §3.8 is implemented as a scope on the model:

```ruby
scope :for_scope, ->(scope_kind, scope_id) {
  where(scope_kind: scope_kind, scope_id: scope_id)
}
```

composed into a specificity-ordered query. `scenic` is available if a
database view proves useful for the reporting queries; it is not
required for v1.

**Concurrency.** Availability is tracked per bed per night (domain
§3.10), and the composite unique constraint on `(bed_id, night_date)`
makes double-booking structurally impossible. The application still
takes a lock around the check-and-write, so that a losing request gets
a clean "those beds were just taken" error rather than a constraint
violation:

```ruby
BedAssignment.transaction do
  Bed.where(id: bed_ids).lock("FOR UPDATE").load   # serialise allocators
  # check + write the assignment rows
end
```

`with_advisory_lock` is the mechanism for the wider-scope case. Because
the guest does not name a room (domain §3.4), the room is not known until
the allocation has run — so the room cannot be the lock key. The lodge
is known from the start and is the scope of the decision:

```ruby
with_advisory_lock("lodge:#{lodge_id}") do
  # find candidate beds, allocate, write the assignment rows
end
```

One lock per lodge. Requests for different lodges proceed concurrently;
requests for the same lodge queue.

**The lock serialises; the check produces the error.** The second
request waits for the lock, then re-runs the availability check, and
*that* check fails — producing a domain error the caller can explain
("those beds were just taken") rather than a unique-constraint violation
naming a database index. The unique index on `(bed_id, night_date)`
remains the correctness guarantee; the lock is what keeps the failure
clean.

**Bed allocation** (domain §4.6) happens inside the same lock: for each
entry in the request, take that many free beds **of that kind**, smallest
capacity first **within** a kind. The kind is the member's choice, not the
system's — the allocator never sorts across kinds and never substitutes a
bed of another kind (domain §11.16).

### 4.5 Snapshot fields (jsonb)

Domain §6 defines three `jsonb` snapshot structures:
`discount_snapshot`, `pricing_snapshot`, `policy_snapshot`.

Store them as `jsonb` columns with a `jsonb` type in Postgres. **Do not
use a serialised Ruby hash column** — the domain specifies Postgres
`jsonb`, and `jsonb` gives indexing and query operators the admin
reporting may need.

The snapshot shapes are **frozen audit records**. Two rules:

- Amounts are **strings** (`"total": "52.50"`), not JSON numbers. This
  is specified in domain §6 and must be preserved exactly — it avoids
  float rounding ambiguity in a permanent record.
- Snapshots are written **once** at booking time and never recomputed.
  If a pricing rule changes, the snapshot does not change (domain §1
  principle 2).

Define the shapes as Ruby value objects with explicit serialisation, so
a schema drift in the snapshot format is caught at the boundary:

```ruby
class PricingSnapshot
  attr_reader :computed_at, :lodge_id, :base_pricing, :member_discount,
              :overrides_applied, :nights, :subtotal,
              :member_discount_total, :override_discount_total,
              :total, :currency, :flat_rate_override_amount
  # ...
end
```

### 4.6 The booking state machine

Domain §4. Two variants, shared states. AASM handles this directly,
following the `riparide` pattern (`app/models/concerns/bookings/status.rb`):

```ruby
class Booking < ApplicationRecord
  include AASM

  enum status: {
    draft: 0,
    pending_payment: 1,
    pending_admin_approval: 2,
    confirmed: 3,
    completed: 4,
    cancelled: 5,
    abandoned: 6
  }, _prefix: true

  aasm column: :status, enum: true, whiny_persistence: true do
    state :draft, initial: true
    state :pending_payment
    state :pending_admin_approval
    state :confirmed
    state :completed
    state :cancelled
    state :abandoned

    event :submit do
      before { resolve_target_and_allocate_beds! }   # domain §4.5–§4.6
      after  { record_event(:requested) }
      transitions from: :draft, to: :pending_payment
    end

    event :approve do
      after { record_event(:admin_approved) }
      transitions from: :pending_admin_approval, to: :pending_payment
    end

    event :confirm do
      after { record_event(:confirmed) }
      transitions from: :pending_payment, to: :confirmed
    end

    event :cancel do
      after { record_event(:cancelled) }
      transitions from: %i(pending_payment pending_admin_approval
                          confirmed), to: :cancelled
    end

    # ... completed, abandoned, decline, fail_payment
  end
end
```

Notes:

- `whiny_persistence: true` makes an invalid transition raise rather
  than silently write a bad state.
- `before` hooks enforce business preconditions — on submit, the target
  is resolved, beds are allocated, and availability is checked and
  written (domain §4.5–§4.6).
- `after` hooks append the `BookingEvent` — every transition writes an
  event (domain §4.3).
- `abandoned` (the 24-hour pending hold expiry, domain §4.4) is a
  system-driven event, triggered by a Solid Queue job. It also deletes
  the booking's `BedAssignment` rows, releasing the beds.
- `completed` is a system event triggered after `end_date` passes.
- `fail_payment` transitions to `abandoned` and releases the beds; see
  the stub processor's behaviour in domain §3.17.

**The bed hold is written on submit, not on confirm.** The
`BedAssignment` rows exist from the moment the booking leaves `draft`,
and are deleted on cancellation or abandonment. `ensure_dates_available!`
is therefore replaced by the allocation-and-write hook above, which
both checks and claims the beds in one transaction.

### 4.7 Authentication and identity

Domain §7 defines three distinct mechanisms. **No Devise.**

**Members — shared credential (domain §7.1).** A single secret in
environment config (`MEMBER_BOOKING_CREDENTIAL`). Compared in constant
time. Grants access to the member booking code path; it does not
identify the member. There is no per-member record.

```ruby
# Compares in constant time to avoid timing disclosure.
ActiveSupport::SecurityUtils.secure_compare(
  Digest::SHA256.hexdigest(provided),
  Digest::SHA256.hexdigest(ENV.fetch("MEMBER_BOOKING_CREDENTIAL"))
)
```

**Admins — real accounts (domain §7.2).** `AdminUser` with
`has_secure_password` (bcrypt). Standard Rails session cookie
authentication. v1 has only the `super_admin` role; finer roles are
deferred. ActiveAdmin authenticates against the same session.

**Booking access — bearer token (domain §7.3).** The token travels in
the URL path, is stored as a SHA-256 hash, and is rotated on re-send.

```ruby
def rotate_confirmation_token!
  raw = SecureRandom.urlsafe_base64(24)   # ~192 bits
  update!(
    confirmation_token_hash: Digest::SHA256.hexdigest(raw),
    confirmation_token_rotated_at: Time.current
  )
  raw    # returned once, emailed, never stored
end
```

Lookup by hash on every `/bookings/{token}` request. The raw token
exists in memory only between generation and the email send.

**Not used:** `devise_token_auth` (used in `riparide`). The domain's
auth model is a shared env credential plus session plus a bearer token
— JWT-based token auth would add machinery without adding capability.

### 4.8 Email

Domain §8 enumerates ten transactional emails, all server-rendered, all
delivered to `Booking.contact_email`.

Rails `ActionMailer` with ERB templates. One mailer class, one method
per email:

```
app/mailers/booking_mailer.rb
  booking_confirmed
  booking_link_resent
  booking_request_submitted
  booking_approved
  booking_declined
  booking_cancelled_by_booker
  booking_cancelled_by_admin
  payment_received
  refund_processed
  new_booking_request_to_admins
```

**Delivery.** Action Mailer + Amazon SES v2 in `ap-southeast-2` (Sydney,
the same region as the VPS). Delivery is queued via Solid Queue through
`MailDeliveryJob`, never synchronous inside a request. That job retries
transient SES failures and keeps the raw token out of the log. The email *is*
the product here — it carries the bearer token — so delivery must not be
lost if the web process dies mid-request.

**Provider configuration** is `config.action_mailer.delivery_method =
:ses_v2` with `ses_v2_settings = { region: "ap-southeast-2" }`. The transport
is implemented; the mailers are not. Domain verification, the IAM key, the
sandbox exit and the DNS records are in `docs/deployment.md`.

**Do not log email bodies** (domain §11.6 / `02-operations.md` §3.3) —
they contain contact details and the bearer token.

### 4.9 Background jobs

Solid Queue, Postgres-backed, using `FOR UPDATE SKIP LOCKED`. Default
`SOLID_QUEUE_IN_PUMA: true` — the supervisor runs inside Puma on the
same host. No Redis, no second container, no extra secret, no extra
backup target.

Jobs required in v1:

| Job | Purpose | Trigger |
|---|---|---|
| `AbandonPendingPaymentJob` | Transition stale `pending_payment` → `abandoned` **and delete the booking's `BedAssignment` rows** | Recurring, every hour |
| `CompleteBookingJob` | Transition `confirmed` → `completed` after `end_date` | Recurring, nightly |
| `ReleaseBedsJob` | Delete the `BedAssignment` rows, releasing the beds | After cancellation |
| `ProcessPaymentJob` | Stub processor for v1; Stripe later | On payment webhook |

Recurring tasks are configured in `config/recurring.yml`.

**Bed release is not a separate step from the state transition.** The
`BedAssignment` rows are deleted in the same transaction as the
transition to `cancelled` or `abandoned`. A separate job would leave a
window in which a cancelled booking still held its beds, and the
`AbandonPendingPaymentJob` would be the only thing that eventually
cleaned it up — which is exactly the class of bug the old
`pending`/`available` state machine was prone to.

**Known tradeoff.** In-Puma means a slow job (e.g. an SMTP timeout)
competes with web requests for Puma threads. At the expected volume
(tens of bookings per week) this is acceptable. If it becomes a
problem, split the worker onto its own host via Kamal's `job:` role —
the generated `deploy.yml` already includes that section commented out.
This is a scaling escape hatch, not a v1 requirement.

### 4.10 File storage

Domain §3.1 specifies `photos` as "array (refs to assets)" on `Lodge`.
(`Room` also specified it, but rooms are not part of v1 — domain §3.4.)

Use **Active Storage** with an S3-compatible service (Cloudflare R2,
Backblaze B2, or AWS S3) — not local disk. `02-operations.md` §6.4
explicitly warns that local-disk uploads without a backup plan are a
common data-loss source. Object storage also resolves the open question
in `02-operations.md` §9 item 8 in favour of "object storage".

**Do not use Shrine.** `riparide` uses it, but Shrine's processing
pipeline and direct-upload flow are unnecessary; Active Storage is
already integrated with Rails and supports the same variant
preprocessing via `image_processing`.

### 4.11 Admin UI

> **Superseded in part by `13-admin-ui-workflow-plan.md` (proposed).**
> The workflow and screens there stand. The framework choice here does not:
> ActiveAdmin 3.5.2 still cannot load its CSS under Rails 8.1 + Propshaft
> (activeadmin/activeadmin#8860), and the booking actions must be
> service-backed rather than generic CRUD. The plan recommends a custom
> `/admin` surface on the existing Hotwire stack. Read that plan before
> installing anything from this section.

ActiveAdmin, one registration per entity in §4.1.

Key registrations and their non-obvious requirements:

**`Booking`** — the most important. Requirements:
- Index filtered by status (use `scope`, following the `riparide`
  pattern: `requested`, `payment_pending`, `confirmed`, `cancelled`, …)
- Filter by `contact_email` — the primary admin lookup (domain §7.4).
  ActiveAdmin's `filter :contact_email` gives this free.
- `show` page composed of panels: Booking details, Pricing (from
  `pricing_snapshot`), Payments, Cancellation, Audit trail (the
  `BookingEvent` list).
- `action_item` for approve, decline, cancel (with override), resend
  link — each guarded by the booking's current state.
- `actions :index, :show` only. Bookings are **not** editable via
  generic CRUD — the domain requires every change to go through a
  guarded transition that writes a `BookingEvent`. This is the same
  decision `riparide` made (`actions :index, :show` in
  `app/admin/booking.rb`) and it is correct: a generic edit form
  would bypass the state machine and the audit trail.

**`Bed`** — the beds at a lodge. Simple CRUD, but the form must
expose `kind` as a select from `Bed::KINDS` and pre-fill `capacity`
from `Bed::DEFAULT_CAPACITY` when the kind changes. The capacity field
stays editable — it is authoritative and may legitimately diverge from
the kind's default.

**`LodgeClosure`** — the admin's blocked dates. A calendar or
date-range editor rather than a row editor: the admin's intent is
usually "block these dates", not "edit row 4,212". The form should
offer both scopes — "the whole lodge" and "these specific beds" — since
that is the difference between taking the property out of service and
closing a few beds for maintenance.

**`Policy`** — the per-lodge switches for what may be booked. This is
the admin's most consequential control in the new model, so the form
should make the consequence explicit: setting `allows_whole_target =
false` means "this lodge is sold per bed only", and `allows_bed_target
= false` means "this lodge is sold only as a unit". Where both are
permitted, the form should show the two prices side by side, since that
is what the member will see.

**`PricingTable`** — the `cells` jsonb blob needs a structured editor,
not raw JSON. Build a form that renders one field per
`(price_basis, night_type)` cell — that is, `bed` and `lodge` bases
each with `weekday` and `saturday` rates.

**`PricingOverride`** — `applies_to_member_tiers` and
`applies_to_price_bases` are jsonb arrays; render as multi-selects.
The tier multi-select should say plainly that a tier-restricted
override does not apply to non-members.

**`BookingEvent`** — read-only. The index is the audit trail viewer,
filterable by `event_type` (domain §5). No edit, no delete. The
database trigger enforces this; the UI must not offer it.

**`AdminUser`** — create and reset passwords.

### 4.11a The availability calendar

The old model showed a room-night status. The new model shows a
**bed count per lodge-night**: "Lodge X — 3 of 24 beds taken, 15 Nov".

The calendar is therefore a grid of lodges against dates, with each cell
showing either a free-bed count or a closed/blocked marker. This is
built from the `BedAssignment` rows aggregated by lodge and date, plus
`LodgeClosure` rows for closures.

At the club's scale (a few lodges, a year of nights) the aggregation is
cheap — a single grouped query over `bed_assignments` joined to `beds`.
A materialised summary table is not required for v1; if the query proves
slow, one can be added without changing the domain.

### 4.12 Public booking flow (non-admin)

Not ActiveAdmin. Rails controllers with ERB views, Turbo Drive for
navigation, Turbo Streams over HTTP for the live quote and confirm
region, and Stimulus for debounce and toggles. No Action Cable, no SPA,
no Node or bundler.

```
GET  /                                  # lodge list / landing
GET  /lodges/:id/availability           # dates, free beds, form, initial quote
POST /bookings/review                   # read-only quote (Turbo Stream or HTML)
POST /bookings                          # create + submit with expected_total guard
GET  /bookings/confirmation             # tokenless confirmation / access link
GET  /bookings/:token                   # view booking (bearer token in path)
POST /bookings/cancel                   # cancel flow (bearer token in request body)
POST /member/verify                     # shared credential
DELETE /member                          # leave member mode
```

The quote endpoint writes nothing and prices the requested mix without
allocating beds. `POST /bookings` is the only writer. Its optional
`quoted_total` guard compares the price computed under the lodge lock to
the figure the member confirmed; a mismatch rolls the submit back and
streams the new quote. The confirmation route is tokenless so no token
can land in a `Location` header; the access page remains the
bearer-credential surface. See `09-public-booking-flow-plan.md` §4–§7.

**Booking access is by token only.** There is no "enter your email to
see your bookings" flow (domain §7.4 — it would let anyone who knows an
address cancel someone else's booking). A booker who loses their link
asks an admin, who looks the booking up by email and re-sends the link
(rotating the token per domain §3.9).

**Cancellation flow** implements domain §4.7 exactly, including the
refund preview before step 1 and the recompute-and-re-confirm step if
the reason changes the amount.

---

## 5. Deployment

### 5.1 Shape

```
Internet
   │
 ┌─▼──────┐
 │ nginx  │  TLS termination, token redaction (§6.1), access logs
 └─┬──────┘
   │ HTTP
 ┌─▼──────────────────────────────┐
 │ Kamal container                │
 │  ├─ Thruster (HTTP/2)          │
 │  ├─ Puma ─┬─ Rails app         │
 │  │        └─ Solid Queue       │  (SOLID_QUEUE_IN_PUMA)
 │  └─ bin/docker-entrypoint      │
 └─┬──────────────────────────────┘
   │ Unix socket / local TCP
 ┌─▼──────┐
 │ Postgres│  same host, localhost only
 └────────┘
```

One VPS. App and database separated by process, credentials, and
filesystem permissions, as `02-operations.md` §2 requires.

**nginx stays in front of Thruster** even though Thruster handles TLS.
The reason is specific: `02-operations.md` §3.3 places bearer-token
redaction in the nginx `log_format`, and that redaction must happen
before anything is written to disk. Thruster's access logs are not the
right place to rely on for it.

This resolves `02-operations.md` §9 item 10 (**container, not bare
metal**) in favour of containers. Rails 8's generated Dockerfile and
Kamal's model assume Docker; the alternative would mean hand-writing
systemd units and TLS termination.

### 5.2 Kamal configuration

Based on the generated `config/deploy.yml`, adapted:

```yaml
service: bookings
image: <org>/bookings

servers:
  web:
    - <vps-host>

proxy:
  ssl: true
  host: <domain>
  # nginx in front for token redaction — see §6.1

registry:
  server: <registry>
  username: <org>
  password:
    - KAMAL_REGISTRY_PASSWORD

env:
  secret:
    - DATABASE_URL
    - SECRET_KEY_BASE
    - MEMBER_BOOKING_CREDENTIAL
    - STRIPE_SECRET_KEY
    - STRIPE_WEBHOOK_SECRET
    - EMAIL_API_KEY
  clear:
    RAILS_LOG_LEVEL: info
    SOLID_QUEUE_IN_PUMA: true
    WEB_CONCURRENCY: 2

volumes:
  - "bookings_storage:/rails/storage"

builder:
  arch: amd64
  remote: ssh://docker@<build-host>   # optional: build on server, faster for amd64

aliases:
  console: app exec --interactive --reuse "bin/rails console"
  shell: app exec --interactive --reuse "bash"
  logs: app logs -f
  dbc: app exec --interactive --reuse "bin/rails dbconsole"
```

### 5.3 Secrets

`02-operations.md` §5.2 requires secrets to live outside the repository,
in a file at mode 0600, never baked into the image, and never passed as
command-line arguments.

Kamal's mechanism satisfies this. Secrets live in `.kamal/secrets`
(gitignored, not in the repository), are read at deploy time, and are
written to a Docker environment file injected **at container runtime**.
Kamal escapes values for safe injection. Nothing is present in the image
at build time.

```
.kamal/
  secrets-common
  secrets.production
```

Both files must be gitignored. The generated `kamal-secrets` file is
created with the correct ignore rules by `rails new`.

**`02-operations.md` §6.4 caveat.** The secret file contains the keys
used to encrypt backups, so it must be backed up **separately and more
carefully** than the database — a password manager or a separate,
tightly-held encrypted copy. It must not live only in `.kamal/secrets`.

**`SECRET_KEY_BASE`** is generated per environment with
`bin/rails secret`. It must be random and must not be derived from a
guessable value (hostname, database name, commit hash) — see
`02-operations.md` §5.3.

### 5.4 Zero-downtime deploy

Kamal's sequence: build image → boot new version on the server →
healthcheck passes → proxy switches → old container drains and stops.

```bash
bin/kamal setup     # first deploy only
bin/kamal deploy    # subsequent deploys
```

`02-operations.md` §8.3 requires migrations to run after the new version
starts and before traffic switches, and to be backward compatible with
the running old version. Kamal's `before_deploy` hook is where the
migration runs:

```yaml
# config/deploy.yml
builder:
  ...
# in config/deploy.yml, per-role hooks:
# (see Kamal hooks documentation for the current hook name)
```

The expand/contract discipline from `02-operations.md` §8.3 is
**mandatory**, not advisory — see §5.5.

### 5.5 Rollback — and the one caveat that matters

`bin/kamal rollback VERSION` restarts the **previous container**. It
does **not** roll back the schema.

This makes the expand/contract rule from `02-operations.md` §8.3
load-bearing rather than merely good practice:

- Expand: add the new column/table, nullable, alongside the old one.
- Deploy code that writes to both.
- Contract: remove the old column in a **later** deploy.

If a deploy ships a destructive migration (drop or rename a column the
old code still uses), `kamal rollback` will start an old container
against a new schema and it will crash. Rollback becomes a restore
from backup instead of a fast code-only operation.

**Rules:**
1. Never rename or drop a column in the same deploy that stops using it.
2. Take a backup before migrating (`02-operations.md` §8.3).
3. A migration that would break the previous version must be flagged
   in review, not merged on a good hunch.

### 5.6 Logging

`02-operations.md` §3.2 requires application logs to be written to
stdout/stderr and captured by the process supervisor, with a 30-day
retention and no tokens or contact details.

- Rails logs to stdout in production. Container stdout is captured by
  Docker and surfaced by `bin/kamal app logs -f`.
- **Token redaction happens at nginx, before the log write**
  (`02-operations.md` §3.3) — unchanged by this stack decision.
- Rails' own request logging must not include the raw booking token
  path. Rails 8 logs `request.filtered_path`, which filters the
  **query string** but not the **path** — so a path token needs an
  explicit path filter. See §6.2 for the required middleware. The
  cancel route's body token is covered by the default
  `filter_parameters` list, which already includes `:token`.
- No exception-reporting service in v1 (`02-operations.md` §7). No
  Sentry, Rollbar, or Scout DSN. If one is adopted later, it must
  scrub the token path *before* sending, and the privacy policy must
  mention it.

**Log retention.** Container stdout is not journald-managed. Configure
Docker's `json-file` log driver with rotation, or ship to journald, to
honour the 30-day requirement:

```json
{
  "log-driver": "json-file",
  "log-opts": { "max-size": "50m", "max-file": "3" }
}
```

A size-based cap is not a 30-day cap. Verify the actual retention
period and, if it must be exactly 30 days, configure
`journald`/`max-file` accordingly or add a timer that prunes. This is a
small open item — see §9.

### 5.7 Database access

`02-operations.md` §4.1 and §4.2 requirements, unchanged by the stack
decision:

- Postgres listens on `localhost` only.
- App connects via the Unix socket in `/var/run/postgresql`.
- Four roles: `bookings_app` (runtime), `bookings_migrator` (deploy
  time), `bookings_admin` (human ad-hoc access), `bookings_owner`
  (superuser, for `pg_dump` and restore).
- `REVOKE UPDATE, DELETE ON booking_events FROM bookings_app;` applied
  by the migrator, plus the trigger from §4.3.

**`DATABASE_URL` in Kamal must use the `bookings_app` role.** Migrations
run separately with the `bookings_migrator` credential. Kamal's
`before_deploy` hook should set `DATABASE_URL` to the migrator for the
migration step only.

### 5.8 Backups

`02-operations.md` §6 requirements, unchanged:

- `pg_dump` → gzip → encrypt (`age` or `openssl enc -aes-256-gcm`) →
  S3-compatible bucket.
- Write-only bucket credentials, stored separately from the app's
  credentials.
- Lifecycle rule at the bucket: daily 30 days, weekly 12 months, then
  expire. Enforced at the bucket, not by a cleanup script.
- Restore tested monthly.

**Backups inherit the longest retention period** in the schedule, which
is still undecided (`02-operations.md` §9 item 7). Until the retention
schedule is set, backups will retain data longer than the live database
would.

---

## 6. Security mapping

### 6.1 Token redaction (nginx)

Unchanged from `02-operations.md` §3.3. The `map` directive and
`log_format` apply to the nginx layer in front of Thruster.

**Reminder from the ops doc:** every new route matching
`/bookings/{token}` requires a new redaction rule. A redaction
regression is silent. The deploy-time check should be automated:

```bash
# Should print nothing:
grep -rE '/bookings/[A-Za-z0-9_-]{20,}' /var/log/nginx/
```

### 6.2 Rails-side token filtering

**This is the one place where a path token is weaker than a query-string
token, and it must be handled explicitly.**

Rails 8 logs `request.filtered_parameters` (the params hash) and
`request.filtered_path` — both pass through
`ActionDispatch::ParameterFilter`. `filtered_path` reconstructs the path
and filters the **query string**; the **path itself is never filtered**.

Verified behaviour (`ActionDispatch::Http::FilterParameters`):

```ruby
# Query-string token — filtered by the default parameter filter
filtered_query_string("token=abc123SECRET&other=1", FILTER)
# => "token=[FILTERED]&other=1"

# Path token — NOT filtered
filtered_path  # => "/bookings/abc123SECRET"   (query string empty, path returned verbatim)
```

The generated `config/initializers/filter_parameter_logging.rb` already
lists `:token` in `filter_parameters`, so a query-string token would be
redacted out of the box. A **path** token is not a parameter, so it is
not covered — it must be handled by a path-level filter.

**Implemented: prepend `ActionDispatch::Request#filtered_path`.** The
initializer `config/initializers/booking_token_redaction.rb` rewrites the
logged path and leaves `PATH_INFO` untouched, so routing still sees the
real token:

```ruby
module BookingTokenPathFilter
  PATTERN = %r{
    \A/bookings/
    (?! confirmation (?:[/?#]|\z) | cancel (?:[/?#]|\z))
    [A-Za-z0-9_-]+
  }x

  def filtered_path
    super.sub(PATTERN, "/bookings/[FILTERED]")
  end
end

ActionDispatch::Request.prepend(BookingTokenPathFilter)
```

Verified behaviour of the pattern:

| Path | Result |
|---|---|
| `/bookings/abc123XYZ` | REDACTED |
| `/bookings/cancel` | logged as-is (no secret) |
| `/bookings/confirmation` | logged as-is (no secret) |
| `/bookings` | logged as-is |

The tokenless confirmation route (§4.12) means no token can reach a
`Location` header either. The cancel token stays in the body and is
covered by `filter_parameters`.

**Keeping the token in the path is still the right call.** The
out-of-the-box `filter_parameters` support is real, but it protects the
Rails log only. It does not protect:

- The **nginx access log**, where a query-string token would require
  abandoning `$uri` and logging `$request_uri` — directly contradicting
  `02-operations.md` §3.3, which explicitly warns against logging
  `$request_uri` because it includes the query string.
- Any **third-party component** that logs the URL (APM agents, Rack
  middleware, CDN logs, error trackers).
- The **`Referer` header**, which leaks the full URL either way.

Moving the token to the query string relocates the redaction burden
from a simple, anchored, already-written nginx `map` rule to a more
fragile query-string rule that must handle the token in any parameter
position. See `02-operations.md` §3.3.

**Summary: the path token requires one piece of Rails-side work
(a path filter middleware). The query-string token requires rewriting
the nginx redaction layer, and still leaks through third-party
components.** The path is the narrower channel and the cheaper one to
secure.

### 6.3 Cancel path — a redaction rule that must not be forgotten

`02-operations.md` §3.3 warns:

> If booking sub-paths are added later (e.g. `/bookings/{token}/cancel`),
> the map must be extended to match them — **a new route is a new
> redaction rule**. This is the most likely way redaction silently
> breaks.

The cancellation flow (domain §4.7) needs a URL, and this is exactly
that trap. **The existing rule does not cover it:**

```
~^/bookings/(?<booking_token>[^/]+)$
  matches     /bookings/abc123
  does NOT match  /bookings/abc123/cancel
```

So `POST /bookings/abc123/cancel` would be logged **with the token in
full**.

**Decision: put the token in the request body for the cancel POST, not
in a path sub-segment.**

```
POST /bookings/cancel     body: token=abc123&reason=guest_requested
```

This is better than merely extending the redaction rule, for four
reasons:

1. The token never appears in a URL at all — not in the access log, not
   in `Referer`, not in browser history, not in a `POST` request's URL
   field.
2. No new redaction rule is needed. The existing `~^/bookings/[^/]+$`
   rule does not match `/bookings/cancel`, so the literal path
   `/bookings/cancel` is logged — which contains no secret.
3. No Rails path-filter middleware rule is needed for it (§6.2).
4. `filter_parameters` covers the body param `token` out of the box.

**The one gap to close:** the middleware in §6.2 must still match the
*view* route `GET /bookings/:token`, and the body token on the cancel
route is covered by `filter_parameters` automatically. Both are handled.

**Final URL surface for token-bearing routes:**

| Route | Token location | Covered by |
|---|---|---|
| `GET /bookings/:token` | Path | nginx `map` rule + Rails path middleware |
| `POST /bookings/cancel` | Request body | Rails `filter_parameters` (default `:token`) |
| `GET /bookings/:token/cancel` | — | **Not used** — avoid this shape |

**Do not add `GET /bookings/:token/cancel`.** If a GET-based
cancellation preview is ever wanted, it must use the body-token form
(`POST` to a preview endpoint) or a one-time, non-secret preview
handle — not the bearer token in a path sub-segment.

### 6.4 `Referrer-Policy`

Domain §11.7 requires `Referrer-Policy: no-referrer` on booking pages
and `rel="noreferrer"` on outbound links (especially the payment
redirect). Set the header in nginx for the booking path, and in Rails
for the same routes as defence in depth.

### 6.5 No IP addresses or user agents in application data

Domain §11.6 and `02-operations.md` §3.5. The application must not
persist IPs or user agents on `Booking` or `BookingEvent`.

Rails does not do this by default, but it is easy to add accidentally.
`ActionDispatch::RemoteIp` is used internally by Rails for rate
limiting and `ActionDispatch::Request#remote_ip` is available — the
rule is simply: never write it to the database. Add a model-level
guard or a code-review check.

The nginx access log **does** contain IPs, which is deliberate and
documented: operational logging, 30-day retention, operational access
only.

---

## 7. Testing

Minitest (bundled with Rails). The generator already includes
`test/` with fixtures, system tests (Capybara + Selenium), and a
`test/test_helper.rb`.

Priority coverage, in order of risk:

1. **Pricing calculator** — the three-layer computation
   (base → member discount → override). This is the most
   consequence-bearing code in the system and has many edge cases
   (scope specificity, override priority, tier-specific overrides not
   applying to non-members, flat-rate override).
2. **Bed allocation** — the request names the kinds and the counts, and the
   system fulfils exactly that: a request for 1 double + 2 bunks gets a
   double and two bunks, smallest capacity first *within* a kind; a
   whole-lodge request takes every active bed; a kind that cannot be
   satisfied is refused rather than falling back. There is no separate
   party count (domain §4.6, §11.16).
3. **Availability and exclusivity** — the unique constraint on
   `(bed_id, night_date)` holds; a second concurrent request for the
   same beds fails cleanly; a bed-level and a lodge-level target
   cannot both take the same bed.
4. **Target → price basis** — a booking of
5. **Cancellation policy resolver** — rule matching by specificity and
   days-until-check-in, the default no-refund case, admin override.
6. **Booking state machine** — legal and illegal transitions, the
   bed hold on `pending_payment`, release on cancellation and on
   abandonment, the pending expiry window.
7. **Token rotation** — old token stops working, new token works.
8. **Snapshot serialisation** — exact shape and string-typed amounts,
   including `price_basis` and `base_price_basis`.

System tests for the booking flow and the cancellation flow (the two
user-facing paths with money implications), and for the booking form's
option list — that the whole-lodge option appears with its price when
the policy permits it (domain §3.6a).

---

## 8. Deliberately excluded, with reasons

`riparide` contains these; they are **not** carried over. The reason in
each case is that the domain model does not need the capability, and
each addition is a new thing that can fail.

| Excluded | Reason |
|---|---|
| **GraphQL** | No API consumer. The only clients are the server-rendered admin and the public booking flow. |
| **Action Cable** | No websocket requirement. The public flow uses HTTP Turbo Streams for its own quote region; nothing broadcasts between users (domain §8). |
| **Redis + Sidekiq** | Solid Queue is Postgres-backed and runs in-Puma. Redis would be a second stateful service to secure, back up, and monitor — for no gain at this scale. |
| **Devise / devise_token_auth** | The auth model is a shared env credential plus a session plus a bearer token. Devise would add machinery without adding capability. |
| **`acts_as_paranoid`** | Soft deletes are explicit `active` booleans in the domain model. `booking_events` is append-only via DB trigger, not soft-delete. |
| **PaperTrail** | `BookingEvent` is a domain-specific audit shape (actor semantics, PII-excluding diff, custom event types). PaperTrail would create a second, redundant history table. |
| **Shrine** | Active Storage covers uploads and integrates natively with Rails 8. Shrine's processing pipeline is unnecessary. |
| **Sentry / Rollbar / Scout** | v1 uses stdout + `kamal app logs`. An error tracker is a third-party processor that would receive request URLs — requiring scrubbing *and* a privacy-policy mention (domain §11.7, ops §7). |
| **A JS runtime in the image** | No Node, no bundler, no asset build step beyond Propshaft. Avoids a second package manager and its CVEs in the production image. |
| **Griddler** (inbound email parsing) | No inbound email in v1. |
| **Prawn** (PDF generation) | No PDF requirement in v1. |
| **Ahoy / analytics** | Domain §11.6 prohibits behavioural tracking. |
| **Multi-tenant `market`/`place`/`region`** | Single-tenant: one club, 2–5 lodges. |
| **Double-entry accounting** | Stripe's reports suffice (domain §12). |
| **`react_on_rails`** | Server-rendered ERB is sufficient. |

---

## 9. Open items and consequences of this decision

### 9.1 Resolved by this decision

| Was open | Resolution |
|---|---|
| `02-operations.md` §9 #1 — which stack | Rails 8.1 + Ruby 3.4 + Postgres |
| `02-operations.md` §9 #10 — container or bare metal | **Container**, via Kamal |
| `TODO.md` — stack decision (blocking) | **Closed** |
| `TODO.md` — how app logging is captured | stdout → Docker → `kamal app logs` |
| `TODO.md` — migration tooling | Rails migrations + `fx` for triggers |
| `TODO.md` — admin UI approach | ActiveAdmin |
| `TODO.md` — Dockerfile | Generated by `rails new`, adapted in §5.2 |

### 9.2 New open items created

| Item | Detail | Owner |
|---|---|---|
| **Ruby 3.4 / Rails 8.1 toolchain upgrade** | Prerequisite to everything. Ruby 2.7.6 → 3.4.x, Bundler 2.2 → 2.6+. Must be done before `rails new`. | Dev |
| **nginx in front of Thruster** | Thruster terminates TLS, but nginx must remain in the chain for token redaction (§6.1). This is a deliberate extra hop — confirm the VPS has capacity for it. | Dev / Ops |
| **Log retention in containers** | Docker's size-based log rotation is not a 30-day cap (§5.6). Needs an exact retention mechanism. | Dev |
| **Availability calendar UI** | ActiveAdmin's flat list is insufficient for per-night availability across a year of nights. A custom calendar page is required (§4.11). | Dev |
| **Pricing table `cells` editor** | The jsonb blob needs a structured form, not raw JSON editing (§4.11). | Dev |
| **Database role bootstrap** | The four Postgres roles and the `REVOKE` must be created out-of-band on the VPS. Not automatable via migrations, since migrations run as the migrator role. | Ops |
| **Snapshot schema drift** | `jsonb` snapshot structures are frozen records but have no enforced schema. A version field or shape validation is needed to detect drift across deploys. | Dev |

**Added by the bed-centric model revision** (domain §11.12–§11.17):

| Item | Detail | Owner |
|---|---|---|
| **Target resolution and bed allocation** | The piece with the most new mechanics and the least prior art: target → candidate beds, ascending-capacity allocation, availability check, assignment write (domain §4.5–§4.6). | Dev |
| **`Policy` admin UI** | The `allows_whole_target` / `allows_bed_target` switches are the club's most consequential pricing control, and the form must make the consequence explicit (domain §3.6a). | Dev |
| **Bed-level availability calendar** | The old room-night status is now a bed count per lodge-night. A grid of lodges against dates, each cell showing a free-bed count or a closure marker (domain §4.11a). | Dev |
| **Pricing editor by basis** | The `cells` form now renders a `(price_basis, night_type)` grid (domain §3.7). | Dev |
| **`actor_identifier` vs. erasure** | Blocks the privacy policy — see domain §11.18. | Dev / Legal |
| **Rate limiting** | No mechanism specified for the public booking form or the member credential endpoint. | Dev / Ops |
| **Email bounce handling** | A bounced booking email leaves the booking invisible to the booker. | Dev / Ops |

### 9.3 Still open (unchanged by this decision)

- **Admin roster and count** — determines whether `AdminUser` needs more
  than `super_admin`. Note: this no longer changes the stack. ActiveAdmin
  serves both a technical and a non-technical admin.
- **Retention schedule** — blocking the privacy policy.
- **Privacy policy** — must exist before launch.
- **VPS provider and data residency** — needs to support Docker (Kamal
  requires it) and disk encryption.
- **Email provider** — Amazon SES v2 in `ap-southeast-2`; retention of
  message content matters because emails carry tokens.
- **Log access audience** — whether the forced-command SSH wrapper
  (ops §3.4) is warranted.
- **Free-text guidance, children's data, erasure workflow, breach
  notification** — process, no code.

---

## 10. Implementation sequence

Ordered so that each step is verifiable.

1. **Upgrade the toolchain.** Ruby 3.4, Bundler 2.6+, install Rails 8.1.
   Verify `rails new` works.
2. **Generate the application.**
   `rails new bookings -d postgresql --skip-jbuilder --skip-action-mailbox --skip-action-text`
   (Solid Queue, Solid Cache, Kamal, Thruster, Propshaft, and the
   Dockerfile are included by default in Rails 8.1.)
3. **Set up the model layer.** Generate migrations for all 19 entities
   per domain §3. UUID primary keys, the enum mappings, the jsonb
   snapshot columns, and the indexes — in particular the composite
   unique on `bed_assignments (bed_id, night_date)`, the composite
   unique on `lodge_closures (lodge_id, bed_id, date)`, and the unique
   `contact_email`-on-`booking_events` constraints.
4. **Implement the audit trail.** `BookingEvent` model, the `fx` trigger
   migration, the PII-excluding diff, and the `after_save` hooks that
   append events on every `Booking` mutation.
5. **Implement the state machine.** AASM per §4.6, with the event
   appending hooks.
6. **Implement the target resolution and bed allocation.** Per domain
   §4.5–§4.6: target → candidate beds, the ascending-capacity
   allocation rule, the availability check, and the assignment write
   under the lodge-level advisory lock.
7. **Implement the rules engine.** Pricing calculator and cancellation
   policy resolver per §4.4, keyed on the booking's price basis.
8. **Implement authentication.** Shared credential, `AdminUser` with
   `has_secure_password`, token generation and rotation per §4.7.
9. **Implement the public booking flow.** Controllers and ERB views:
   booking form with the target option list, confirmation, cancellation
   flow with the refund preview.
10. **Implement email.** Ten mailer methods, templates, and the Solid
    Queue delivery path.
11. **Build the admin UI.** ActiveAdmin registrations, starting with
    `Booking` (the most important), then `Policy` and `Bed`, then the
    availability calendar and the pricing editors.
12. **Set up deployment.** Kamal `deploy.yml`, nginx config with token
    redaction, Postgres roles, backup script.
13. **Write the privacy policy and retention schedule.** No launch
    without them (domain §10, ops §10).

---

## 11. Related documents

- `01-domain-model.md` — entities, state machines, snapshots, auth
  model, PII inventory, decisions log
- `02-operations.md` — logging, access control, backups, secrets,
  deployment
- `TODO.md` — progress tracker
