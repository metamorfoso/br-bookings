# br-bookings

Bookings system for a club with several lodges and a pool of beds at
each lodge.

The design is documented in [`architecture/`](architecture/). Start with
`architecture/STATUS.md` for a status summary, then read
`architecture/01-domain-model.md` (the domain), `architecture/03-stack.md`
(the stack), and `architecture/02-operations.md` (logging, access, backups,
deployment) before changing anything structural.

## Current state

The **domain model layer** is built: schema, models, validations,
associations, enums, the booking state machine, the append-only audit
trail, the snapshot value objects, seeds, and model tests (per
`architecture/04-implementation-plan.md`).

**The service layer is built for allocation, pricing, and cancellation.**
`BookingSubmitter` allocates the requested beds, prices the booking, and
holds the beds in one lodge-locked transaction. `BookingCanceller`
resolves the cancellation policy, computes and freezes the refund,
releases the beds, and records the audit trail; a draft is discarded
rather than cancelled. The public booking flow, payments seam, and the
per-bed admin slice are built; the admin UI is still in progress and there
is no transactional email yet.

A booking records **what was requested**: `booking_kind` (the kind of
booking), `lodge_id` (where), and a mix of `BookingBedRequest` rows
saying which bed kinds and how many of each, rather than a polymorphic
`target_kind`/`target_id` pair or a bare bed count. See
`architecture/01-domain-model.md` §11.19 and §11.21.

## Stack

| Layer | Choice |
|---|---|
| Framework | Rails 8.1 (LTS) |
| Language | Ruby 3.4 |
| Database | PostgreSQL 17 |
| Web server | Puma via Thruster |
| Reverse proxy | nginx (in front of Thruster) |
| Admin UI | Custom `/admin` (Rails + Hotwire) |
| State machine | AASM |
| Background jobs | Solid Queue (in-Puma) |
| Asset pipeline | Propshaft |
| Deployment | Kamal |
| Templates | ERB + Rails mailer |
| Tests | Minitest |

## Model layer notes

- **Enums.** Integer-backed Rails enums are used for the closed value
  vocabularies (`Booking.status`, `Booking.price_basis`,
  `Payment.kind/status/processor`, `AdminUser.role`,
  `LodgeClosure.reason`, `BookingCancellation.reason/cancelled_by_kind`,
  `BookingEvent.event_type/actor_kind`, `LineItem.kind`).
  `Bed.kind` is a plain string with an inclusion validation against
  `Bed::KINDS` (domain §3.5), and the polymorphic discriminator pairs
  (`Policy.target_kind`, `PricingTable.scope_kind`) stay strings because
  they pair with a UUID and are matched as string literals in the
  domain's SQL.
- **The booking target.** `Booking.booking_kind` is the *kind of booking*
  (`"bed"` or `"lodge"`) and `Booking.lodge_id` is the lodge — both
  recorded up front from the booking form, because the lodge is the scope
  of the policy gate, the rate lookup and the advisory lock. It is not a
  polymorphic pointer to "the thing that was booked" (domain §11.19).
- **The request.** `BookingBedRequest` records what was asked for: one
  row per bed kind, with how many of that kind. The allocator fulfils
  that mix exactly, or refuses and says why — it never substitutes a
  different kind (domain §3.9a, §11.21).
- **Audit trail.** `booking_events` is append-only at both layers: the
  model refuses updates and destroys, and an `fx`-managed Postgres trigger
  blocks `UPDATE`/`DELETE` outright. `diff_snapshot` never carries a PII
  value — excluded fields record a SHA-256 fingerprint instead (domain
  §10.2).
- **Snapshots.** The `jsonb` snapshot payloads are frozen records with
  string-typed amounts. They are read through versioned value objects
  (`app/models/snapshots/`), so a future shape change is a version bump
  plus a new reader class; an unregistered version raises loudly rather
  than silently yielding `nil` fields.
- **State machine.** AASM's non-bang event methods only change the
  in-memory state. `app/models/concerns/persisting_events.rb` redefines
  them to persist, because a booking transition is a durable business fact
  and the audit trail must not drift from the booking's actual state.

## Local setup

Prerequisites: rbenv with Ruby 3.4.9, Homebrew PostgreSQL 17, libvips
(for Active Storage image variants), and Google Chrome (for the real-browser
system tests).

```bash
# 1. Ruby
rbenv install 3.4.13
rbenv global 3.4.13
gem install rails -v 8.1.4

# 2. Bundle
bundle install

# 3. Database
#    PostgreSQL 17 runs on port 5433 locally (see config/database.yml,
#    which reads PGPORT from the environment).
bin/rails db:prepare

# 4. Run
#    bin/dev picks the first free port from 3000 upward, so several
#    worktrees can run at once. It prints the URL it chose.
bin/dev
```

The app is then on the URL `bin/dev` prints (http://localhost:3000 when
the port is free), with a health check at `/up`.

If PostgreSQL is on the default port, omit `PGPORT`.

## Tests and linting

```bash
bin/ci          # rubocop, bundler-audit, brakeman, tests, seeds, system tests
bin/rails test
bin/e2e         # real-browser system tests in headless Chrome
bin/rubocop
```

The system tests use Cuprite. Set `BROWSER_PATH` if Chrome is not found
automatically.

## Admin

The admin surface is at `/admin`. There is no seeded admin. Create one
locally with:

```bash
ADMIN_EMAIL='you@example.com' \
ADMIN_NAME='Your Name' \
ADMIN_PASSWORD='at least twelve characters' \
bin/rails admin:bootstrap
```

For the deployed environment, password resets, and demo-account guidance,
see [`docs/admin.md`](docs/admin.md). The admin session lasts 12 hours.
Whole-lodge bookings are off in every policy for the current slice.

## Background jobs

Solid Queue runs inside Puma; there is no separate worker process.

```bash
bin/jobs        # run the worker standalone (production uses SOLID_QUEUE_IN_PUMA)
```

Recurring tasks are configured in `config/recurring.yml`.

## Payments (Stripe)

### Local development

The Stripe sandbox is **Broken River Ski Club sandbox**
(`acct_1Ufsm16Pv39EsfqH`). Its local credentials live in `.env.development`
in the repo root, mode `600` and gitignored (`.env*`):

| Variable | Value |
|---|---|
| `PAYMENT_PROCESSOR` | `stripe` |
| `STRIPE_SECRET_KEY` | Sandbox test key `sk_test_...vx7m` |
| `STRIPE_WEBHOOK_SECRET` | Signing secret for the sandbox webhook destination below |

Do not commit `.env.development` or copy the key values into docs, tickets,
or chat. `dotenv` loads it only in development, so the test suite stays on
`PAYMENT_PROCESSOR=stub`.

The sandbox webhook destination is:

- ID: `we_1Urwmd6Pv39EsfqHLrt3I5FY`
- URL: `https://<deployed-host>/webhooks/stripe`, currently the host in
  `config/deploy.yml`; update it when a custom domain replaces the sslip.io
  host
- Events: `checkout.session.completed`, `checkout.session.expired`,
  `checkout.session.async_payment_succeeded`,
  `checkout.session.async_payment_failed`
- Payload style: snapshot, API version `2026-11-18.endive`
- Status: active (display name left as `memorable-inspiration`)

To run a sandbox payment:

1. Start the dev server through T3 Code's Dev action and open a lodge
   booking flow.
2. Book a bed and continue to payment. The app creates a Stripe Checkout
   Session and redirects to the hosted page.
3. Pay with a test card: `4242 4242 4242 4242`, any future expiry such as
   `12/34`, any 3-digit CVC, any postal code. Decline test:
   `4000000000000002`. NZ test card: `4000005540000008`.
4. Confirm the browser lands on `/bookings/payment/return?session_id=...`,
   the booking is confirmed, and `checkout_attempts` shows
   `provider: stripe` and `outcome: paid`.

For local webhook forwarding instead of the deployed URL, install the Stripe
CLI and run:

```bash
stripe login
stripe listen \
  --events checkout.session.completed,checkout.session.expired,checkout.session.async_payment_succeeded,checkout.session.async_payment_failed \
  --forward-to localhost:3000/webhooks/stripe
```

`stripe listen` prints a different `whsec_...` secret for the local
listener. Use that value for `STRIPE_WEBHOOK_SECRET` while testing locally
and restore the sandbox destination secret afterwards.

### Production

Production uses Stripe with these settings. It currently runs the stub
provider until they are set.

| Setting | Where | Value |
|---|---|---|
| `PAYMENT_PROCESSOR` | `config/deploy.yml` under `env.clear` | `stripe` |
| `STRIPE_SECRET_KEY` | `.kamal/secrets`, listed under `env.secret` in `config/deploy.yml` | Live restricted key `rk_live_...` with Checkout Sessions read/write, or a live secret key |
| `STRIPE_WEBHOOK_SECRET` | `.kamal/secrets`, listed under `env.secret` in `config/deploy.yml` | Signing secret for the live webhook endpoint |

Create a live webhook endpoint at
`https://<production-host>/webhooks/stripe` subscribed to the four
`checkout.session` events listed above, then put its signing secret in
`.kamal/secrets`. See [`docs/deployment.md`](docs/deployment.md) for the
full deploy secret list and deploy steps.

## Deployment

Kamal deploys the app as a Docker container to one Vultr VPS.
`config/deploy.yml` holds the service definition; secrets come from
`.kamal/secrets`.

```bash
kamal deploy
```

The app is at <https://45.63.28.238.sslip.io>. `kamal-proxy` terminates
TLS. Postgres runs as a Kamal accessory, and uploads live on a Docker
volume. See [`docs/deployment.md`](docs/deployment.md) for first-time
setup, secrets, operations, and backups.

## Configuration notes

- `config/application.rb` sets UUID primary keys for all models and the
  `Auckland` time zone. Both come from the domain model — see
  `architecture/03-stack.md` §4.2.
- `config/database.yml` reads `PGHOST` and `PGPORT` from the environment.
- Production credentials come from `config/credentials.yml.enc`; the
  decryption key (`config/master.key`) is **not** committed.
- Production stores uploaded files on the `br_bookings_storage` Docker
  volume at `/rails/storage`. Back up that volume with the database.

## Known limitations

- **libvips is not installed on this machine.** Active Storage image
  *variants* (thumbnails) will fail locally until libvips is available.
  The production image installs `libvips` from apt, so this affects local
  development only. Installing vips via Homebrew currently requires the
  Xcode Command Line Tools at `/Library/Developer/CommandLineTools`.
