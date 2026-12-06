# Refund processing model

**Status:** proposed, not implemented
**Last updated:** 2026-12-06
**Related:** `10-payments-plan.md` (P8), `11-stripe-integration-notes.md` (§5.3),
`12-payment-confirmation-states.md` (§5.4, §5.6, §7), `01-domain-model.md`
(§3.15, §3.17, §4.7), `07-cancellation-services-plan.md`
**Amends:** `01-domain-model.md` §4.7 step 7 (the refund is no longer written
`succeeded` inside the cancellation transaction). Amends the one-transaction
claim in the `BookingCanceller` class comment.

This note models refund execution once a real processor is wired in. The
refund decision, amount, and policy snapshot are unchanged. What changes is
that the refund `Payment` row has a lifecycle, an outcome the provider can
reject or delay, and a manual recovery path an admin drives.

The model serves two callers: the self-serve cancellation flow and the admin
manual intervention flow. Both use the same primitive. The admin flow only
adds reconciliation, retry, and case closure on top.

> **Diagram:** `refund-processing-map.html`. It is the shared mental model
> for the team and for admins reading the refund queue.

## 1. Goal

A cancellation must always be recorded, even when the refund cannot be
completed at that moment. Refund execution must be safe to retry, honest to
the guest, and recoverable by an admin without double-refunding.

## 2. Scope

In scope:

- the refund `Payment` row and its added fields,
- the refund state machine,
- failure classification and what the admin may do with each class,
- the provider seam additions (`create_refund`, `list_refunds`),
- the self-serve sequence after the cancellation commits,
- the admin queue, reconcile, retry, and manual resolution,
- refund webhook routing and matching,
- the refund status projection and polling,
- email timing,
- charge and attempt bookkeeping on success.

Out of scope:

- the cancellation decision and amount math (already built),
- partial refunds beyond the existing correction path,
- reversal of a completed refund (still manual, domain §4.7),
- the admin UI framework itself.

## 3. Data shape

### 3.1 Refund `Payment` row

A refund is a `Payment` with `kind: refund` (or `partial_refund`). Existing
columns are reused:

| Column | Use for a refund |
|---|---|
| `booking_id` | the booking |
| `amount` | negative, major units |
| `currency` | booking currency |
| `kind` | `refund` |
| `status` | `pending` \| `succeeded` \| `failed` |
| `processor` | `stripe` \| `stub` |
| `external_id` | the Stripe refund id (`re_...`), once known |
| `raw_response` | the provider response or error, PII rules apply |
| `processed_at` | set when the row reaches a terminal status |

New nullable columns, populated only for refund rows:

| Column | Type | Purpose |
|---|---|---|
| `provider_payment_intent_id` | string | the intent being refunded; the webhook match key |
| `failure_kind` | integer enum | `permanent` \| `unknown` at failure; `retryable` only after reconcile |
| `failure_code` | string | Stripe error `code`, e.g. `charge_already_refunded` |
| `failure_detail` | text | Stripe error `message` or refund `failure_reason` |
| `attempt_number` | integer, default 1 | 1 for the first try, increments per retry |
| `reconcile_after` | datetime | when a still-`pending` row becomes stale |
| `resolution` | integer enum | `none` \| `retried` \| `manual_refund` \| `written_off` |
| `resolved_at` | datetime | when the admin closed the case |
| `resolved_by_admin_id` | uuid | who closed it |

Rationale: refund-specific state lives on the row it describes, the same way
`stub_reason` already does. No second table, no join to reconstruct history.

### 3.2 One row per provider attempt

Each call to `create_refund` gets its own `Payment` row. A retry after a
definitive failure is a **new** row with `attempt_number + 1`. The failed row
stays as history and is never mutated except by the failure classification
that produced it.

This keeps the idempotency key fresh. The key is the row id, and Stripe's keys
live about 24 hours. A new row always gives a new key, so a retry cannot be
swallowed by an old replay.

### 3.3 `BookingCancellation.refund_payment_id`

The cancellation points at the refund that actually moved money. While the
first attempt is pending or failed, the pointer stays on it. When a retry
succeeds, the pointer moves to the successful row.

This is not a correction. No money moved on the failed row, so repointing is
not rewriting an economic record. The correction path (`refund_corrected`, a
second refund row) is unchanged and still applies to over-refunds.

A guest-facing "refund amount" reads the cancellation's `actual_refund_amount`,
not the row, so the pointer move never changes the quoted figure.

### 3.4 `StripeEvent` routing fields

The inbox is checkout-shaped today: `checkout_session_id` plus an attempt
lookup in `ProcessPaymentJob`. Refund events have neither.

| Column | Change |
|---|---|
| `checkout_session_id` | already nullable, leave as is |
| `event_kind` | new enum `checkout` \| `refund`, default `checkout` |
| `provider_object_id` | new string: the session id, PaymentIntent id, or refund id |

The controller dispatches on `event_kind`. Checkout events keep their current
path. Refund events go to `ProcessRefundJob`.

## 4. Refund state machine

```text
(none) --cancel with amount > 0--> pending
pending --provider response succeeded--------> succeeded
pending --webhook refund.updated succeeded---> succeeded
pending --provider error, classified---------> failed
pending --webhook failed/canceled------------> failed
pending --timeout / 5xx / unknown------------> pending  (reconcile_after set)
failed  --reconcile: nothing moved--> admin retry --> new pending row
failed  --admin manual refund----------------> failed   (resolution: manual_refund)
failed  --admin write-off--------------------> failed   (resolution: written_off)
```

Rules:

- `succeeded` is terminal per row.
- Transitions are monotonic. A late `pending` event never overwrites
  `succeeded` or `failed`. A contradiction is logged through
  `Payments::Alert`, like the attempt path.
- A row is "needs attention" when `status = failed` and `resolution = none`,
  or when `status = pending` and `reconcile_after < now`.
- The booking is out of this machine entirely. It is `cancelled` from the
  moment the transaction commits, regardless of refund outcome.

## 5. Failure classification

The class is derived from the provider signal at the moment it is observed,
stored on the row, and never re-guessed.

| Signal | `failure_kind` | Admin action |
|---|---|---|
| Timeout, connection error, rate limit, `api_error` | `unknown` | Reconcile first |
| `charge_already_refunded`, `amount_too_large`, not refundable | `permanent` | No retry. Manual refund or write-off |
| Balance short, auth/permission error | `permanent` | Fix access, then new attempt by hand |
| Refund `failed` with card `failure_reason` | `permanent` | New refund or manual payout |
| Refund `canceled` | `permanent` | New refund only if the admin decides |
| Refund `pending` past `reconcile_after` | `unknown` | Reconcile |

`retryable` is not read off the provider response. Raw signals only yield
`unknown` or `permanent`. `retryable` is assigned by a reconcile that confirms
no refund exists for the intent, which is the only moment a retry is safe. That
is why the diagram routes every retry through reconcile.

Classification lives in one place, `Payments::RefundFailure.classify(error_or_refund)`,
returning `failure_kind`, `failure_code`, and `failure_detail`. It is a pure
function over provider data, covered by a table-driven unit test. No admin
button decides retryability at click time.

`unknown` is not "maybe retry". It means "read first". The reconcile step is
mandatory before any new `create_refund` for an unknown outcome.

## 6. Provider seam

Extend the seam in `12-payment-confirmation-states.md` §5.7:

```ruby
def create_refund(payment_intent_id:, amount:, idempotency_key:) # -> Payments::Refund
def list_refunds(payment_intent_id:)                             # -> [Payments::Refund]
```

`Payments::Refund` is a value object: `id`, `payment_intent_id`, `status`,
`amount` (minor units), `currency`, `failure_reason`.

Stripe adapter rules:

- Amount is positive minor units. The row stays negative.
- `timeout: TIMEOUT`, `max_network_retries: 0`, matching `create_session`.
- `idempotency_key` is the refund row id.
- `list_refunds` is the reconciliation read. Do not reconcile by idempotency
  key, because the key window is short.
- No Stripe type escapes this file.

`Fake` and `Stub` implement both calls in memory. `Fake` records calls and
supports scripted success, synchronous error, timeout, and async failure. The
contract test gains cases for all four.

## 7. Self-serve flow

1. `POST /bookings/:token/cancel` passes the existing guards.
2. Inside `booking.with_lock` and one transaction: write the cancellation,
   release beds, write the refund row `pending` with
   `provider_payment_intent_id` from the applied charge, link it, cancel the
   booking, append `cancelled`, `beds_released`, `refund_processed` (with
   `status: pending` in the diff). Commit.
3. After commit, next to `Payments::ExpireOpenAttempts`: call
   `Payments::RefundCharge.call(refund_payment)`. One synchronous provider
   call with a 5 second timeout.
4. Settle the row from the response. Most card refunds return `succeeded`
   here, so the guest's first page load usually shows "issued".
5. Respond `303` to the booking page. The page projects refund state from the
   row, never from a live provider call.
6. If the row is `pending`, the page polls. The first poll that sees a terminal
   row stops polling.
7. The webhook may settle the row before, during, or after step 3. Both paths
   run the same idempotent settle.

`Payments::RefundCharge` is the only writer of provider outcome. It does not
know whether a guest or an admin triggered it.

## 8. Admin intervention

The queue is a scope, not a screen:

```ruby
Payment.refunds
       .where(resolution: :none)
       .where(
         "status = :failed OR (status = :pending AND reconcile_after < :now)",
         failed: Payment.statuses[:failed],
         pending: Payment.statuses[:pending],
         now: Time.current
       )
       .order(:created_at)
```

Admin actions, each a small service:

- **Reconcile** (`Payments::ReconcileRefund`): always allowed. Calls
  `list_refunds` for the intent, matches by refund id or by amount and time
  window, settles the row, and records what it found. This is the only action
  for an `unknown` outcome.
- **Retry** (`Payments::RetryRefund`): allowed only after a reconcile in the
  same action confirms nothing moved, which sets `failure_kind` to
  `retryable`. Creates a new row with a new key and attempt number, runs
  `RefundCharge`, and repoints the cancellation on success. Appends
  `refund_retried`.
- **Manual refund** (`Payments::ResolveRefund`): admin paid out of band. Sets
  `resolution: manual_refund`, `resolved_at`, `resolved_by_admin_id`. No
  provider call. The row stays `failed` on purpose, because the processor did
  not refund it.
- **Write off** (`Payments::ResolveRefund`): same fields, `resolution:
  written_off`, with a reason in `failure_detail`. Used for a charge already
  refunded elsewhere or a guest who agreed to no refund.

`RetryRefund` refuses a `permanent` class and returns why. The UI shows the
stored code and detail so the admin can decide between retry, manual payout,
and write-off without reading logs.

Admin actions run inside `booking.with_lock` only for the repoint, not across
the provider call. The provider call happens after, as in the self-serve flow.

## 9. Status projection and polling

`Payments::RefundStatus` mirrors `ReturnStatus`: a pure projection over the
refund row and the cancellation.

| Refund row | Projected state | Guest copy |
|---|---|---|
| none | `no_refund` | "No refund was due." |
| pending | `pending` | "Refund requested. We are processing it." |
| succeeded | `issued` | "Refund issued. Allow 5-10 business days." |
| failed, resolution none | `delayed` | "We could not complete the refund automatically. The club will contact you." |
| failed, manual_refund | `issued` | as `issued` |
| failed, written_off | `closed` | "No further refund is due. Contact the club." |

The polling endpoint is token-scoped, `GET /bookings/:token/refund_status`,
and returns the refund panel partial. It reads our row only. It never calls
Stripe. Poll every 2 seconds, back off to 5, stop after about 2 minutes and
leave the page in `pending` with "we will email you".

The word "issued" is deliberate. The refund object settling is not the money
landing. Stripe sends no event for the latter.

## 10. Emails

- **Cancellation email**: always, at the decision. Carries the amount and
  "5-10 business days".
- **Refund settled email**: only when the row was `pending` at response time
  and later becomes `succeeded`. If it settled synchronously, the cancellation
  email already said everything.
- **Refund failed email**: to the guest only when the case is left open, with
  contact copy. Admin gets an alert either way.

Fold this into P7 when email lands. No email is sent for `written_off` unless
the admin adds a note.

## 11. Charge and attempt bookkeeping on success

When a refund row reaches `succeeded`:

- the original charge `Payment` becomes `status: refunded` (full) or
  `partially_refunded`;
- its `CheckoutAttempt` becomes `application: reversed`, `applied_at: nil`,
  per `12-payment-confirmation-states.md` §5.4, freeing the one-applied-charge
  index;
- append `refund_settled` (new enum value) with the amount and refund id.

These writes are idempotent and run in the same transaction as the refund row
settle.

## 12. Idempotency rules

| Situation | Action |
|---|---|
| Crash or timeout, row still `pending`, under 24h | Replay `create_refund` with the same row id |
| Crash or timeout, row still `pending`, over 24h | Reconcile via `list_refunds`, then decide |
| Definitive `failed`, reconcile confirms nothing moved | New row, new key |
| Definitive `failed`, `permanent` | No `create_refund`. Manual or write-off |
| Webhook arrives twice | Settle is idempotent and monotonic |
| Webhook arrives before the API response | Settle by `provider_payment_intent_id`, then the response no-ops |
| Guest double-clicks cancel | Existing duplicate-cancellation guard, before any provider call |

## 13. Decisions

| # | Decision | Reason |
|---|---|---|
| D1 | One row per provider attempt | Fresh idempotency key, clean history, simple queue |
| D2 | Booking cancels regardless of refund outcome | Cancellation is a business decision, refund is execution |
| D3 | Repoint `refund_payment_id` on retry success | No money moved on the failed row, so this is not a correction |
| D4 | No new `Payment.status` value | `pending`/`succeeded`/`failed` plus `resolution` covers it |
| D5 | `unknown` requires reconcile before retry | Prevents the one double-refund path |
| D6 | Store the raw class at observation time; reconcile adds `retryable` | No admin-time judgment, testable table |
| D7 | Webhook matches by PaymentIntent | Refund id may not be stored yet when the event lands |
| D8 | Poll our DB, never Stripe | Bounded load, same rule as the payment page |
| D9 | Guest copy says "issued", not "refunded" | Stripe emits no settlement event |
| D10 | Admin queue includes stale `pending` | Timeout is the same manual case as `failed` |

## 14. Migrations

One migration for `payments`:

- `provider_payment_intent_id`, `failure_code`, `failure_detail`,
  `reconcile_after`, `resolved_at`, `resolved_by_admin_id`;
- `failure_kind`, `resolution`, `attempt_number`;
- index on `(kind, status, resolution)` for the queue,
- index on `provider_payment_intent_id` for webhook matching.

One migration for `stripe_events`: `event_kind`, `provider_object_id`, and an
index on the latter.

One enum extension for `BookingEvent`: `refund_settled`, `refund_failed`,
`refund_retried` (next free values, never renumbered).

## 15. Tests

- `RefundFailure.classify`: table-driven over provider errors and refund
  failure reasons.
- `Payments::RefundCharge`: success, synchronous failure, timeout,
  replay-with-same-key, webhook-first.
- `Payments::ReconcileRefund`: found, not found, already succeeded, amount
  mismatch.
- `Payments::RetryRefund`: creates a new row, repoints the cancellation,
  refuses `permanent`, refuses without reconcile.
- `Payments::ResolveRefund`: manual and write-off close the queue.
- `BookingCanceller`: writes `pending`, not `succeeded`; provider call happens
  after commit; booking stays cancelled on failure.
- `BookingEvent`: new event types render.
- Integration: cancel, poll, webhook settles, page shows `issued`.
- Admin flow: failed row appears in the queue, retry succeeds, queue drains.
- Provider contract: both new calls on `Fake`, opt-in Stripe sandbox job.

## 16. Acceptance criteria

- [ ] A confirmed-booking cancellation records `pending`, commits, then calls
      the provider once with the row id as key.
- [ ] A synchronous `succeeded` shows "issued" on the first page load.
- [ ] A timeout leaves the row `pending`, sets `reconcile_after`, and does not
      re-call on page load.
- [ ] A webhook that lands before the API response settles the row once.
- [ ] A `permanent` failure never offers retry.
- [ ] An `unknown` failure cannot be retried until reconciled.
- [ ] A retry creates a second row and the cancellation points at the
      successful one.
- [ ] Manual refund and write-off both remove the row from the queue.
- [ ] No path writes `succeeded` before the provider confirms.
