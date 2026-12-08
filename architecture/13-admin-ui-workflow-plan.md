# Admin Workflow and UI: Design and Implementation Plan

**Status:** partially implemented; per-bed first slice in progress
**Last updated:** 2026-12-07
**Predecessor:** `12-payment-confirmation-states.md`
**Source of truth:** `01-domain-model.md` §3.11, §3.15, §3.16, §3.17,
§4, §7, §8, §9, §10; `03-stack.md` §4.11; `07-cancellation-services-plan.md`;
`08-booking-creation-plan.md`; `10-payments-plan.md`;
`12-payment-confirmation-states.md`.

> **Update 2026-12-07.** The first slice is bed-kind bookings plus date
> closures. Whole-lodge bookings are disabled in every policy, so the
> approval queue is deferred too. Section 14 replaces the ordering in §9,
> removes the approval queue from the first slice, and specifies the
> closure workflows. The rest of this plan still describes the target
> surface.

> This plan supersedes `03-stack.md` §4.11 where the two conflict. The
> booking workflow is the primary subject. Configuration CRUD is specified
> because the workflow depends on it, but it is the smaller half.

> **Implementation status 2026-12-07.** Phases 0 to 3 are built, plus the
> policy, rate table, and price checker parts of Phase 4. Whole lodge is
> off in every policy. Remaining: member discount tiers, pricing overrides,
> cancellation rules, refund owed/sent tracking, and Phase 5 hardening.

---

## 1. Goal

A club admin can run a day of bookings without a developer. They can see
what needs a decision, approve or decline a whole-lodge request, record a
bank transfer, cancel with a refund override, re-send an access link, and
keep lodges, beds, prices, closures, and policies current. Every booking
write stays inside the state machine and the audit trail, and every write
is attributed to the admin who made it.

The smallest change that meets that goal is a private `/admin` surface over
the services that already exist, plus one new ledger writer for manual
payments and a handful of small admin services.

---

## 2. Who uses it

| Actor | Access | Typical job |
|---|---|---|
| Booking admin | `/admin` | Triage the approval queue, record payments, cancel, re-send links |
| `super_admin` | `/admin` | The same, plus lodges, beds, prices, policies, and admin users |
| Member / guest | Public only | Never sees `/admin` |
| Developer | Console / rake | Bootstrap an admin, not daily operations |

v1 keeps the single `super_admin` role from domain §3.16. `AdminUser#active`
is the only status gate. Roles are deferred, so the UI must not imply a
permission model that does not exist.

---

## 3. The daily loop

The admin surface is organised around the work, not around database tables.

```
Dashboard
  ├─ Approval queue ──> Booking ──> Approve ──> guest pays (or admin records bank transfer)
  │                                └─ Decline ──> beds released
  ├─ Awaiting payment ─> Booking ──> Record payment ──> confirmed
  │                                ├─ Mark not received ──> abandoned, beds released
  │                                └─ Re-send access link
  ├─ Arrivals next 7 days ─> Booking (read-only detail)
  ├─ Exceptions ──> unapplied charges, lapsed holds
  └─ Configure ──> lodges, beds, closures, policies, prices, cancellation rules
```

Two loops matter. The **daily loop** is incoming bookings and money. The
**season loop** is configuration: set the year's rates, close maintenance
dates, adjust cancellation rules. The dashboard serves the first loop. The
configuration pages serve the second.

---

## 4. Screens and workflows

### 4.1 Sign in

- `GET /admin/login` renders a single email/password form.
- `POST /admin/login` checks `AdminUser#authenticate` (bcrypt through
  `has_secure_password`), refuses an inactive account, calls
  `reset_session`, stores `session[:admin_user_id]` and
  `session[:admin_authenticated_at]`, updates `last_login_at`, and
  redirects to the dashboard or the stored local return path.
- `DELETE /admin/logout` clears the session and redirects to the login page.
- The session is valid for 12 hours, checked on every request from
  `session[:admin_authenticated_at]`. The cookie can outlive that; the
  check is what expires the session.
- Login is rate-limited to 5 attempts per minute per IP with the same
  `rate_limit` helper the public surface uses.
- Every unauthenticated request under `/admin` redirects to the login page.
  No admin page is cacheable: send `Cache-Control: no-store`.

Password bootstrap is deliberately outside the UI. `bin/rails
admin:create[email,name]` reads `ADMIN_PASSWORD` from the environment,
refuses a password shorter than 12 characters, and is idempotent by email.
A password reset is the same task until transactional email exists.

### 4.2 Dashboard

One page, six panels. Each panel is a count plus the five most urgent rows,
and each row links to the booking or queue.

| Panel | Query | Why it is here |
|---|---|---|
| Approval queue | `pending_admin_approval`, oldest first | A whole-lodge request holds every bed and has no expiry |
| Awaiting payment | `pending_payment`, oldest first, split online vs manual | The club needs to chase money |
| Arrivals | `confirmed` with `start_date` in the next 7 days | Operational preparation |
| Unapplied charges | `CheckoutAttempt` with `application = unapplied` | Money taken without a booking confirmed |
| Holds expiring | `pending_payment` with `pending_expires_at` within 1 hour | Last chance to act before release |
| Recent activity | last 10 `BookingEvent` rows | A pulse on the day |

No charts. No revenue analytics in v1. The numbers the club needs are
operational counts, and a report is a different slice.

### 4.3 Booking list

`GET /admin/bookings` is the main index. It is read-only.

- **Scopes:** Needs approval, Awaiting payment, Confirmed upcoming,
  Completed, Cancelled, Abandoned, All. Drafts are excluded from every
  scope. A draft is pre-booking form state and is discarded on failure, so
  it is not an admin object.
- **Filters:** reference, contact email, contact name, contact phone,
  lodge, booking kind, member booking, start date range, created date
  range, and `requires_admin_approval`.
- **Columns:** reference, status, kind, lodge, dates, nights, beds,
  contact, total, hold deadline, created.
- **Default sort:** `start_date` ascending for upcoming scopes, `created_at`
  descending for Cancelled and Abandoned.
- **Pagination:** 50 rows, `limit`/`offset`. No pagination gem at this scale.
- **No actions:** no New, Edit, or Delete. There is no bulk action. Every
  change is a named action on one booking.

Search by email is the primary lookup (domain §7.4). `contact_email` is
already indexed. Reference is unique and indexed. Name and phone search is
a `LIKE` at club scale, which is fine.

### 4.4 Booking detail

`GET /admin/bookings/:id` is the page the admin lives on. Panels, in order:

1. **Summary.** Status, reference, kind, lodge, dates, nights, bed count,
   member flag, work-party credits, `requires_admin_approval`, hold
   deadline, created, approved by/at.
2. **Guest and notes.** Contact name, email, phone, special notes. This is
   the only editable region (see 4.10).
3. **Request.** One row per `BookingBedRequest`: bed kind and count.
4. **Allocation.** `BedAssignment` rows grouped by bed, with bed label,
   kind, and the nights held. A whole-lodge booking shows every bed.
   Contrast this with the request: the request is what was asked for, the
   allocation is what was held.
5. **Pricing.** The frozen snapshot read through `booking.pricing_snapshot!`
   and `booking.discount_snapshot!`: base, discount, total, snapshot
   version, and the per-night `LineItem` rows. When a snapshot is missing,
   say "not priced" rather than showing zeros.
6. **Payments.** `Payment` rows (kind, status, processor, amount,
   `applied_at`, external id) and `CheckoutAttempt` rows (outcome,
   application, reason, superseded). An unapplied charge is called out with
   a warning, not buried in the table.
7. **Cancellation.** When present: reason, cancelled by, actual percentage
   and amount, refund payment, and the matched rule from the snapshot.
8. **Audit trail.** The `BookingEvent` timeline, newest first, with event
   type, actor, timestamp, notes, and a readable diff. Read-only, always.

The action sidebar renders only legal actions for the current state. The
server re-checks every guard; the sidebar is a convenience, not the
authority.

### 4.5 Approval queue

A dedicated page, not just a scope, because it is the one queue with no
timer and the highest cost of neglect.

- Oldest first. Columns: reference, lodge, dates, nights, beds, total,
  contact, age in days.
- Age over 3 days is highlighted. The hold has no expiry, so age is the
  only staleness signal.
- Each row links to the booking detail. Approve and decline live on the
  detail page, behind a confirmation, not inline in the table.

Approve and decline are the only whole-lodge decisions. The queue must
show how many beds are held, because a stalled request blocks the lodge.

### 4.6 Record a payment

The club collects bank transfers. A booking in `pending_payment` shows
**Record payment** when the hold is still valid.

Form fields:

- Amount: prefilled with `booking.total`, read-only in v1. Partial payments
  are not modelled.
- Received on: date, default today.
- Bank reference: free text, optional.
- Confirm checkbox: "I have seen this money in the club account."

On submit, `Payments::RecordManualPayment` takes the booking row lock,
re-checks the state, the hold, and the absence of an applied charge, writes
one succeeded charge with `processor: manual` and `applied_at`, records a
`payment_succeeded` event with the admin as actor, and calls `confirm!`.
The service is idempotent: a second submit with the same amount returns
the existing charge; a different amount is refused. The audit event carries
the payment id, formatted amount, and the bank reference, never the contact
details.

When the hold has lapsed, the button is absent. The booking has either been
abandoned by the sweep or is about to be. The admin cancels or asks the
guest to book again. Applying a late payment is the `paid_unapplied` case
in `12-payment-confirmation-states.md` §5.4 and is out of scope here.

### 4.7 Mark a payment as not received

For `pending_payment` only. The form asks for a reason: no payment, double
booking, or other with a note. On submit, `Admin::FailPayment` runs
`BookingReleaser#abandon!` with the admin actor, appends a `payment_failed`
event with the note, and the beds are released. The member may rebook. This
is how the club models "we turned them away" (domain §3.17).

### 4.8 Cancel a booking

Available for `pending_payment`, `pending_admin_approval`, and `confirmed`.
The form shows a refund preview before submit:

- matched rule name and specificity, days before check-in, computed
  percentage and amount, and whether any payment was taken;
- an override percentage field, blank by default;
- an override reason, required only when the override changes the amount;
- a cancellation reason from `BookingCancellation.reasons` and an
  explanation, required for `other`;
- a hidden `expected_refund_amount` taken from the preview.

On submit, `BookingCanceller` is called with `actor: current_admin_user`,
the reason, explanation, override, and expected amount. The preview is
advisory; the canceller recomputes under the booking lock. A stale preview
raises `RefundChanged` and re-renders with the new figure. Success writes
the cancellation row, the refund `Payment` (when due), the bed release,
and the audit events in one transaction.

A decline is not a cancellation. `pending_admin_approval` has both
**Decline** (no cancellation row, no refund) and **Cancel** (a zero-refund
cancellation row). The UI must label them distinctly.

### 4.9 Re-send the access link

Available for every submitted state, not drafts. The action explains that
the previous link stops working, rotates the token, and shows the full URL
once with a copy control. No email is sent in v1. If the member emailed
the club because the link was lost, the admin copies the new link into
their reply.

The rotation records `link_resent` with the admin actor. The raw token is
never stored, logged, or placed in an audit diff. The action is
`Admin::RotateAccessLink`.

### 4.10 Safe edits

Editable on a submitted booking:

- `contact_name`, `contact_email`, `contact_phone`;
- `special_notes`.

Not editable anywhere in v1:

- dates, lodge, booking kind, bed requests, allocations;
- totals, snapshots, line items, payments, cancellation rows, audit events;
- `is_member_booking` and `member_work_party_credits`.

The last two are snapshotted inputs to the price. Changing them after
pricing would desynchronise the booking from its snapshot, and re-pricing
is not built. A member-flag mistake is corrected by cancelling and
rebooking, not by editing.

Contact and note edits go through `Admin::UpdateBookingDetails`, which
whitelists the four fields and wraps the save in `with_audit_actor`. The
model's `record_attribute_change_event` already writes
`contact_details_changed` or `notes_updated` and applies the PII
fingerprint rule. Do not bypass it with `update_columns`.

### 4.11 Configuration

Each entity gets index, show, new, edit, and a guarded delete or
deactivate. Forms carry the domain warning that makes the consequence
visible.

| Entity | Form requirements |
|---|---|
| Lodge | Identity, address and contact fields, `active`. Deactivating stops new bookings and keeps history. |
| Bed | Lodge, kind select from `Bed::KINDS`, label, capacity prefilled from `Bed::DEFAULT_CAPACITY` but editable, `active`. Deactivating a bed with future assignments warns but does not release them. |
| AccommodationType / LodgeAccommodationType | Plain CRUD. A type a lodge does not offer cannot be booked. |
| Policy | The per-lodge switches. State plainly that `allows_bed_target = false` means "whole lodge only" and `allows_whole_target = false` means "beds only". Show the pricing table pin. One policy per lodge. |
| PricingTable | Scope (lodge or accommodation type), validity, active, and a structured `cells` editor. Render one input per `(price_basis, night_type)`: bed/lodge by weekday/Saturday. Missing cells are allowed but marked "not priceable". Non-negative decimals only. |
| PricingOverride | Scope, dates, effect type and value, price-basis and member-tier multi-selects (the tier field says a restricted override does not apply to non-members), priority, booker-facing description, internal notes. Set `created_by_admin` from the session. |
| MemberDiscount | Code, display name, credit range, percentage, lodge/type scope, validity, active, description. Warn when two active tiers overlap on credits; the resolver's specificity still decides, but the admin should see the collision. |
| CancellationPolicyRule | Name, description, day range, percentage, priority, lodge/type, validity, default flag. Below the form, render the "next 90 days" outcome so the admin sees which rule wins for each day. |
| LodgeClosure | A date range and one of two scopes: the whole lodge, or N beds of a kind. The admin never picks individual beds; see §14.2. One row per date per scope, created in a transaction. Skip existing rows and report created/skipped. Warn when a held booking falls inside the range: a new closure does not cancel it. A delete-by-range action does the inverse. |
| AdminUser | Create, edit name/email/active, set password. Role is fixed to `super_admin`. Refuse to deactivate yourself or the last active admin. Never destroy an admin; bookings reference the id. |
| BookingEvent | Read-only index, filterable by type and actor, linking to the booking. No edit, no delete. |

Configuration writes are not audit-trailed in v1. Only booking writes are.
Say so in the UI footer if the club expects otherwise. Adding an admin
action log is a later slice, not a silent promise.

### 4.12 Availability calendar

A read-only grid. Rows are lodges, columns are dates, one month per page,
with previous/next controls. Each cell shows free beds out of active beds
for that night, or "closed" when a whole-lodge closure applies. A cell that
is over-subscribed (assignments plus closures exceed active beds) is
flagged, because a closure added after a booking can create that state.

Clicking a cell opens the day detail: the bookings holding beds that night,
the closures in force, and a link to close or reopen dates prefilled for
that lodge and date. The grid comes from three grouped queries, not a
per-cell query: active bed counts, assignments per lodge per night, and
closures per lodge per night. At this scale no summary table is needed.

### 4.13 Audit and exception queues

- **Audit viewer.** `BookingEvent` index and the panel on booking detail.
- **Unapplied charges.** `CheckoutAttempt` rows with
  `application = unapplied`, showing the reason, amount, booking, and
  attempt. Read-only in v1. Refund resolution is the Stripe slice. The
  queue exists so money is never invisible.
- **Lapsed holds.** `pending_payment` rows with an expired
  `pending_expires_at` that the sweep has not yet processed. Normally
  empty; a non-empty page is an operational alarm.

---

## 5. Data shape and writes

### 5.1 Action, service, transition, event

| Action | States | Service | Transition | Events |
|---|---|---|---|---|
| Approve | `pending_admin_approval` | `Admin::ApproveBooking` | `approve!` | `admin_approved` |
| Decline | `pending_admin_approval` | `Admin::DeclineBooking` | `decline!` via `BookingReleaser` | `admin_declined`, `beds_released` |
| Cancel | `pending_payment`, `pending_admin_approval`, `confirmed` | `BookingCanceller` | `cancel!` via `BookingReleaser` | `cancelled`, `beds_released`, `refund_processed` |
| Record payment | `pending_payment` | `Payments::RecordManualPayment` | `confirm!` | `payment_succeeded`, `confirmed` |
| Mark not received | `pending_payment` | `Admin::FailPayment` | `abandon!` via `BookingReleaser` | `payment_failed`, `status_changed`, `beds_released` |
| Re-send link | any submitted | `Admin::RotateAccessLink` | none | `link_resent` |
| Edit contact/notes | any submitted | `Admin::UpdateBookingDetails` | none | `contact_details_changed` / `notes_updated` |
| Complete | `confirmed` and `end_date` passed | `Admin::CompleteBooking` | `complete!` | `status_changed` |

Every one of these runs inside `booking.with_audit_actor(kind: "admin",
identifier: admin.id)`. Approve and decline also need the reason in the
event notes. Add a small `Booking#with_event_notes(notes)` helper, used the
same way as `with_audit_actor`, so `record_event` can pick up a note without
threading keyword arguments through every AASM callback.

### 5.2 `Payments::RecordManualPayment`

This is the one new writer in the ledger.

```ruby
payments = Payments::RecordManualPayment.new(
  booking,
  admin: current_admin_user,
  amount: nil,          # nil means the booking total; v1 refuses anything else
  received_on: Date.current,
  bank_reference: params[:bank_reference]
)
payment = payments.call
```

Guards, under `booking.with_lock`:

1. the booking is `pending_payment`;
2. `pending_expires_at` is present and still in the future;
3. no applied charge exists;
4. the amount equals `booking.total` (or is nil, meaning the total).

It writes one `Payment` with `kind: charge`, `status: succeeded`,
`processor: manual`, `applied_at: now`, the amount and currency, the bank
reference as `external_id`, and a small `raw_response` naming the admin and
the received date. It records `payment_succeeded` and calls `confirm!`.

The partial unique index on one applied charge per booking remains the
database backstop. A second call returns the existing charge when the
amount matches and raises `Payments::AlreadyCharged` when it does not.
A call against a booking already `confirmed` by this payment is a no-op,
not an error.

### 5.3 The manual hold window

The current 32-minute hold exists for hosted card checkout. A bank transfer
takes days. If the club runs with `PAYMENT_PROCESSOR=manual` (the default
when no provider is configured), a 32-minute hold would abandon most
bookings before the money arrives.

Add one configurable window:

```ruby
# Payment provider is the authority on how long a pending hold lives.
Payments.pending_hold_window
# manual / unconfigured -> Booking::MANUAL_PAYMENT_WINDOW (7 days)
# stripe / stub / fake  -> Booking::PENDING_HOLD_WINDOW   (32 minutes)
```

`BookingSubmitter#transition!` uses it. `AbandonStaleHolds` needs no change:
it already abandons by the stored `pending_expires_at`. Tests that exercise
the 32-minute path pin the provider explicitly.

**Dependency.** With a manual provider, the public payment screen is
unavailable. The bearer-token access page must show the club's bank
account details, the booking reference as the payment reference, and the
amount, whenever the booking is `pending_payment` and no online provider
is configured. This is a small public-flow addition, but without it the
admin workflow has nothing to point the guest at. It ships in Phase 2 with
the manual payment writer.

### 5.4 What stays where

- Models stay free of admin concepts. No `admin?` branches in `Booking`.
- Controllers parse params, call one service, render. No state logic.
- Query objects under `app/queries/admin/` own the dashboard, approval
  queue, booking search, and availability grid. They are read-only.
- Views render. They never call `update` or `update_attribute`.

### 5.5 Schema changes

**No migration is required for the workflow itself.** `admin_users`,
`bookings`, `payments`, and `booking_events` already carry the fields.

One model change is needed:

- add `manual` to `Payment.processor` (`stub: 0`, `stripe: 1`,
  `manual: 2`). The column is an integer with no check constraint, so no
  migration.

Three small model changes support the workflow:

- `Booking#with_event_notes` (audit notes for approve/decline/fail);
- `Booking::MANUAL_PAYMENT_WINDOW` and `Payments.pending_hold_window`, so
  the hold length follows the payment mode;
- `AdminUser` password length validation (12 characters minimum) and a
  `last_login_at` update in the session controller.

If a later slice adds admin sessions in the database or an admin action
log, that is a separate migration.

---

## 6. Authorization and security

- **Authentication.** `AdminUser` + `has_secure_password` + a server-side
  session. No Devise, matching the stack's no-Devise decision. ActiveAdmin
  is not required for authentication and is not used (see D1).
- **Authorization.** One role in v1. Every `/admin` request requires an
  active admin. There are no member accounts to confuse with admin
  accounts, and no API surface.
- **Session.** `reset_session` on login, 12-hour logical expiry, secure
  and HTTP-only cookie in production, `SameSite=Lax`, CSRF on every
  non-GET request, logout by `DELETE`.
- **Brute force.** Rate-limit login. Do not reveal whether the email or
  the password was wrong. An inactive account gets the same message.
- **PII.** No CSV or spreadsheet export in v1. No ActiveAdmin-style
  comments table. Admin pages send `no-store`. The audit diff rule already
  keeps PII values out of the trail. `filter_parameters` already filters
  `:passw`, `:email`, `:token`, and `:secret`.
- **Secrets.** The bootstrap password comes from the environment, never a
  seed literal. `.env` is gitignored; production uses
  `/etc/bookings/bookings.env`.
- **Audit.** Every booking write names the admin. Configuration writes are
  not audited in v1.

---

## 7. Guardrails

These are the rules a reviewer should check on every admin change.

1. **No generic booking CRUD.** Only index, show, and named actions.
   There is no form that writes `status`, totals, snapshots, or
   allocations.
2. **Services are the only writers.** A controller that calls
   `booking.update!` for anything other than the four safe fields is a bug.
3. **State guards are server-side.** Hiding a button is not a guard. Each
   service re-checks the state under a lock and raises a domain error.
4. **Every action is attributable.** No admin write without
   `with_audit_actor`. No event with `actor_kind = guest` caused by an
   admin.
5. **No destructive booking delete.** Cancelled and abandoned bookings
   stay. Drafts never reach the console.
6. **Configuration deletes are safe.** Use `restrict_with_error` or
   deactivate. A lodge, bed, or policy referenced by history is never
   destroyed.
7. **PII does not leave the session.** No exports, no pasted contact lists,
   no admin comments.
8. **Money is never edited.** A wrong manual payment is corrected by a
   refund row in a later slice, not by changing the charge.

---

## 8. Decisions

| # | Decision | Rationale |
|---|---|---|
| D1 | Build the admin on the existing Rails + Hotwire stack, not ActiveAdmin | As of December 2026, ActiveAdmin 3.5.2 on Rails 8.1 + Propshaft still fails to load `active_admin.css` upstream (issue #8860, unresolved; 3.5.2 has no asset fix). The workarounds are switching the app to Sprockets, vendoring precompiled CSS, or pinning a fork. All three add maintenance risk for a small app whose booking writes must be custom services anyway. Config CRUD is simple enough to build directly. If the team overrides this, the workflow, services, and phases are unchanged; only the view layer is replaced. |
| D2 | Auth is `AdminUser` + `has_secure_password` + session | No Devise. The model, password digest, and active flag already exist. |
| D3 | One `super_admin` role in v1 | Matches domain §3.16. No permission UI that cannot be enforced. |
| D4 | Bookings are read-only plus service actions | A generic edit form would bypass the state machine and the audit trail (stack §4.11). |
| D5 | Manual bank-transfer payment is a first-class ledger write | The club's real flow is bank transfer confirmed by hand (domain §3.17). `Payment#processor = manual` records it truthfully. |
| D6 | The pending hold is provider-dependent: 7 days manual, 32 minutes card | A 32-minute hold cannot coexist with a bank transfer. The window belongs to the payment mode, not to the booking. |
| D7 | The approval hold has no expiry; approval starts the 24-hour payment window | Matches domain §4.4. The queue, not a timer, manages staleness. |
| D8 | Only contact fields and special notes are editable | Dates, kinds, member flags, and credits are priced inputs. Re-pricing is unresolved, so edit is cancel-and-rebook. |
| D9 | Re-send rotates the link and shows it once; no email in v1 | The raw token is never stored. Email is a separate slice. |
| D10 | Cancellation always goes through `BookingCanceller` with the admin actor | It owns the refund rule, the snapshot, the bed release, and the audit ordering. |
| D11 | Completion is a manual admin action in v1 | There is no completion sweep. A confirmed booking past its end date is still `confirmed`. |
| D12 | Unapplied charges are a read-only queue in v1 | Refund processing is the Stripe slice (`12` §14 D4). The queue prevents invisible money. |
| D13 | Flat-rate override, re-pricing, cancellation reversal, refund correction, and booking-on-behalf stay out | The services do not exist, and the first two would bypass or break the pricing snapshot. |
| D14 | No CSV export and no admin comments in v1 | Both are PII exfiltration or untracked-write risks with no operational need at this scale. |
| D15 | Configuration writes are not audit-trailed in v1 | The domain's audit trail is booking-scoped. Stating the limit is better than implying coverage. |

---

## 9. Implementation plan

Each phase ends with its tests green and `bin/rubocop` clean. Do not start a
phase until the previous one passes.

### Phase 0: Admin foundation (0.5 to 1 day)

- `namespace :admin` routes, login/logout, `Admin::BaseController`,
  `current_admin`, `require_admin!`, 12-hour session check, `no-store`.
- `AdminUser` password length validation, `last_login_at` update.
- `bin/rails admin:create[email,name]` with `ADMIN_PASSWORD`.
- Shared admin layout and CSS, pagination helper, flash and error partials.
- **Framework gate:** if D1 is overridden, install the admin framework
  here and prove `/admin` renders under Rails 8.1 + Propshaft before
  building screens. A failure at this gate is the signal to keep D1.
- Tests: sign-in/out, wrong password, inactive account, session expiry,
  rate limit, unauthenticated redirect, CSRF on login and logout.

### Phase 1: Read-only console (1 to 2 days)

- `Admin::BookingsController#index` and `#show`, scopes, filters, search,
  pagination, and the eight detail panels.
- `Admin::ApprovalsController#index`, `Admin::DashboardController#show`,
  `Admin::BookingEventsController#index`, and the unapplied-charge and
  lapsed-hold queues.
- Query objects: `Admin::BookingSearch`, `Admin::Dashboard`,
  `Admin::ApprovalQueue`.
- Tests: scope and filter behaviour, drafts excluded, panel content for
  each state, unapplied charge visible, authorization on every route.

### Phase 2: Booking actions (2 to 3 days)

- `Admin::ApproveBooking`, `Admin::DeclineBooking`,
  `Admin::FailPayment`, `Admin::RotateAccessLink`,
  `Admin::UpdateBookingDetails`, `Admin::CompleteBooking`.
- `Payments::RecordManualPayment`, `Payment#processor` adds `manual`,
  `Payments.pending_hold_window`, `BookingSubmitter` uses it, and
  `BookingCanceller` writes a refund with the charge's processor.
- `Booking#with_event_notes`.
- Forms and confirmations for approve, decline, cancel with override,
  record payment, mark not received, re-send link, edit contact/notes,
  complete.
- Public dependency: bank-transfer instructions on the token access page
  when the provider is manual.
- Tests: every service guard, idempotency, actor attribution, event notes,
  the hold window by provider, the public instructions, and system flows
  for approve, record payment, cancel, and re-send.

### Phase 3: Configuration CRUD (2 to 3 days)

- Controllers, forms, and validations for Lodge, Bed, AccommodationType,
  LodgeAccommodationType, Policy, PricingTable (with the cells editor),
  PricingOverride, MemberDiscount, CancellationPolicyRule, LodgeClosure
  (range create and range delete), AdminUser.
- Warnings: overlapping member tiers, missing price cells, closures over
  held bookings, deactivating a bed with future assignments.
- Tests: each form's happy path and validation failure, range closure
  creation and skipping, last-admin protection, policy consequence copy.

### Phase 4: Availability calendar and polish (1 to 2 days)

- `Admin::AvailabilityController#index` and the grid, day detail, and
  month paging.
- Nav counts, empty states, "nothing to do" dashboard state, booking
  timeline rendering.
- Tests: grid counts against seeded assignments and closures, over-booked
  cell flag, day detail, month boundaries, and query count (no N+1).

### Phase 5: Hardening (1 day)

- Authorization sweep: every admin route is behind `require_admin!`, and
  every write is service-backed.
- Brakeman, `bin/rubocop`, full `bin/rails test`, `bin/e2e`.
- Seed/bootstrap documentation and a short ops runbook for the admin
  account and the manual payment flow.
- Update `STATUS.md` and `TODO.md`.

### File map

```
config/routes.rb
app/controllers/admin/base_controller.rb
app/controllers/admin/sessions_controller.rb
app/controllers/admin/dashboard_controller.rb
app/controllers/admin/bookings_controller.rb
app/controllers/admin/approvals_controller.rb
app/controllers/admin/booking_events_controller.rb
app/controllers/admin/availability_controller.rb
app/controllers/admin/{lodges,beds,accommodation_types,policies,
  pricing_tables,pricing_overrides,member_discounts,
  cancellation_policy_rules,lodge_closures,admin_users}_controller.rb
app/services/admin/{approve_booking,decline_booking,fail_payment,
  rotate_access_link,update_booking_details,complete_booking}.rb
app/services/payments/record_manual_payment.rb
app/queries/admin/{booking_search,dashboard,approval_queue,availability_grid}.rb
app/views/admin/**
app/assets/stylesheets/admin.css
lib/tasks/admin.rake
test/controllers/admin/**
test/services/admin/**
test/services/payments/record_manual_payment_test.rb
test/queries/admin/**
test/system/admin/**
```

---

## 10. Test plan

**Service tests** are the core. Each guard gets a test that fails without
it: wrong state, lapsed hold, duplicate payment, wrong amount, inactive
admin, stale refund preview, missing override reason, duplicate decline.

**Request tests** prove the boundary: unauthenticated and inactive admins
are redirected, legal actions render, illegal actions are absent and
refused, no booking form writes protected fields, and no export route
exists.

**System tests** drive the three flows the club actually performs:

1. sign in, open the approval queue, approve, see the booking awaiting
   payment with a hold deadline;
2. record a bank transfer, see the booking confirmed and the charge in the
   ledger with the admin in the audit trail;
3. cancel with an override, see the preview change, submit, and see the
   cancellation, the refund row, and the released beds.

**Query tests** pin the dashboard counts, approval ordering, booking search
filters, and the calendar arithmetic, including the over-booked cell.

No test stubs a service under test. The admin actions run the real services
against the real database.

---

## 11. Acceptance criteria

- An admin can sign in, see the approval queue, and approve or decline a
  whole-lodge request. Approval sets a 24-hour payment window. Decline
  releases the beds.
- An admin can record a full bank transfer for a `pending_payment` booking.
  The booking becomes `confirmed`, one applied charge with `processor:
  manual` exists, and the audit trail names the admin.
- A second record-payment submit does not create a second charge.
- An admin can cancel with a refund override. The cancellation, refund
  row, snapshot, bed release, and events are written together, and the
  override reason is required when the amount changes.
- An admin can re-send the access link. The old link stops working, the new
  URL is shown once, and no raw token is stored or logged.
- An admin can correct contact details and notes. The change is audited
  with a PII fingerprint, not the value.
- Every booking change names the admin in `BookingEvent`.
- Drafts, payments, snapshots, and audit events cannot be edited or
  deleted through the admin.
- Unauthenticated and inactive admins cannot reach any `/admin` page.
- The public access page tells a manual-payment guest how to pay.
- `bin/rails test`, `bin/rubocop`, and `bin/e2e` are green.

---

## 12. Non-goals and deferred work

- Transactional email. Re-send shows a link; nothing is sent.
- Stripe admin actions and provider refunds. The refund row is a ledger
  entry, not a provider call.
- Partial payments, deposits, and staged refunds.
- Re-pricing, date changes, bed-mix changes, and flat-rate overrides.
- Cancellation reversal and refund correction.
- Admin-created bookings on a member's behalf and companion links.
- Named-bed selection.
- Roles beyond `super_admin`.
- Reporting, revenue analytics, and exports.
- Configuration change auditing.
- A durable admin action log.

## 13. Open business questions

1. **Manual hold length.** Seven days is proposed. The club should confirm
   how long it will hold beds for a bank transfer before releasing them.
2. **Partial payments.** v1 records the full total only. If deposits are
   real, say so before Phase 2.
3. **Approval notifications.** With no email, the queue is the only alert.
   Is "someone checks `/admin` daily" acceptable until email ships?
4. **Date changes.** v1 cancels and rebooks. Confirm that is acceptable for
   a member who wants to move a booking by a day.
5. **Bank details and payment copy.** The public instructions need the
   club's account number, reference format, and wording.
6. **Config audit expectations.** If the committee expects a record of who
   changed a rate, D15 needs revisiting before launch.
7. **Admin roster.** Still open in `TODO.md`. It decides whether a single
   role is enough.

## 14. Addendum: per-bed first (2026-12-07)

### 14.1 What the first slice covers

In scope: bed-kind bookings, date closures, bed and lodge inventory, manual
payments, cancellation, link re-send, contact edits, availability calendar,
pricing and policy configuration.

Out of scope: whole-lodge bookings and their approval workflow. Whole lodge
is turned off in every policy for now. The seeds already ship
`allows_whole_target: false`, and the data migration
`20261207000001_disable_whole_lodge_bookings` turns it off on every
existing policy row. The public form stops offering the product because
`Public::LodgeAvailability#whole_lodge_offered?` reads the policy, and
`TargetResolver` refuses a crafted whole-lodge request. No approval queue
is needed in this slice.

Re-enabling later is a deliberate policy change plus the whole-lodge slice.
Set `allows_whole_target = true` on the policy for the date range that
should offer it.

### 14.2 Closures: two forms, one writer

| Form | Inputs | Result |
|---|---|---|
| Block the whole lodge | First night, last night, reason, notes | One `LodgeClosure` per night with `bed_id` nil |
| Block N beds of one kind | First night, last night, bed kind, count, reason, notes | One row per chosen bed per night |

There is no specific-bed form and no bed picker. The admin asks for a
general block. The system chooses the beds.

All forms share one service, `Admin::CreateClosureBatch`. The service:

1. takes the same lodge advisory lock as `BookingSubmitter`;
2. re-checks the dates, the beds, and the assignments under the lock;
3. picks the beds for the N-bed form: free beds of the chosen kind for
   every night, ordered by capacity then label then id;
4. writes the rows with one `closure_batch_id` and the acting admin;
5. skips rows that already exist and reports how many it created and
   skipped.

The preview before submit shows:

- the number of nights, using first night and last night inclusive;
- free beds by kind before and after, so the admin sees the capacity
  reduction;
- the beds the service will close, with their labels, for the N-bed form;
- people capacity affected, which matters when the kind is not a bunk;
- conflicting bookings, with links, when any chosen bed is assigned.

Guards:

- Refuse a closure over a bed that has a `BedAssignment` on any night in
  the range. The admin cancels the booking first. This keeps "assignments
  plus closures never exceed active beds" true.
- Refuse an N-bed block when fewer than N beds of that kind are free for
  every night, and say which nights fall short.
- Refuse a whole-lodge block when any active or inactive bed in the lodge
  has an assignment on any night in the range.
- Refuse a last night before the first night, and a first night in the
  past.
- The reason is required. Notes are optional.
- Deactivated beds are excluded from the free set. A whole-lodge closure
  still covers them through the nil `bed_id`.

Data shape:

- Add `closure_batch_id` (uuid, indexed, nullable) to `lodge_closures`.
- Add `created_by_admin_id` (uuid, foreign key, indexed, nullable).
- Add a partial unique index on `(lodge_id, date) WHERE bed_id IS NULL`.
  The existing unique index treats nulls as distinct, so it does not stop
  duplicate whole-lodge rows.
- Do not add a `bed_count` column. A count is an input to the batch, and
  the rows record which beds were actually closed.

Undo and edit:

- Undo deletes every row with the batch id.
- Edit deletes the old batch and creates a new one in one transaction. If
  the new range conflicts, the old batch stays.
- There is no per-row edit. A correction is a batch edit.

Calendar:

- Each lodge-night cell shows free beds by kind, not only a total.
- A whole-lodge closure shows "closed".
- A bed-specific closure shows the reduced count.
- An over-subscribed cell is a bug signal, not a normal state.

### 14.3 Other workflows worth building, ranked

Daily operations:

| Workflow | Why | Slice |
|---|---|---|
| Awaiting-payment queue, oldest first | Bank transfers need chasing | First |
| Record manual payment | The club's real money flow | First |
| Mark not received | Frees beds when the money never arrives | First |
| Cancel with preview and override | Refund policy is configurable | First |
| Re-send access link | The only lost-link recovery | First |
| Correct contact details and notes | The guest cannot edit them | First |
| Arrivals and departures day sheet | The lodge needs today's list | First |
| Audit timeline | Every write is already recorded | First |
| Complete a booking | No completion sweep exists | First |
| Unapplied charges queue | Money taken without a confirmed booking | First, read-only |
| Refund owed versus refund sent | The ledger currently writes the refund as succeeded before the bank transfer | Next |
| Reassign a booking's bed | Guests ask for a specific bed, or a bed breaks | Next |
| Extend a hold | The transfer is late and the guest has called | Next |
| Bed occupancy grid | Housekeeping and bed-level support | Next |
| Duplicate booking warning | Same email and overlapping dates | Next |
| Booking on behalf, group hold | A closure cannot convert into a booking | Later |

Inventory and dates:

| Workflow | Why | Slice |
|---|---|---|
| Block and reopen the whole lodge | Maintenance, private use, closed season | First |
| Block and reopen N beds of a kind | Reduce capacity without taking the lodge off sale | First |
| Bed CRUD, including kind and capacity | The inventory is the product | First |
| Lodge CRUD and active toggle | Deactivation stops new bookings | First |
| Season closure preset | The same whole-lodge form with `closed_season` | First |
| Import a list of dates | School holidays and bulk maintenance | Later |
| Hold beds for a group | Needs an admin-created booking to convert the hold | Later |

Money and pricing:

| Workflow | Why | Slice |
|---|---|---|
| Manual payment ledger | See above | First |
| Price checker for a sample stay | Verify a new rate card before publishing it | First |
| Pricing tables and cells editor | Set bed and lodge rates | First |
| Pricing overrides | Specials and one-off discounts | First |
| Member discount tiers | Credits drive the price | First |
| Cancellation rules plus a day-by-day preview | See which rule wins before saving | First |
| Provider refunds | Stripe slice | Later |
| Partial payments and deposits | Not modelled | Later |
| Flat-rate override | `BookingPricer` refuses it today | Later |

Configuration and hygiene:

| Workflow | Why | Slice |
|---|---|---|
| Policy switches and pricing-table pin | Controls what may be booked | First |
| Accommodation types and lodge offerings | Optional type on a bed booking | First |
| Admin users and password reset | Access control | First |
| Data-quality checks | Missing price cells, overlapping tiers or rules, beds with no label | Next |
| Configuration change audit | Closures and rates are consequential | Next, decide |
| Roles beyond `super_admin` | Still open in `TODO.md` | Later |

Deferred by the domain: date changes and re-pricing, cancellation reversal,
refund correction, waitlists, reporting, exports, and multi-lodge moves.

### 14.4 Revised phases

| Phase | Work | Verification |
|---|---|---|
| 0 | Admin auth, session, bootstrap task, layout | Sign-in and access tests |
| 1 | Read-only per-bed console: index, detail, audit, day sheet, dashboard, calendar | Search, panels, calendar arithmetic |
| 2 | Closure batches and bed inventory | All three closure forms, conflicts, undo, lock race |
| 3 | Manual payment, mark not received, cancel with override, re-send link, contact edits, complete | Service guards and system flows |
| 4 | Pricing, discounts, cancellation rules, policy, price checker | Price and refund preview tests |
| 5 | Refund owed/sent, data-quality checks, hardening | `bin/ci`, `bin/e2e` |

### 14.5 New decisions

| # | Decision | Rationale |
|---|---|---|
| D16 | Ship per-bed bookings first and turn whole lodge off in every policy | Seeds already ship false, and a data migration turns it off on existing rows. The public flow then stops offering the product, so no approval queue is needed and no request is stranded. |
| D17 | Materialise closures as one row per bed per night | The domain already models closures that way, and availability already reads them. A `bed_count` column would add a second availability rule. |
| D18 | Closure writes take the lodge advisory lock and refuse over assigned beds | A closure and a submit race for the same inventory. The lock serialises them, and the refusal keeps over-subscription out of the data. |
| D19 | The N-bed form picks the beds for the admin | The admin asked for a general block, not bed selection. A deterministic choice of free beds of the kind keeps the rows concrete without adding a decision to the workflow. |
| D20 | Add `closure_batch_id`, `created_by_admin_id`, and a partial unique index for whole-lodge rows | A batch is the unit of undo and the only readable way to show a range. The null `bed_id` needs the partial index. |
| D21 | Decide refund owed versus refund sent before enabling manual refunds | `BookingCanceller` writes a succeeded refund row at cancellation. A bank transfer has not happened yet at that point. |
| D22 | A group hold is an admin-created booking, not a closure | A closure removes the beds from sale, so the group cannot book them. Do not sell a hold the system cannot convert. |

## 15. References

- `01-domain-model.md` §3.16 (AdminUser), §3.17 (Payment), §4 (state
  machine and holds), §7 (access), §8 (email surface), §9 (audit), §10
  (PII).
- `03-stack.md` §4.11 (the original ActiveAdmin sketch), §4.11a
  (availability calendar).
- `07-cancellation-services-plan.md` D13 (reversal deferred).
- `08-booking-creation-plan.md` D6 (`requires_admin_approval` not yet
  authoritative), D13 (approval window).
- `10-payments-plan.md`, `12-payment-confirmation-states.md` §5.4 to §5.5
  (unapplied charges), §14 D3 to D4.
- Upstream asset issue: activeadmin/activeadmin#8860.
