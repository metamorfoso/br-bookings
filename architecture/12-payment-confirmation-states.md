# Payment confirmation state model

**Status:** proposed, not implemented
**Last updated:** 2026-12-05
**Related:** `10-payments-plan.md`, `11-stripe-integration-notes.md`,
`08-booking-creation-plan.md`, `01-domain-model.md`
**Amends:** the hold window in `01-domain-model.md` §4.4. Amends
`10-payments-plan.md` D5, D7, D8, D10, and D13, and the payment edge cases in
its §13. Amends `11-stripe-integration-notes.md` §5.1, §5.2, and §5.4.

This note models the page a guest sees at the Stripe `success_url` and the
records behind it. The browser return and the Stripe webhook are independent
asynchronous paths. The page reads a local attempt record, not live provider
state. One Checkout Session is one attempt. Provider outcome and booking
application are separate dimensions.

> **Diagram:** `payment-confirmation-states.html`. It explains how Stripe
> works, what that requires from our system, and the records and page states
> that follow.

## 1. Scope

In scope:

- the `GET /bookings/payment/return?session_id=...` page,
- the `GET /bookings/payment/status?session_id=...` polling endpoint,
- the `checkout_attempts` record and its state machine,
- how application to the booking is recorded,
- how the page projects a state from the attempt and the booking,
- reconciliation from the return page, the webhook, and a periodic job,
- the provider seam and the test fake,
- the token handoff after confirmation.

Out of scope:

- Stripe webhook transport details, covered in
  `11-stripe-integration-notes.md`,
- the `cancel_url` page,
- cancellation after confirmation,
- transactional email,
- refund processing.

## 2. Current implementation

The current flow is Stripe-shaped but uses a local stub.

| Piece | Current state |
|---|---|
| `Public::PaymentsController#start` | Creates a `Payments::StubCheckout` session and redirects to its `url` |
| `Public::PaymentsController#stub` | Renders the fenced test provider page |
| `Public::PaymentsController#create` | Captures synchronously, then redirects to `success_url` |
| `Public::PaymentsController#return` | Redirects to the token page if `booking.confirmed?`, otherwise back to the stub page |
| `Payments::CheckoutSession` | Has `id`, `booking`, `url`, `success_url`, `cancel_url`, `client_reference_id`, `expires_at`, `payment_status`. It has no `status` or `payment_intent_id`. |
| `Payments::StubCheckout.find` | Returns `nil` for an unknown, tampered, or expired session id. It cannot tell the three apart. |
| `Payments::Capture` | Returns the first succeeded charge, raises a domain error on a booking it cannot confirm, and writes nothing for a failed or late charge. |
| `Payment` | Has no `checkout_attempt_id` or `applied_at`. The partial unique index allows one succeeded charge per booking, so a second real charge cannot be recorded. |
| `checkout_attempts` | Does not exist. |
| Real webhook | Not implemented. |
| `ProcessPaymentJob` | Not implemented. |

The stub captures before the browser reaches `success_url`, so it never
exercises the real race. `PaymentsController#return` assumes confirmation has
already happened. Under Stripe, that is not guaranteed. Section 5.7 replaces
the synchronous stub with a provider that behaves like Stripe: it records the
payment, delivers a signed event, and redirects without confirming.

The bearer token stays in the browser session until the booking is confirmed.
The return action rotates the token when the browser session has none, so a
return in another browser can still produce a live link. That rotation is a
side effect on a safe GET and it invalidates any earlier link. Section 10
removes it.

## 3. The race

After payment, Stripe does two independent things:

1. Sends `POST /webhooks/stripe` to our server.
2. Redirects the browser to `success_url`.

Either can arrive first. Stripe waits up to 10 seconds for a normal webhook
endpoint to respond to `checkout.session.completed` before redirecting the
browser. Organization endpoints and the Stripe CLI do not wait. Stripe retries
failed webhook deliveries for up to three days in live mode. Delivery order is
not guaranteed.

The return page therefore reconciles the session once, renders a temporary
state if capture has not happened, and polls a local status endpoint. The
status endpoint never calls Stripe. The development stub reproduces both
delivery orders, so development exercises the same race as production.

## 4. Inputs from Stripe

### Browser

The browser receives a redirect to `success_url` or `cancel_url` with the
Checkout Session id. It receives no payment state. The success page must look
the session up server-side.

### Checkout Session fields

| Field | Values | Meaning |
|---|---|---|
| `id` | `cs_...` | Opaque session id. The reconciliation key. |
| `status` | `open`, `complete`, `expired` | `complete` does not mean paid. `expired` means no further processing. |
| `payment_status` | `unpaid`, `paid`, `no_payment_required` | Whether funds are available. This is the fulfillment field. |
| `payment_intent` | PaymentIntent id | Reconciliation and support reference. |
| `client_reference_id` | our booking id | Links the attempt to the booking. Never the confirmation token. |
| `expires_at` | timestamp | When an open session stops accepting payment. Minimum 30 minutes after creation, maximum 24 hours. |
| `amount_total`, `currency` | integer, string | Provider-side amount and currency. Compare with the booking snapshot. |

`payment_status = no_payment_required` appears for `setup` mode and for
sessions with a zero amount, such as a fully discounted total. This
application creates `payment` mode sessions with a positive total, so treat the
value as unexpected if it appears.

### Webhook events

- `checkout.session.completed`
- `checkout.session.async_payment_succeeded`
- `checkout.session.async_payment_failed`
- `checkout.session.expired`

For delayed payment methods, `checkout.session.completed` can arrive with
`payment_status = unpaid`. The session is `complete`, and the funds settle later
through `async_payment_succeeded` or `async_payment_failed`. A session that is
already `complete` does not later expire. Settlement ends in one of the async
events, not in `checkout.session.expired`.

## 5. The model

### 5.1 Three layers

| Layer | Owner | Stored | Answers |
|---|---|---|---|
| Provider truth | `checkout_attempts` | `provider_status`, `payment_status`, `outcome` | What did Stripe say, and what did we conclude? |
| Booking application | `checkout_attempts.application`, `payments` | `applied_at`, `payment_id` | Did the payment change the booking? |
| Page projection | `Payments::ReturnStatus` | nothing | What does the guest see? |

Provider truth is monotonic. Booking application is a second dimension. The
page is a pure function of the two, the booking row, and one transient input:
the retrieve error from the current request. Nothing else is read at render
time.

### 5.2 Attempt record

Add `checkout_attempts`.

| Column | Type | Purpose |
|---|---|---|
| `booking_id` | uuid, not null | The booking the session belongs to. |
| `provider` | enum | `stub` or `stripe`. |
| `session_id` | string, not null | The provider session id. |
| `payment_intent_id` | string | Provider payment id, when present. |
| `provider_status` | enum | `open`, `complete`, `expired`. |
| `payment_status` | enum | `unpaid`, `paid`, `no_payment_required`. |
| `outcome` | enum | `pending`, `paid`, `failed`, `expired`. Local conclusion. |
| `application` | enum | `pending`, `applied`, `unapplied`, `reversed`. |
| `application_reason` | enum | `duplicate`, `hold_expired`, `not_payable`, `cancelled`, `abandoned`, `amount_mismatch`. Null unless `unapplied`. |
| `applied_at` | datetime | When the charge confirmed the booking. |
| `superseded_at` | datetime | When a newer attempt replaced this one. |
| `last_event_id` | string | Last Stripe event applied to this row. |
| `payment_id` | uuid | The `Payment` row this attempt produced. |
| `provider_amount` | integer | `amount_total` in minor units. Compared with the booking total. |
| `provider_currency` | string | The session's `currency`. Compared with the booking currency. |
| `provider_expires_at` | datetime | The session's `expires_at`. Used by the reconciliation job and the hold invariant. |
| timestamps | | |

Indexes:

```ruby
add_index :checkout_attempts, %i[provider session_id], unique: true
add_index :checkout_attempts, :booking_id,
  unique: true,
  where: "superseded_at IS NULL",
  name: "index_checkout_attempts_on_one_live_attempt_per_booking"
add_index :checkout_attempts, %i[booking_id created_at]
add_index :checkout_attempts, %i[outcome application]
add_index :checkout_attempts, :payment_id,
  unique: true,
  where: "payment_id IS NOT NULL"
```

One live attempt per booking. A retry creates a new attempt, sets
`superseded_at` on the old one, and expires the old provider session.
Superseding runs in `ExpireCheckoutSessionJob` after the creating transaction
commits. No path writes `superseded_at` while holding the booking row, which
keeps the attempt-then-booking lock order in §7.1.

### 5.3 Attempt outcome

The outcome is monotonic. Rank the values `pending < failed = expired < paid`
and only move up. A paid event always wins, because money outranks a stale
failure or expiry delivery. A contradiction triggers an alert.

| Event | Current state | New outcome | Side effects |
|---|---|---|---|
| attempt created | none | `pending` | Provider snapshot `open/unpaid`. |
| `checkout.session.completed`, `payment_status = paid` | `pending` | `paid` | None. Application runs separately. |
| `checkout.session.completed`, `payment_status = unpaid` | `pending` | `pending` | Snapshot `complete/unpaid`. |
| `checkout.session.async_payment_succeeded` | `pending` | `paid` | None. |
| `checkout.session.async_payment_failed` | `pending` | `failed` | None. |
| `checkout.session.expired` | `pending` | `expired` | Ignore unless the snapshot was `open`. |
| booking cancelled or abandoned | application not `applied` | unchanged | Set `superseded_at`. Expire the open provider session. |
| new attempt for the same booking | outcome not `paid` | unchanged | Set `superseded_at` on the old attempt. Expire the old session. |

`superseded_at` is a flag, not an outcome. A superseded attempt that later
receives a paid event still becomes `paid` and then lands in `unapplied`.

`paid` is terminal provider truth. `failed` and `expired` are terminal unless a
paid event contradicts them. A duplicate event for the current outcome records
`last_event_id` and changes nothing else.

### 5.4 Booking application

Only a paid attempt applies. Lock the attempt, then the booking row, and
re-check `application` inside both locks.

Before the state check, compare `provider_amount` and `provider_currency` with
the booking's `total` in minor units and its `currency`. A mismatch records the
charge with `applied_at = nil`, sets `application = unapplied`, reason
`amount_mismatch`, and alerts. A wrong amount invalidates every later decision,
so it is checked first.

`ApplyPaidAttempt` calls `RecordCharge` once per paid attempt, then decides
application under the locks. `RecordCharge` is idempotent on the attempt.

| Booking state when the paid attempt applies | Result |
|---|---|
| application already `applied` or `reversed` | No-op. |
| `pending_payment`, hold valid, no applied charge | Create the charge, set `applied_at`, link `payment_id`, call `Booking#confirm!`, set `application = applied`. |
| `confirmed` by this attempt | No-op. |
| `confirmed` by another attempt | Record the charge with `applied_at = nil`, set `application = unapplied`, reason `duplicate`, alert. |
| `cancelled` or `abandoned` | Record the charge with `applied_at = nil`, reason `cancelled` or `abandoned`, alert. |
| `pending_payment`, hold lapsed | Record the charge with `applied_at = nil`, reason `hold_expired`, alert. |
| any other state | Record the charge with `applied_at = nil`, reason `not_payable`, alert. |

A business rejection is data, not an exception. The webhook returns `200`. The
charge row exists. The admin case exists even if the guest never opens the
page.

Refund processing is out of scope. When it lands, it sets
`application = reversed` and clears `applied_at` on the charge, so the
one-applied-charge index does not block a later charge. The projection already
has the `refunded` row.

The booking lock makes the hold sweep and the payment converge. If the sweep
wins, the attempt sees `abandoned` and records `unapplied`. If the payment wins,
the sweep finds a confirmed booking and does nothing.

### 5.5 Ledger

`Payment` gains `checkout_attempt_id` and `applied_at`. Replace the current
partial unique index with two invariants:

- one charge per attempt,
- one applied charge per booking.

```ruby
add_column :payments, :checkout_attempt_id, :bigint
add_column :payments, :applied_at, :datetime

add_index :payments, :checkout_attempt_id,
  unique: true,
  where: "kind = 0 AND status = 1",
  name: "index_payments_on_one_charge_per_attempt"

add_index :payments, :booking_id,
  unique: true,
  where: "kind = 0 AND status = 1 AND applied_at IS NOT NULL",
  name: "index_payments_on_one_applied_charge_per_booking"
```

A duplicate or late charge is now a real row with `applied_at = nil`. The old
`Payments::Capture` behavior of returning the first succeeded charge and
ignoring the second is removed.

The migration backfills `applied_at` from `payments.processed_at` for every
existing succeeded charge on a confirmed booking. Without the backfill the new
index holds vacuously and history reads as unapplied.

An unapplied charge keeps `status = succeeded`, because the provider did take
the money. That makes the current `Booking#succeeded_charge` ambiguous once a
duplicate exists. Rename it to `Booking#applied_charge`, scoped on
`applied_at IS NOT NULL`. Migrate the two callers in the same change:
`Payments::Capture` and `Cancellation::RefundCalculator#ensure_charge!`. Delete
the old scope and the tests that only cover it.

### 5.6 Attempt lifecycle

```text
pending  --completed (paid)-------------> paid
pending  --async_payment_succeeded------> paid
pending  --async_payment_failed---------> failed
pending  --expired----------------------> expired
pending  --completed (unpaid)-----------> pending  (snapshot complete/unpaid)

paid     --booking confirmable----------> applied
paid     --booking not confirmable------> unapplied
paid     --refund issued----------------> reversed
```

`failed` and `expired` are terminal when nothing was paid. `paid` is terminal
provider truth. Application is separate.

### 5.7 Provider seam

Every provider call goes through one object, `Payments.provider`. The
application never references the Stripe SDK outside
`app/services/payments/providers/stripe.rb`.

```ruby
class Payments::Provider
  def create_session(booking:)          # -> Payments::CheckoutSession
  def retrieve_session(session_id:)     # -> CheckoutSession or nil
  def expire_session(session_id:)       # -> void
  def parse_event(payload:, signature:) # -> Payments::Event
end
```

`retrieve_session` returns `nil` only when the provider says the session does
not exist. It raises `Payments::ProviderError` on a timeout or an HTTP error.
`parse_event` verifies the signature and returns the fields the inbox stores.

Three implementations:

| Implementation | Environment | Behaviour |
|---|---|---|
| `Providers::Stripe` | production | The Stripe SDK, 5 second timeouts, real signatures. |
| `Providers::Stub` | development | A local checkout page that talks to our webhook like Stripe. |
| `Providers::Fake` | test | In memory, scriptable order and failure, records every call. |

`Payments.provider` is set from `config.x.payments.provider` at boot. Tests
replace it with `Payments.with_provider(fake) { ... }`, which restores the
previous value. Controllers and jobs read the same reader, so tests need one
seam and nothing else. The test environment serves the app in the same process
and runs jobs inline or inside the block, so the override reaches both the
request and the job. These tests never use a separate worker process.

Services take the provider as an explicit keyword argument:

```ruby
Payments::ReconcileAttempt.new(attempt, provider: Payments.provider).call
```

The default is `Payments.provider`, so production wiring stays in one place.
A unit test passes the fake directly. A browser test swaps the reader because
it cannot pass an argument into the app server.

The stub and the fake expose `complete_session(session_id, outcome:)` for
their local checkout page. That method is not part of the provider interface.
The Stripe adapter does not implement it, and the local checkout route is
mounted only when the provider is the stub or the fake.

The stub does not confirm the booking. `POST /bookings/pay` records the
payment in a development-only store and redirects the browser. It signs events
with a development secret, so the webhook runs the same signature check as
production. With `PAYMENTS_STUB_ORDER=webhook_first` it signs and delivers
`checkout.session.completed` to its own `POST /webhooks/stripe` before the
redirect. With `redirect_first` it enqueues the delivery and redirects
immediately. The booking stays `pending_payment` until the webhook path
reconciles it. The stub page also has buttons for a delayed success, a delayed
failure, and an amount mismatch.

## 6. Page states

Resolve `session_id` against `checkout_attempts` first. The stub's signed
message may have expired while the attempt row still holds the local state. A
tampered id matches no attempt and is `invalid`. If the attempt exists but the
provider lookup returns not found, mark the attempt `expired` and render
`expired`. Do not render `invalid`.

`Payments::ReturnStatus` returns exactly one state. First match wins. `invalid`
is the 404 result, not a page. The controller answers 404 and never renders
booking details.

| Order | Condition | Page state | Copy |
|---|---|---|---|
| 1 | No attempt, unknown session id, or tampered id | `invalid` | 404. No booking details. |
| 2 | Booking `confirmed` | `confirmed` | Normal confirmation page. |
| 3 | Booking `completed` | `finished` | "This booking is complete." |
| 4 | Outcome `paid`, application `pending`, booking still confirmable | `capture_pending` | "Payment received. Confirming your booking..." |
| 5 | Outcome `paid`, application `reversed` | `refunded` | "Your payment was refunded." |
| 6 | Outcome `paid`, application `pending` or `unapplied` | `paid_unapplied` | "We received your payment but could not apply it. Contact the club with reference BR-..." |
| 7 | Booking `cancelled` | `cancelled` | "This booking was cancelled." |
| 8 | Outcome `failed` | `payment_failed` | "Payment did not complete." Retry or contact. |
| 9 | Outcome `expired`, or hold lapsed and nothing was paid | `expired` | "This hold has expired." Start again. |
| 10 | The current retrieve failed and the outcome is still `pending` | `provider_unavailable` | "We cannot check your payment right now. Retry." |
| 11 | Provider `complete`, `unpaid`, outcome `pending` | `processing` | "Payment processing. This can take longer." |
| 12 | Provider `open`, `unpaid` | `not_completed` | "Payment not completed." Retry. |
| 13 | Anything else | `unknown` | Generic error and alert. Never booking details. |

A booking is confirmable when it is `pending_payment` and its hold has not
lapsed. Check both in the projection. Row 4 takes the `pending` case on a
confirmable booking, so row 6's `pending` means the booking can no longer
accept the charge.

`superseded_at` never appears in the table. It is bookkeeping for which attempt
is current, not a reason to claim or deny payment. The `application` field
decides, so a superseded attempt with no payment renders `expired`,
`not_completed`, or `payment_failed`, never `paid_unapplied`.

Rows 2 and 3 come before the paid rows. A late duplicate charge on a confirmed
or completed booking therefore renders the ordinary page, and the alert from
§5.4 is the only signal. That is deliberate. The guest's booking is intact, and
the case belongs to an admin.

The return controller skips the retrieve when the attempt is terminal or the
booking is confirmed, completed, or cancelled. That is why
`provider_unavailable` sits after every locally known state.

Paid outcomes come before every booking off-ramp except `confirmed` and
`completed`. That order fixes four wrong pages:

- A failed asynchronous payment followed by the hold sweep would show
  `expired`. It now shows `payment_failed` because the outcome is checked first.
- A late charge on an abandoned or cancelled booking would show `expired` or
  another off-ramp by accident. It now shows `paid_unapplied` deterministically.
- A completed booking revisit would show "we could not apply your payment". It
  now shows `finished`.
- An unpaid cancellation would show "we received a payment". It now shows
  `cancelled`.

`capture_pending` and `processing` are different. `capture_pending` means the
money is available and only our write is missing. `processing` means the funds
are not available yet because the payment method is delayed. Keep the copy and
the polling cadence distinct.

`paid_unapplied` is not just a page. It is an admin case. The attempt row keeps
the reason, the charge row keeps the money, and an alert fires even if nobody
opens the page.

## 7. Reconciliation

### 7.1 Contract

One service reconciles an attempt. The return page, the webhook, the stub
create action, and a periodic job all call it. It is idempotent.

```ruby
module Payments
  class ReconcileAttempt
    def initialize(attempt, snapshot: nil)
      @attempt = attempt
      @snapshot = snapshot
    end

    def call
      return if attempt.nil?

      snapshot ||= Payments.provider.retrieve_session(attempt.session_id)
      return attempt.record_not_found! if snapshot.nil?

      attempt.with_lock do
        attempt.record_snapshot!(snapshot)   # monotonic outcome
      end

      Payments::ApplyPaidAttempt.new(attempt).call if attempt.reload.paid?
      attempt
    end
  end
end
```

The webhook passes a snapshot built from the event payload. The return page
and the job pass no snapshot, so the reconciler calls
`Payments.provider.retrieve_session` with a 5 second timeout. The Stripe
adapter's `find` returns `nil` only when Stripe says the session does not
exist. It raises `Payments::ProviderError` on a timeout or an HTTP error. The
controller maps that error to `provider_unavailable`. It never becomes
`invalid` and never returns a 500 page.

The stub has no provider state to retrieve, so a stub attempt reconciles from
its stored snapshot alone. The reconciler does not call `find` when
`attempt.provider = stub`.

`record_snapshot!` updates `provider_status`, `payment_status`,
`payment_intent_id`, `provider_amount`, `provider_currency`,
`provider_expires_at`, and `last_event_id`. It only moves `outcome` upward. A
contradiction logs and alerts. It does not raise.

Lock order is attempt first, then booking. No path locks booking and then
attempts. Superseding runs in the after-commit job, so it never locks an
attempt while holding the booking row. This prevents a deadlock between the
webhook, the return page, and the hold sweep.

### 7.2 Callers

| Caller | Snapshot source | When |
|---|---|---|
| `Public::PaymentsController#return` | One provider retrieve, bounded | Every return request whose projection is not already locally terminal. |
| `POST /webhooks/stripe` | The event payload | Every relevant event, after dedupe. |
| `ReconcileCheckoutsJob` | Provider retrieve | Every minute for stuck attempts. |
| `Public::PaymentsController#status` | None | Every poll. Reads the database only. |

The webhook is authoritative. The return page is the fast path that removes the
webhook latency from the guest's experience. The job is the backstop for a
delivered event that failed processing or a webhook endpoint that was down
longer than Stripe's retry window.

### 7.3 Event inbox

Add `stripe_events` with `event_id` as a unique key, plus `type`,
`checkout_session_id`, `processed_at`, and timestamps.

On receipt:

1. Verify the signature against the raw body.
2. Insert the event with `create_or_find_by!(event_id: event.id)`.
3. Enqueue `ProcessPaymentJob` only when `previously_new_record?` is true.
4. Return `200` after the enqueue.

`ProcessPaymentJob` loads the attempt by `checkout_session_id`, calls
`ReconcileAttempt` with the event payload, and marks `processed_at`. A retry of
the same event is a no-op. A duplicate delivery does not enqueue a second job.
An event whose session has no attempt is logged, marked `processed_at`, and
acknowledged with `200`.

The insert and the enqueue are not atomic. A crash between them leaves a row
with `processed_at` null and no job. `ReconcileCheckoutsJob` sweeps
`processed_at IS NULL` and enqueues the job again. The inbox is the durable
record and the queue is an optimization.

### 7.4 Periodic reconciliation

`ReconcileCheckoutsJob` runs every minute and handles four queries:

- unprocessed `stripe_events` with `processed_at IS NULL` and
  `created_at < 2.minutes.ago`. Enqueue `ProcessPaymentJob` again.
- attempts with `outcome = pending`, `provider_status = complete`, and
  `updated_at < 2.minutes.ago`, while the booking is still `pending_payment`.
  Retrieve and reconcile. Once the booking leaves `pending_payment`, stop
  polling and let the asynchronous event arrive on its own.
- attempts with `outcome = paid`, `application = pending`, and
  `updated_at < 1.minute.ago`. Apply without retrieving.
- attempts with `outcome = pending`, `provider_status = open`, and
  `provider_expires_at < 5.minutes.ago`. Retrieve, mark `expired` if Stripe
  agrees, and expire the session.

Each retrieve refreshes `updated_at`, so one attempt is polled at most every
two minutes. A `complete/unpaid` attempt stops polling when its booking is
abandoned, which bounds the queries.

A nightly query lists attempts with `application = unapplied` that have no
admin resolution. This is the operational backlog, not a page state.

## 8. Page transitions

The page has no independent state machine. It re-renders the projection after
each reconciliation or poll.

```text
capture_pending  --apply succeeds-----> confirmed
capture_pending  --apply rejects------> paid_unapplied
processing       --async succeeds-----> confirmed
processing       --async fails--------> payment_failed
processing       --hold lapses--------> expired
expired          --async succeeds-----> paid_unapplied
not_completed    --guest pays---------> capture_pending
not_completed    --hold lapses--------> expired
paid_unapplied   --admin resolves-----> refunded or handled manually
```

A polling timeout does not change the state. It only changes the copy after
roughly 30 to 60 seconds.

## 9. UX rules

- Render from the local attempt immediately. Do not wait for the webhook.
- Poll `GET /bookings/payment/status?session_id=...` and replace only the
  status panel. The response is the same partial the return page renders, with
  the state name on the panel, so copy and markup have one source.
- On confirmation, revisit the return URL. The server redirects to the
  token-bearing page when the same browser still holds the token. Otherwise it
  renders the read-only confirmation.
- Do not reload the whole page for an intermediate state.
- Do not show cancellation controls while the payment is unconfirmed.
- Show the booking reference throughout.
- Use `aria-live` for the state change.
- A refresh or back-button visit must be idempotent.
- If the page is closed, the webhook still confirms the booking.
- A slow webhook is not a failure. After 30 to 60 seconds, show "Still
  confirming" with the reference and contact instruction, and keep polling
  more slowly.
- A completed booking gets `finished`, not an error.
- A paid but unapplied booking gets a calm explanation and a support path. It
  also creates an admin alert.
- Do not load third-party assets on the tokenless pages. The session id should
  not leak through `Referer`.

## 10. Security and access

The session id is opaque and unguessable. It is not a bearer booking
credential. The return route must not exchange it for one.

Rules:

- The return route never rotates or mints the confirmation token.
- When `session[:booking_token]` matches the booking, redirect to
  `/bookings/:token`.
- When it does not match, render the confirmation read-only at the session URL.
  Show the reference and the state, nothing else.
- Send the durable token link by email after confirmation. Email is a later
  slice, so a fresh browser sees the read-only page until it ships.
- If product needs immediate durable access in a fresh browser, use a one-time
  `POST` exchange with a short TTL. Do not add it now.
- `return` and `status` send `Cache-Control: no-store`,
  `X-Robots-Tag: noindex`, and `Referrer-Policy: no-referrer`.
- The status response is the status partial itself. It contains the page
  state, the copy for that state, and the booking reference. It never contains
  the token, contact details, dates, or amounts.
- Rate limit the status endpoint. The session id is unguessable, but the
  endpoint is public.
- Keep the token redaction in the redirect log filter.

## 11. Hold and session invariants

The self-service hold is 15 minutes. Stripe Checkout sessions cannot expire
sooner than 30 minutes after creation. An open session therefore outlives the
hold, and a guest can pay after the beds are released. Three options avoid
that:

- raise the hold above 30 minutes, with a margin for the gap between booking
  creation and session creation,
- create the session late enough that its 30 minute minimum ends with the
  hold,
- accept late charges and handle them through `paid_unapplied`.

The first two prevent the problem. The third requires the unapplied path from
§5.4 and a refund policy.

D1 picks the first option: a 32 minute hold. The two minute margin covers the
gap, because Stripe measures its minimum from session creation. The first
`start` request runs right after submission, so about 32 minutes remain. Set
`expires_at` to the earlier of `pending_expires_at` and 24 hours after session
creation. If the live attempt is gone and less than 30 minutes of the hold
remain, do not create a session. Show "start again" instead.

Whichever option is chosen, enforce one invariant. No open provider session
outlives a live booking hold.

- When a booking is abandoned or cancelled, expire its open session.
- When a retry creates a new attempt, expire the old session and set
  `superseded_at`.
- Call the provider outside the booking transaction. Enqueue an idempotent
  `ExpireCheckoutSessionJob` after commit. Superseding runs in that job, so it
  never locks an attempt while holding the booking row.

## 12. Implementation plan

Each step ends with the tests named in §13 for that layer. Do not start the
next step until they pass.

1. Add `Payments::Provider`, `Providers::Stripe`, `Payments.provider` from
   `config.x.payments.provider`, `Payments.with_provider`, the `provider:`
   keyword default on services, `Providers::Fake`, and the shared
   `Payments::ProviderContract` examples. The fake passes the contract on every
   CI run. Run the same contract against Stripe test mode only in an opt-in job
   with sandbox keys.
2. Raise `PENDING_HOLD_WINDOW` to 32 minutes. Set the Checkout Session's
   `expires_at` per §11, and do not create a session when less than 30 minutes
   of the hold remain.
3. Add `checkout_attempts` with the columns and indexes in §5.2.
4. Add `stripe_events` with `event_id` unique.
5. Add `payments.checkout_attempt_id` and `payments.applied_at`. Backfill
   `applied_at` from `processed_at` for existing succeeded charges on confirmed
   bookings. Replace the per-booking partial unique index with the two indexes
   in §5.5.
6. Replace `Payments::Capture` with `Payments::RecordCharge` and
   `Payments::ApplyPaidAttempt`, keeping the guards and the audit events.
   `RecordCharge` writes a charge for every paid attempt, applied or not.
   `ApplyPaidAttempt` runs the amount and currency guard first. Business
   rejection returns a result, not an exception. Point the stub's create action
   at the new services for now; step 9 removes the synchronous call. Rename
   `Booking#succeeded_charge` to `applied_charge` and migrate
   `Cancellation::RefundCalculator`.
7. Add the `CheckoutAttempt` model with its enums, `outcome` rank, and
   `record_snapshot!`. Create the attempt in the start path before redirecting,
   reusing the live attempt while its provider session is open and unexpired.
   Add `status`, `payment_intent_id`, and `currency` to
   `Payments::CheckoutSession`.
8. Add `Payments::ReconcileAttempt`. It resolves the snapshot through
   `Payments.provider` and is used by the return page, the webhook, and the job.
9. Rewrite `Providers::Stub` to the interface. `POST /bookings/pay` records the
   payment, signs and delivers the webhook, and redirects. Remove the
   synchronous capture call. Add the order and failure controls from §5.7.
10. Add `Payments::ReturnStatus` as the projection in §6, with the retrieve
    error as an explicit input.
11. Change `Public::PaymentsController#return` to reconcile once and render the
    projection. Add `#status` as a database-only endpoint that re-renders the
    status partial. Add the Stimulus poller. Delete the old synchronous
    `create` capture path.
12. Add `POST /webhooks/stripe` and `ProcessPaymentJob` per
    `11-stripe-integration-notes.md`, calling `ReconcileAttempt`. Enqueue before
    returning `200`.
13. Add `ReconcileCheckoutsJob` to `config/recurring.yml` with the four sweeps
    in §7.4. Add `ExpireCheckoutSessionJob` and call it when a booking is
    abandoned, cancelled, or superseded, after commit.
14. Add the admin alert or list for `application = unapplied`. At minimum, log
    at error level and emit a metric on every new unapplied charge.
15. Add the system suite in §13.3. Each row of the matrix is one named test
    that drives the fake through the real controllers and jobs. CI runs it with
    the fake and fails on any external request.

## 13. Test plan

The suite proves the integration without network access. The fake provider
stands in for Stripe at the one seam in §5.7. The real controllers, jobs,
locks, indexes, and projection run unchanged. Do not stub `ReconcileAttempt`,
`ApplyPaidAttempt`, or a model in these tests. Those are the code under test.

Run `bin/rails test` for the unit, integration, and job tests. Run
`bin/rails test:system` for the browser journeys. CI runs both with
`Payments.provider` set to the fake and fails on any external request.

The files are `test/support/payments/fake.rb`,
`test/services/payments/provider_contract_test.rb`, and
`test/system/payment_confirmation_test.rb`.

### 13.1 Provider contract

One shared example group, `Payments::ProviderContract`, covers the interface:

- `create_session` returns an id, a url, `success_url`, `client_reference_id`,
  amount, currency, and an expiry at least 30 minutes and at most 24 hours
  after creation.
- `retrieve_session` returns the same fields for a live id, `nil` for an
  unknown or expired id, and raises `Payments::ProviderError` on a timeout and
  on an HTTP error.
- `expire_session` makes the session unpayable and is idempotent.
- `parse_event` accepts a signed body and rejects a tampered body.

`Providers::Fake` runs the group on every CI run. `Providers::Stripe` runs it
only when `PAYMENTS_STRIPE_SANDBOX=1` and sandbox keys are present, as a
nightly job. The fake stays honest because both implementations pass the same
assertions.

### 13.2 The fake

Each test scripts the fake before acting.

| Call | Effect |
|---|---|
| `fake.order = :webhook_first` | Posts the event before the redirect. |
| `fake.order = :redirect_first` | Sends the redirect first and holds the event until `fake.flush`. |
| `fake.drop_next_event` | Loses one delivery. |
| `fake.fail_next_retrieve` | Raises `ProviderError` once. |
| `fake.pay!(session_id, outcome: :paid)` | Marks the session paid. `outcome` also takes `:async_succeeded`, `:async_failed`, and `:amount_mismatch`. |
| `fake.expire!(session_id)` | Marks the session expired and emits `expired`. |
| `fake.flush` | Posts held events, signed, to `/webhooks/stripe`. |
| `fake.calls` | Records `create_session`, `retrieve_session`, and `expire_session`. |

`fake.flush` posts to the app's test host, not to the internet, so the
signature check, the inbox, and `ProcessPaymentJob` run as in production. A
job test may perform the job directly but still calls the real
`ReconcileAttempt`.

The webhook enqueues `ProcessPaymentJob`. With the test queue adapter the test
decides when to run it. That is how the race is reproduced deterministically:
the webhook can record paid while the application job is still pending, and
the page shows `capture_pending` until the job runs.

### 13.3 Permutation matrix

Each row is one system test. It asserts the page text, the booking status, the
attempt row, the payment rows, and any alert. A row without a test is an
unfinished step.

| # | Script | What the guest sees | What the database shows |
|---|---|---|---|
| 1 | Webhook first, job pending, then return | `capture_pending`, then `confirmed` after the job | one applied charge |
| 2 | Webhook first, job run, then return | `confirmed` | one applied charge, attempt `applied` |
| 3 | Redirect first, event held, return retrieves | `confirmed` | one applied charge |
| 4 | Event dropped, return retrieves | `confirmed` | one applied charge |
| 5 | Event unprocessed, sweep retries | `confirmed` | one charge, `processed_at` set |
| 6 | Duplicate webhook | `confirmed` | one charge, `last_event_id` updated |
| 7 | `expired`, then `paid` | `confirmed` | attempt `paid`, alert recorded |
| 8 | Async success after the hold sweep | `paid_unapplied` | charge with `applied_at` null, alert |
| 9 | Async failure, then the sweep | `payment_failed` | no charge, attempt `failed` |
| 10 | Amount mismatch | `paid_unapplied` | reason `amount_mismatch`, no confirm |
| 11 | Second attempt paid after the first | `confirmed` | two charges, one applied, one duplicate unapplied |
| 12 | Sweep and payment race | `confirmed` or `paid_unapplied`, never both | one booking end state, no double apply |
| 13 | Fresh-browser return | read-only `confirmed` | no token rotation |
| 14 | Status polls | the panel does not change | `fake.calls` has no `retrieve_session` |
| 15 | Refresh `GET /bookings/payment` | the same session | one live attempt, one `create_session` |
| 16 | Stub journey, webhook first, job held | `capture_pending`, then `confirmed` | booking `pending_payment`, then `confirmed` |

Rows 1, 3, 6, and 7 use the HTTP webhook path, so signature verification and
the CSRF exemption are exercised. Row 12 runs both services in two threads and
asserts exactly one end state.

### 13.4 Projection

- Table-driven test over `provider_status`, `payment_status`, booking status,
  `outcome`, `application`, and `superseded_at`. Assert first-match order.
- Completed booking returns `finished`.
- Unpaid cancellation returns `cancelled`.
- Paid after abandonment returns `paid_unapplied`.
- A paid attempt with `application = pending` on a cancelled booking returns
  `paid_unapplied` before the job runs.
- A superseded attempt with no payment returns `expired` or `not_completed`,
  never `paid_unapplied`.
- A refunded paid attempt returns `refunded`.
- Failed after abandonment returns `payment_failed`.
- Provider timeout returns `provider_unavailable`, not `invalid` or 500.
- Unknown session id returns `invalid`.

### 13.5 Attempt transitions

- `pending` to `paid`, `failed`, and `expired`.
- Duplicate and out-of-order events. `paid` beats a stale `failed` or
  `expired` and triggers an alert.
- A superseded attempt that later becomes paid ends in `unapplied`.
- `last_event_id` updates without changing a terminal outcome.

### 13.6 Application

- Confirmable paid attempt creates one charge and confirms the booking.
- Duplicate paid attempt records a second charge with `applied_at = nil` and
  reason `duplicate`.
- Hold expiry, cancellation, and abandonment record the charge and open a case.
- An amount or currency mismatch records an unapplied charge, sets reason
  `amount_mismatch`, and alerts.
- Concurrent webhook and return apply the same attempt once.
- Concurrent sweep and payment: payment confirms, or sweep abandons and the
  charge is unapplied.
- A superseded unpaid attempt never produces a charge.

### 13.7 Integration

- Return before capture renders `capture_pending`.
- Capture then return renders `confirmed`.
- Repeated return is idempotent.
- A second visit to `GET /bookings/payment` reuses the live attempt and does
  not create a second provider session.
- A hold with less than 30 minutes left does not create a session.
- A stub attempt reconciles without calling the Stripe adapter.
- The status endpoint makes no provider call. Assert on `fake.calls`.
- The stub POST leaves the booking `pending_payment` while the application job
  is held.
- Status response contains no token and no contact details.
- Return and status send `no-store`, `noindex`, and `no-referrer`.
- A confirmed return in a fresh browser renders read-only and does not rotate
  the token.
- No test reaches an external network.

### 13.8 System

- The test queue holds the application job, so the page shows
  `capture_pending` and then `confirmed` without a full reload.
- After the slow threshold, the page shows "Still confirming" and keeps the
  reference.
- A delayed failure shows `payment_failed`, not a confirmation.
- A delayed success after the browser returns shows `confirmed` on refresh.
- The stub journey follows the same path, so development cannot confirm
  synchronously.
- The stub POST creates no charge and no confirmation.

### 13.9 Webhook

- A signed fake body is accepted and a tampered body is rejected.
- Signature verification and CSRF exemption.
- Event id dedupe.
- `completed` with `unpaid`, then `async_payment_succeeded`.
- `async_payment_failed`.
- `expired`.
- Duplicate and out-of-order events.
- Event for a superseded session.
- Event for a session with no attempt is acknowledged, logged, and marked
  processed.
- An event whose enqueue failed is picked up by `ReconcileCheckoutsJob`.

## 14. Open decisions

| # | Question | Recommendation |
|---|---|---|
| D1 | Raise the self-service hold, create the session lazily, or accept late charges? | Raise the hold to 32 minutes, two minutes above Stripe's minimum to cover session creation. Set `expires_at` to the hold end. Keep the late-charge path as a safety net. |
| D2 | Which delayed payment methods, if any, will be enabled? | Cards only in v1. Implement `processing` and `payment_failed` defensively but do not enable a delayed method until it can be tested with a Stripe test payment method. |
| D3 | What is the admin surface for `application = unapplied`? | A list plus an error log in v1. Add a proper admin queue before enabling delayed payments. |
| D4 | For a late charge on an abandoned booking, refund or apply manually? | Business decision. The model records both outcomes. Until refund processing ships, every late charge is an admin case; do not promise the guest a refund the system cannot issue. |
| D5 | When does the durable link email ship? | After the core state model. Until then, fresh browsers see the read-only page. |
| D6 | Final copy for `paid_unapplied`, `finished`, and the slow path. | Write with the club's support process in hand. |

## 15. Acceptance criteria

- [ ] The success page never assumes the webhook has run.
- [ ] Every Checkout Session has a `checkout_attempts` row.
- [ ] Every paid session has a `Payment` row, applied or unapplied.
- [ ] A paid but unconfirmable booking shows `paid_unapplied` and creates an
      admin alert.
- [ ] A confirmed booking shows the normal confirmation page.
- [ ] A completed booking shows `finished`.
- [ ] An unpaid cancellation shows `cancelled`.
- [ ] A failed async payment shows `payment_failed`, even after the hold sweep.
- [ ] A pending page and the status endpoint contain no booking token.
- [ ] The return route does not rotate the token.
- [ ] The pending page moves to confirmed without a bounce back to the
      provider.
- [ ] A slow webhook shows "Still confirming", not an error.
- [ ] Delayed success and failure are distinguishable.
- [ ] Expired, cancelled, completed, and invalid states route to their own
      pages.
- [ ] Duplicate webhooks, out-of-order events, and repeated return visits are
      idempotent.
- [ ] No open provider session outlives a live booking hold.
- [ ] A 32 minute hold produces sessions that expire with the hold, and no
      session is created with less than 30 minutes left.
- [ ] A second visit to the payment page reuses the live attempt.
- [ ] An amount or currency mismatch creates an unapplied charge and an alert.
- [ ] An event whose job enqueue failed is processed by the reconciliation job.
- [ ] The provider contract passes against the fake in CI.
- [ ] Every row of the §13.3 matrix is a passing system test.
- [ ] The stub journey never confirms the booking inside `POST /bookings/pay`.
- [ ] No test calls Stripe or doubles `ReconcileAttempt`.
- [ ] The status endpoint serves from the database and never calls Stripe.

## 16. References

- `payment-confirmation-states.html`. The diagram for this note.
- [Stripe Checkout fulfillment](https://docs.stripe.com/checkout/fulfillment)
- [Stripe success page customization](https://docs.stripe.com/payments/checkout/custom-success-page)
- [Checkout Session object](https://docs.stripe.com/api/checkout/sessions/object)
- [Stripe webhooks](https://docs.stripe.com/webhooks)
