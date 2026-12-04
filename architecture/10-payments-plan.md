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
  Payment review (tokenless)
    Booking summary
    Contact details
    Amount due
    Hold expiry
    [Continue to test payment]
        |
        v
  Stub provider page (development/test only)
    Explicitly marked as a mock
    [Pay now (test)]
        |
        v
  Stub: POST /bookings/pay, token in the body
  Real: redirect to the provider, then callback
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
| D2 | Where does the form submit? | `POST /bookings` redirects a bed booking to the payment screen. A whole-lodge request goes to the access page. |
| D3 | Is the payment screen tokenless? | Yes. It reads `session[:booking_token]`. The token is in the form body, not the URL. |
| D4 | What does the stub look like? | A separate, explicitly marked provider page at `GET /bookings/payment/stub`. It shows the amount, hold expiry, and a test Pay button, and posts to `POST /bookings/pay`. It is fenced off from the review screen so it cannot be mistaken for production UI. |
| D5 | What does a real provider look like? | The payment review creates a hosted checkout and redirects away. The provider calls back to a tokenless return route. The callback calls the same `Payments::Capture`. |
| D6 | When is the booking confirmed? | Only after the success callback. The payment screen does not confirm. |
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
GET  /bookings/payment        -> public/payments#new       (tokenless, session)
POST /bookings/pay            -> public/payments#create    (token in body)
GET  /bookings/payment/return -> public/payments#return    (future provider callback)
GET  /bookings/:token         -> public/bookings#show      (confirmation/access)
POST /bookings/cancel         -> public/bookings#cancel    (token in body)
```

Remove:

```
GET /bookings/confirmation
```

Static routes must be declared before `GET /bookings/:token`.

The token never appears in the payment screen URL or in the redirect that
follows `POST /bookings`. It appears only in the final confirmation URL.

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

### `Public::PaymentsController#new`

- `before_action :set_token_page_headers`
- `before_action :set_pending_booking` reads `session[:booking_token]`,
  finds the booking, and redirects when the booking is missing or not
  payable.
- If `pending_payment`, render the payment review.
- If `confirmed`, redirect to `booking_path(token)`.
- If `pending_admin_approval`, redirect to `booking_path(token)`.
- If `abandoned` or `cancelled`, redirect to `booking_path(token)`.

The payment review shows:

- booking summary and amount due
- hold expiry
- “Continue to test payment” when the stub is enabled, or a notice that
  payment is not configured

Contact details stay on the booking form, where the guest reviews them
immediately before creating the hold. The review does not repeat them.

It intentionally has no access link. The review is not a durable booking
surface; the token-bearing page is only reached after the provider callback.

### `Public::PaymentsController#stub`

- Same session lookup and status guards as `#new`.
- Return 404 unless `Payments.stub_enabled?`.
- Render a separate view marked “Stub payment provider”.
- Show the amount, hold expiry, and “Pay now (test)”.
- Post to `POST /bookings/pay` with the token in the body.

This endpoint is the local stand-in for the hosted provider page. It is
development/test only and must never be the production payment surface.

### `Public::PaymentsController#create`

- `rate_limit to: 10, within: 1.minute, only: :create`
- Find the booking by the body token.
- Return 404 if unknown or the stub is disabled.
- Call `Payments::Capture`.
- On success, set `session[:booking_token] = token` and redirect to
  `booking_path(token)` with a notice.
- On `Payments::ServiceError`, re-render the stub provider page with 422
  and the error. Do not redirect to a token-bearing path.

### `Public::BookingsController#create`

Change the success redirect:

- bed booking (`pending_payment`) -> `new_booking_payment_path`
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
- `data-turbo-prefetch="false"` on the access link.
- nginx path redaction for `/bookings/:token`.

### 10.1 Log redaction tests

These are required tests, not optional checks.

**Request path filter**

- `/bookings/<token>` becomes `/bookings/[FILTERED]`.
- `/bookings/<token>?page=2` keeps the query string and redacts the token.
- `/bookings/payment`, `/bookings/pay`, `/bookings/payment/return`,
  `/bookings/cancel`, and `/bookings` are left unchanged.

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
- `POST /bookings/pay` success, which redirects to `/bookings/<token>`.
- `POST /bookings/cancel` success, which redirects to `/bookings/<token>`.
- `GET /bookings/<token>` itself.

In each case:

- assert the response `Location` header does contain the token, because that
  is the intended bearer URL;
- assert the captured log does not contain the raw token;
- assert the captured log contains `/bookings/[FILTERED]`;
- assert the `POST /bookings/pay` body token is not present in the log.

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
- Production leaves it unset. The payment screen does not show a stub pay
  form and `POST /bookings/pay` returns 404.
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

- A bed booking submit redirects to the payment screen.
- A whole-lodge submit redirects to the access page, not the payment screen.
- The payment screen shows the amount, hold expiry, and pay form.
- The payment screen hides the pay form when the stub is disabled.
- `POST /bookings/pay` confirms the booking and redirects to
  `/bookings/:token`.
- The final page has the token in the URL.
- The tokenless confirmation route is gone.
- The payment screen and confirmation page are `no-store` and `no-referrer`.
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
- The body token on `POST /bookings/pay` is not logged.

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

- [ ] A bed booking submit lands on the payment screen.
- [ ] The payment screen shows the amount and hold expiry.
- [ ] The stub pay confirms the booking and lands on `/bookings/:token`.
- [ ] The confirmation page has the token in the URL and shows the
      confirmed status.
- [ ] The tokenless confirmation route is removed.
- [ ] A whole-lodge submit lands on the access page and cannot pay before
      approval.
- [ ] A second payment attempt writes nothing new.
- [ ] An expired hold cannot be paid.
- [ ] The payment screen and confirmation page are `no-store` and
      `no-referrer`.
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
