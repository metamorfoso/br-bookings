# Payments Seam — Payment-First Plan

**Status:** proposed, not implemented  
**Last updated:** 2026-12-04  
**Predecessor:** `09-public-booking-flow-plan.md`  
**Source of truth:** `01-domain-model.md` §3.17, §4.1–§4.4, §8, §9, §10;
`03-stack.md` §4.6, §4.9; `02-operations.md` §5.1;
`07-cancellation-services-plan.md`; `08-booking-creation-plan.md` D11.

> This plan supersedes `09-public-booking-flow-plan.md` D7 and the tokenless
> confirmation page. The payment step now follows the booking form, and the
> confirmation page is the bearer-token access page.
>
> **Update 2026-12-04:** the self-service hold is now 15 minutes and the sweep
> runs every minute; an admin-approved whole-lodge request keeps its 24-hour
> payment window. The confirmation page no longer shows a "save your access
> link" section, and the public cancellation form records `guest_requested`
> without asking for a reason, with an optional note.
>
> **Update 2026-12-05:** the return page also drives the same idempotent
> reconciler as the webhook. The confirmation state model, the attempt record,
> and the token rules now live in `12-payment-confirmation-states.md`. That
> note amends D5.

---

## 1. Goal

Remove the extra click. A successful booking form submission goes straight to
a payment screen. The booking stays `pending_payment` until payment succeeds.
After payment, the member lands on the confirmation page with the booking
token in the URL.

The flow is the same for a stub and a real provider. The stub is a local HTML
payment page. A real provider will redirect to its hosted checkout and call
back to the same payment seam.

## 2. Scope

### In scope

- `Payments::Capture` service, processor-agnostic.
- `Payments::StubProcessor` that always succeeds.
- A tokenless payment screen after `POST /bookings`.
- A stub pay form on that screen.
- Payment success redirects to `GET /bookings/:token`.
- The access page becomes the confirmation page.
- Remove the tokenless confirmation route and view.
- One succeeded charge per booking, enforced by the service and a partial
  unique index.
- Lock and reload the booking before `confirm!`.
- `payment_succeeded` and `confirmed` audit events.
- Token redaction for the final redirect.
- Tests for the new flow, idempotency, expiry, state guards, the sweep race,
  and redirect log filtering.

### Out of scope

- Stripe, hosted checkout, payment intents, webhooks, and
  `ProcessPaymentJob`.
- Admin UI for manual bank-transfer confirmation.
- Payment emails and receipts.
- Failed-payment retry and terminal failure.
- Late-charge refunds after expiry or cancellation.
- Refund processing through a real processor.
- Partial payments, payment methods, card data, multi-currency.

## 3. What already exists

`Payment` has the documented fields and enums. The table already has
`booking_id`, `external_id`, `amount`, `currency`, `status`, `kind`,
`processor`, `stub_reason`, `raw_response`, and `processed_at`.

The state machine already has:

```
draft -> pending_payment -> confirmed -> completed
                    |
                    -> abandoned
                    -> cancelled
```

`BookingSubmitter` leaves a bed booking in `pending_payment` and holds the
beds. `Booking#confirm` moves it to `confirmed`. `AbandonStaleHolds` releases
a lapsed hold. `BookingCanceller` writes a stub refund for a confirmed
booking with a succeeded charge.

## 4. The new UX flow

### Bed booking

```
Lodge list
  -> Availability
  -> Booking form + live quote
  -> Confirm and hold these beds
        |
        v
  POST /bookings
    draft -> pending_payment
    session[:booking_token] = raw token
    303 GET /bookings/payment
        |
        v
  Payment handoff (tokenless)
    Create a Checkout Session
    Stub: 303 GET /bookings/payment/stub?session_id=cs_stub_...
    Real: 303 to the Stripe-hosted checkout URL
        |
        v
  Provider page (development/test stub shown here)
    Explicitly marked as a mock
    [Pay now (test)]
        |
        v
  Stub: POST /bookings/pay?session_id=..., session identifies booking
  Real: Stripe processes payment and sends a webhook
        |
        v
  Payments::Capture
    lock and reload
    guard pending_payment and hold expiry
    write succeeded charge
    record payment_succeeded
    confirm!
        |
        v
  Stub: 303 GET /bookings/payment/return?session_id=...
  Real: 303 to success_url with {CHECKOUT_SESSION_ID}
        |
        v
  303 GET /bookings/:token
        |
        v
  Confirmation page (token in the URL)
    "Booking confirmed"
    Booking summary
    Save this link
    Cancellation preview
```

### Whole-lodge booking

```
POST /bookings
  draft -> pending_admin_approval
  303 GET /bookings/:token
      |
      v
  Access page (token in the URL)
    "Request received. Awaiting approval."
    No pay form
      |
      v
  Admin approves -> pending_payment, 24h hold
      |
      v
  Access page now shows [Pay now]
      |
      v
  Payment screen -> payment callback -> confirmation
```

A whole-lodge request cannot pay before approval. Its first page is the
access page, not the payment screen.

### After payment

The final URL is `GET /bookings/:token`. The token is the bearer link. The
page is the confirmation and the durable booking page. It shows the confirmed
status, the booking details, the access link as the current URL, and the
cancellation preview.

## 5. Decisions

| # | Question | Decision |
|---|---|---|
| D1 | What is the seam? | `Payments::Capture` is the only writer of charge Payments and the only caller of `Booking#confirm!`. |
| D2 | Where does the form submit? | `POST /bookings` redirects a bed booking to the tokenless payment handoff. A whole-lodge request goes to the access page. |
| D3 | Is the payment handoff tokenless? | Yes. It reads `session[:booking_token]` only to find the booking to hand off. The provider page, pay form, and return URL carry a signed checkout session id, never the token. |
| D4 | What does the stub look like? | A Stripe-shaped Checkout Session. `Payments::StubCheckout` returns a signed, expiring `cs_stub_...` id plus `url`, `success_url`, `cancel_url`, and `client_reference_id`. The page shows the amount, hold expiry, session id, and a test Pay button, and posts to `POST /bookings/pay?session_id=...`. It is fenced off from production. |
| D5 | What does a real provider look like? | The handoff creates a Stripe Checkout Session and redirects to `session.url`. `success_url` carries `{CHECKOUT_SESSION_ID}`. The webhook, not the browser return, drives `Payments::Capture`. See `11-stripe-integration-notes.md`. |
| D6 | When is the booking confirmed? | Only after the success callback. The payment handoff does not confirm. |
| D7 | Where does the member land after payment? | `GET /bookings/:token`, the confirmation page with the token in the URL. |
| D8 | Is the tokenless confirmation page kept? | No. The access page is the confirmation page. `GET /bookings/confirmation` is removed. |
| D9 | How is the token kept out of logs? | The request path filter covers `GET /bookings/:token`. A redirect log filter redacts the token in `Redirected to` lines. |
| D10 | How is double charging prevented? | A partial unique index on one succeeded charge per booking, plus an idempotent service guard. |
| D11 | What amount is charged? | `booking.total` and `booking.currency` from the frozen pricing snapshot. |
| D12 | Which events are written? | `payment_succeeded` first, then `confirmed` from the state transition. |
| D13 | What happens if the hold expired? | `Payments::HoldExpired`; no charge, no confirmation. The sweep abandons the booking. |
| D14 | What happens if the booking is not payable? | Return the existing charge if confirmed, otherwise `Payments::NotPayable`. |
| D15 | Is the stub exposed in production? | No. `PAYMENT_PROCESSOR=stub` is development and test only. Production has no member-facing stub. |

## 6. Routes

```
GET  /bookings/payment        -> public/payments#start     (tokenless, session)
GET  /bookings/payment/stub   -> public/payments#stub      (?session_id=cs_stub_...)
POST /bookings/pay            -> public/payments#create    (?session_id=cs_stub_...)
GET  /bookings/payment/return -> public/payments#return    (?session_id=cs_stub_...)
GET  /bookings/:token         -> public/bookings#show      (confirmation/access)
POST /bookings/cancel         -> public/bookings#cancel    (token in body)
```

Remove:

```
GET /bookings/confirmation
```

Static routes must be declared before `GET /bookings/:token`.

The token never appears in a pre-payment page, form, or URL. It appears
only in the redirect that follows a successful payment callback.

## 7. Service design

### `Payments::Result`

```
status: :succeeded | :failed
processor: :stub | :stripe
external_id: String
stub_reason: String, nil
raw_response: Hash
```

### `Payments::StubProcessor`

No I/O. Always returns a succeeded result.

```
external_id: "stub:<booking id>"
stub_reason: "auto-approved (stub)"
raw_response: { "stub" => true, "reason" => "auto-approved (stub)" }
```

### `Payments::StubCheckout`

Local stand-in for a Stripe Checkout Session. No I/O.

```
create(booking) -> Payments::CheckoutSession
  id:                "cs_stub_<signed booking id>"
  url:               /bookings/payment/stub?session_id=...
  success_url:       /bookings/payment/return?session_id=...
  cancel_url:        the lodge availability page
  client_reference_id: booking.id
  expires_at:        booking.pending_expires_at
  payment_status:    "unpaid" or "paid"
```

The signed id expires with the hold. `find` returns nil for an unknown,
tampered, or expired id. It is not a bearer credential: it resolves to one
booking and nothing else.

### `Payments::Capture`

```
Payments::Capture.new(
  booking,
  processor: Payments::StubProcessor.new,
  actor: nil
).call
```

Flow:

```
1. Return the existing succeeded charge if one exists.
2. Ask the processor for a result.
3. booking.with_lock do
     booking.reload
     return the existing succeeded charge if one appeared
     guard pending_payment
     guard pending_expires_at not passed
     guard no succeeded charge
     create the succeeded charge Payment
     record payment_succeeded
     booking.confirm!
   end
4. Return the Payment.
```

The processor call happens before the lock. The stub is synchronous and
side-effect free. A Stripe processor will perform the external capture or
return a webhook result, then the same recording path runs under the lock.

### Guards

- `booking.pending_payment?`, except when the booking is confirmed and a
  succeeded charge exists.
- `pending_expires_at` is nil or in the future.
- `booking.total` is positive.
- No succeeded charge exists.
- The booking has not been cancelled or abandoned.

### Errors

- `Payments::NotPayable`
- `Payments::HoldExpired`
- `Payments::AlreadyCharged`
- `Payments::InvalidAmount`

The payment controller renders the payment page with a 422 and the error.
The token stays in the session and the form body, never in a Location.

## 8. Data and schema

Add one partial unique index:

```ruby
add_index :payments, :booking_id,
  unique: true,
  where: "kind = 0 AND status = 1",
  name: "index_payments_on_one_succeeded_charge_per_booking"
```

`kind = 0` is `charge`; `status = 1` is `succeeded`.

Model changes:

- `Booking#succeeded_charge` as a scoped `has_one`.
- A `Payment` validation that a charge is positive and a refund is negative.
- No new columns.

## 9. Controllers and views

### `Public::PaymentsController#start`

- `before_action :set_token_page_headers`
- `before_action :set_pending_booking` reads `session[:booking_token]`,
  finds the booking, and redirects when the booking is missing or not
  payable.
- If `pending_payment`, create a checkout session and redirect to its
  `url`. The stub calls `Payments::StubCheckout.create`; a real provider
  calls `Stripe::Checkout::Session.create` and redirects to `session.url`.
- If `confirmed`, redirect to `booking_path(token)`.
- If `pending_admin_approval`, redirect to `booking_path(token)`.
- If `abandoned` or `cancelled`, redirect to `booking_path(token)`.

There is no visible review page. The booking form was the review, and the
token-bearing page is only reached after the provider callback.

### `Public::PaymentsController#stub`

- Load the checkout from `params[:session_id]` with
  `Payments::StubCheckout.find`.
- Return 404 if the session is unknown, expired, or the stub is disabled.
- Redirect to the session’s `success_url` if it is already paid.
- Render a separate view marked “Stub payment provider”.
- Show the lodge, stay, amount, hold expiry, and session id.
- Show “Pay now (test)” and a cancel link to the session’s `cancel_url`.
- The view and form carry the checkout session id, never the booking token.

This endpoint is the local stand-in for Stripe’s hosted page. It is
development/test only and must never be the production payment surface.

### `Public::PaymentsController#create`

- `rate_limit to: 10, within: 1.minute, only: :create`
- Load the checkout from `params[:session_id]`.
- Return 404 if unknown, expired, or the stub is disabled.
- Call `Payments::Capture` with the checkout’s booking.
- On success, redirect to the checkout’s `success_url`, matching Stripe’s
  redirect to `success_url`. Do not redirect straight to the token page.
- On `Payments::ServiceError`, re-render the stub provider page with 422
  and the error. Do not redirect to a token-bearing path.

The capture here stands in for Stripe’s `checkout.session.completed`
webhook. A real provider calls the same `Payments::Capture` from
`ProcessPaymentJob`.

### `Public::PaymentsController#return`

- Load the checkout from `params[:session_id]`.
- Return 404 if unknown, expired, or the stub is disabled.
- If the booking is not confirmed, send the browser back to the provider
  page rather than trusting the query string.
- If confirmed, redirect to `booking_path(token)`. Use the token already in
  the browser session; if it is missing or stale (return in another
  browser), rotate the confirmation token so the guest still lands on a
  live link.

The return route is a convenience. The webhook is the authoritative
fulfilment path, and `Payments::Capture` is idempotent so both can run.

### `Public::BookingsController#create`

Change the success redirect:

- bed booking (`pending_payment`) -> `start_booking_payment_path`
- whole-lodge (`pending_admin_approval`) -> `booking_path(token)`

### `Public::BookingsController#show`

This is now the confirmation page. Keep the booking summary and cancellation
preview. Add:

- confirmed status copy
- “Save this link” with the current URL
- no-store and no-referrer headers

### `Public::BookingsController#cancel`

Redirect success to `booking_path(token)` instead of the removed tokenless
confirmation page. The token is in the redirect; the redirect log filter
covers it.

### Remove

- `Public::BookingsController#confirmation`
- `app/views/public/bookings/confirmation.html.erb`
- `bookings_confirmation_path` references

## 10. Token redaction

The final redirect to `GET /bookings/:token` puts the token in a `Location`
header. Rails logs `Redirected to ...`, and `filter_parameters` does not touch
that string. Add a redirect log filter.

The existing request-path filter must exclude every static subpath:

```
/bookings/payment
/bookings/pay
/bookings/payment/return
/bookings/cancel
```

The redirect filter redacts the token segment in `Redirected to` lines for
both `ActionController::LogSubscriber` and `ActionDispatch::LogSubscriber`.
It must handle absolute URLs, because the log line contains the full
`http://host/bookings/<token>` location.

Keep:

- `Cache-Control: no-store` on the payment screen and confirmation page.
- `Referrer-Policy: no-referrer` on both.
- nginx path redaction for `/bookings/:token`.
- no pre-payment page or form carrying the raw token.

### 10.1 Log redaction tests

These are required tests, not optional checks.

**Request path filter**

- `/bookings/<token>` becomes `/bookings/[FILTERED]`.
- `/bookings/<token>?page=2` keeps the query string and redacts the token.
- `/bookings/payment`, `/bookings/payment/stub`, `/bookings/pay`,
  `/bookings/payment/return`, `/bookings/cancel`, and `/bookings` are left
  unchanged.

**Redirect filter**

- `http://www.example.com/bookings/<token>` becomes
  `http://www.example.com/bookings/[FILTERED]`.
- The filter applies to the `Redirected to` line emitted by both
  `ActionController::LogSubscriber` and `ActionDispatch::LogSubscriber`.
- Static redirect locations are left unchanged.

**End-to-end log capture**

Capture `Rails.logger` for each flow and assert the raw token is absent:

- `POST /bookings` for a whole-lodge request, which redirects to
  `/bookings/<token>`.
- `POST /bookings/pay?session_id=...`, which redirects through the success
  URL to `/bookings/<token>`.
- `POST /bookings/cancel` success, which redirects to `/bookings/<token>`.
- `GET /bookings/<token>` itself.

In each case:

- assert the response `Location` header of the final redirect does contain
  the token, because that is the intended bearer URL;
- assert the captured log does not contain the raw token;
- assert the captured log contains `/bookings/[FILTERED]`;
- assert the checkout session id in the pay request is not treated as a
  token and is not redacted.

Use a fixed raw token in the test, not a random one, so the assertion cannot
accidentally match other log content.

### 10.2 Nginx check

The Rails tests cannot cover the nginx access log. Add a deployment check
that a request to `/bookings/<token>` writes `/bookings/[redacted]` and that
the static payment paths are not mistaken for tokens. The existing nginx
`map` rule may redact `/bookings/payment` and `/bookings/pay` because they
look like token paths. That is harmless, but the deployment check should
record the actual output.

## 11. Configuration

- `PAYMENT_PROCESSOR` defaults to `manual`.
- `Payments.stub_enabled?` is true only when `PAYMENT_PROCESSOR=stub` and the
  environment is not production.
- Development and test set `PAYMENT_PROCESSOR=stub`.
- Production leaves it unset. The payment handoff does not redirect to the
  stub page and `POST /bookings/pay` returns 404.
- The real provider path is a follow-up.

## 12. Tests

### Service

- Creates a succeeded charge and confirms a pending booking.
- Writes `payment_succeeded` then `confirmed`.
- Charges `booking.total` and `booking.currency`.
- Is idempotent: a second call returns the same charge and adds no events.
- Refuses `draft`, `pending_admin_approval`, `confirmed` without a charge,
  `cancelled`, `abandoned`, and `completed`.
- Refuses an expired hold and writes nothing.
- Attributes a public stub to the booking’s actor and an admin capture to
  the admin.
- Runs under the booking row lock.

### Concurrency

- The sweep wins: the booking is abandoned, and the payment raises
  `Payments::NotPayable` with no charge.
- The payment wins: the booking is confirmed, and the sweep skips it.
- Two payments race: exactly one charge is written and both callers return
  it.

### Integration

- A bed booking submit redirects through the tokenless payment handoff to
  the stub provider page with a `cs_stub_...` session id.
- A whole-lodge submit redirects to the access page, not the payment handoff.
- The stub provider page shows the amount, hold expiry, session id, pay form,
  and cancel link.
- The payment handoff renders an unavailable page when the stub is disabled.
- `POST /bookings/pay?session_id=...` confirms the booking and redirects to
  the session’s success URL.
- The success URL redirects to `/bookings/:token`, the first response that
  carries the token.
- The checkout completes with no booking token in the browser session,
  proving the signed session alone identifies the booking.
- The return in a fresh browser rotates the token and still lands on a live
  confirmation page.
- The final page has the token in the URL.
- The tokenless confirmation route is gone.
- The payment handoff, stub page, and confirmation page are `no-store` and
  `no-referrer`.
- The access page shows the confirmed status and the refund preview.

### Log redaction

- The request path filter redacts `/bookings/<token>` and leaves every static
  booking path unchanged.
- The redirect filter redacts absolute and relative `/bookings/<token>`
  locations.
- The `Redirected to` line is filtered for payment success, whole-lodge
  submit, and cancellation success.
- The captured log for each of those flows contains no raw token.
- The response `Location` header still contains the token, because the
  confirmation page is the bearer URL.
- The checkout session id on `POST /bookings/pay` is not logged as a token
  and is not redacted.

### Model

- The partial unique index rejects a second succeeded charge.
- A charge must be positive and a refund negative.

## 13. Edge cases

| Case | Behaviour |
|---|---|
| Hold expired, sweep not yet run | Payment refuses, no charge. |
| Sweep wins the race | Payment sees `abandoned`, refuses. |
| Payment wins the race | Sweep sees `confirmed`, skips. |
| Double click pay | Second call returns the first charge. |
| Two concurrent payments | Booking row lock and unique index allow one. |
| Whole-lodge awaiting approval | Access page, no pay form. |
| Already confirmed | Payment screen redirects to the access page. |
| Stub disabled | Payment screen has no form; POST returns 404. |
| Checkout session missing or tampered | Provider page and pay endpoint return 404. |
| Checkout session expired | Provider page and pay endpoint return 404; the sweep abandons the booking. |
| Return before capture | Return redirects to the provider page; it never trusts the query string. |
| Return in another browser | The return rotates the confirmation token and redirects to the fresh link. |
| Session token missing | Payment screen redirects to root. |
| Token in redirect log | Filtered. |
| Late external charge after cancellation | Deferred to the Stripe slice. |

## 14. Follow-ups this slice exposes

| # | Item | Belongs to |
|---|---|---|
| P1 | Stripe hosted checkout and PaymentIntent creation | Stripe slice |
| P2 | Stripe webhook, signature verification, `ProcessPaymentJob` | Stripe slice |
| P3 | Provider return route and callback | Stripe slice |
| P4 | Late-charge refund or admin flag after expiry/cancellation | Stripe slice |
| P5 | Failed-payment retry and terminal failure policy | Payments |
| P6 | Admin manual bank-transfer confirmation UI | Admin UI |
| P7 | Payment received and refund processed emails | Email slice |
| P8 | Refund through the real processor | Refunds |
| P9 | Payment receipt view | Public UI |

## 15. Acceptance criteria

- [ ] A bed booking submit lands on the stub provider page through the
      tokenless payment handoff.
- [ ] The stub provider page shows the amount and hold expiry.
- [ ] The stub pay confirms the booking and lands on `/bookings/:token`.
- [ ] The confirmation page has the token in the URL and shows the
      confirmed status.
- [ ] The tokenless confirmation route is removed.
- [ ] A whole-lodge submit lands on the access page and cannot pay before
      approval.
- [ ] A second payment attempt writes nothing new.
- [ ] An expired hold cannot be paid.
- [ ] The payment handoff, stub page, and confirmation page are `no-store`
      and `no-referrer`.
- [ ] The raw token never appears in a pre-payment page, form, or URL.
- [ ] The raw token does not appear in the Rails log for payment success,
      whole-lodge submit, cancellation success, or the confirmation request.
- [ ] The `Location` header still contains the token, and the logged redirect
      contains `/bookings/[FILTERED]`.
- [ ] The sweep and the payment do not both win.
- [ ] The stub is 404 in production.
- [ ] Full test, lint, and security gate is green.

## 16. Files

### New

```
app/services/payments.rb
app/services/payments/capture.rb
app/services/payments/result.rb
app/services/payments/stub_processor.rb
app/services/payments/service_error.rb
app/services/payments/not_payable.rb
app/services/payments/hold_expired.rb
app/services/payments/already_charged.rb
app/services/payments/invalid_amount.rb
app/controllers/public/payments_controller.rb
app/views/public/payments/new.html.erb
config/initializers/redirect_token_redaction.rb
test/services/payments/capture_test.rb
test/services/payments/stub_processor_test.rb
test/integration/public_payment_test.rb
test/integration/redirect_log_redaction_test.rb
```

### Changed

```
config/routes.rb
app/controllers/public/bookings_controller.rb
app/models/payment.rb
app/models/booking.rb
app/views/public/bookings/show.html.erb
app/helpers/public/bookings_helper.rb
config/initializers/booking_token_redaction.rb
db/schema.rb
test/integration/public_booking_flow_test.rb
test/integration/public_cancellation_test.rb
test/integration/token_redaction_test.rb
test/test_helper.rb
architecture/09-public-booking-flow-plan.md
architecture/STATUS.md
architecture/TODO.md
```

### Removed

```
app/views/public/bookings/confirmation.html.erb
```
