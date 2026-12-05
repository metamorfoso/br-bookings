# Stripe Integration Notes

**Status:** research, not implemented  
**Last updated:** 2026-12-05  
**Related:** `10-payments-plan.md` §4–§9

## 1. Why this note exists

The stub now follows Stripe Checkout’s shape rather than a bespoke pay form.
This note records the Stripe pattern, maps it onto our domain, and lists the
gaps a real integration must close.

Sources:

- <https://docs.stripe.com/payments/checkout/how-checkout-works>
- <https://docs.stripe.com/payments/checkout/custom-success-page>
- <https://docs.stripe.com/checkout/fulfillment>
- <https://docs.stripe.com/webhooks>
- <https://docs.stripe.com/api/checkout/sessions/create>

## 2. The Stripe hosted Checkout lifecycle

1. The server creates a `Checkout Session` with `mode=payment`, line items,
   `success_url`, `cancel_url`, and a `client_reference_id`.
2. Stripe returns the session, including an opaque `cs_...` id and a hosted
   `url`.
3. The server redirects the browser to `url`. The browser never sees our
   booking token or our price calculation.
4. The guest pays on Stripe’s page. Stripe handles card data, SCA, wallets,
   and validation.
5. Stripe sends `checkout.session.completed` to our webhook. This is the
   authoritative fulfillment signal, not the browser redirect.
6. Stripe redirects the browser to `success_url`, which includes
   `{CHECKOUT_SESSION_ID}`. The success page looks the session up server-side
   and renders the result. It must not be the only fulfillment path.

Stripe’s documented rule is blunt: a guest can pay and then lose the network
before the landing page loads, so fulfillment must be driven by the webhook.
The landing page is a convenience.

## 3. What the stub now mirrors

| Stripe | Stub |
|---|---|
| `Checkout Session` with `id` and `url` | `Payments::CheckoutSession` |
| `Stripe::Checkout::Session.create` | `Payments::StubCheckout.create` |
| Session lookup by `cs_...` id | `Payments::StubCheckout.find` |
| `client_reference_id` | booking id, signed into the stub session |
| `success_url` | `GET /bookings/payment/return?session_id=...` |
| `cancel_url` | the lodge availability page |
| `expires_at` | the booking hold expiry |
| `payment_status` | `unpaid` until the booking is confirmed |
| Hosted page in a URL | `GET /bookings/payment/stub?session_id=...` |
| Webhook fulfilment | `POST /bookings/pay` captures synchronously |
| Success redirect | `303` to `success_url`, then `303` to the booking token |

The stub session id is a signed, expiring message containing the booking id.
It is opaque to the browser and tamper-proof. It replaces the old browser
session lookup, so the payment path now works like a webhook would: the
signed session alone identifies the booking.

The booking token is still kept in the browser session only for the final
`GET /bookings/:token` redirect. If the return happens in another browser, the
return action rotates the token and sends the guest to the fresh link.

## 4. Field mapping for the real adapter

`Payments::CheckoutSession` is the adapter boundary. A Stripe adapter returns
the same object:

```ruby
Payments::CheckoutSession.new(
  id: session.id,
  booking: booking,
  url: session.url,
  success_url: return_booking_payment_url(session_id: session.id),
  cancel_url: session.cancel_url,
  client_reference_id: session.client_reference_id,
  expires_at: Time.zone.at(session.expires_at),
  payment_status: session.payment_status
)
```

The Stripe request should carry:

```ruby
Stripe::Checkout::Session.create(
  mode: "payment",
  submit_type: "book",
  client_reference_id: booking.id,
  customer_email: booking.contact_email,
  metadata: {
    booking_id: booking.id,
    booking_reference: booking.reference
  },
  line_items: [{
    quantity: 1,
    price_data: {
      currency: booking.currency.downcase,
      unit_amount: (booking.total * 100).to_i,
      product_data: { name: "Beds at #{booking.lodge.name}" }
    }
  }],
  success_url: return_booking_payment_url + "?session_id={CHECKOUT_SESSION_ID}",
  cancel_url: availability_lodge_url(booking.lodge, dates...),
  expires_at: booking.pending_expires_at.to_i
)
```

Stripe amounts are integer minor units. Our `BigDecimal` total must be
converted once, at the adapter, and the charge written back from
`booking.total`, not from the Stripe amount.

## 5. Gaps the real integration must close

### 5.1 Expiry mismatch

Stripe Checkout sessions expire no sooner than **30 minutes** after creation
and no later than 24 hours. Our self-service hold is **15 minutes**. We cannot
pass a 15-minute `expires_at` to Stripe; the API rejects it.

Options:

- Raise the self-service hold to at least 30 minutes.
- Let the Stripe session outlive the hold, and treat a payment after the hold
  expires as a late charge that needs a refund or an admin flag.
- Create the session lazily and keep the hold independent.

The stub currently expires with the hold, which is the stricter behaviour and
matches the sweep. The real slice must choose one of the options above.

### 5.2 Webhook is the authoritative fulfillment path

`checkout.session.completed` and
`checkout.session.async_payment_succeeded` must call the same reconciler. The
return route calls it too, with one bounded retrieve. Both paths are
idempotent, so a duplicate webhook and a return page hit converge on one
attempt and one applied charge. See
`12-payment-confirmation-states.md` §7.

Required webhook handling:

- Verify `Stripe-Signature` with `Stripe::Webhook.construct_event` and the raw
  request body.
- Exempt the endpoint from CSRF.
- Return `2xx` before doing slow work; enqueue `ProcessPaymentJob`.
- Record the Stripe event id to deduplicate redeliveries. Event ordering is
  not guaranteed; never use `created` for ordering.
- Handle both `checkout.session.completed` (immediate methods) and
  `checkout.session.async_payment_succeeded` (delayed methods).

### 5.3 Cancellation and abandonment

Handle `checkout.session.expired` by leaving the booking in
`pending_payment` until the hold sweep abandons it, or abandon immediately.
The two paths must not disagree.

When a booking is cancelled or abandoned while a Stripe session is open, call
`Stripe::Checkout::Session.expire` so the guest cannot pay a dead booking.
A late charge still needs a refund or an admin flag.

### 5.4 Token handling

Stripe never sees the booking token. `client_reference_id` and `metadata`
carry the booking id, which is not a bearer credential.

The return route must not rotate the token on a GET. It redirects to the token
page only when the browser session already holds the token. Otherwise it
renders the confirmation read-only, and the durable link comes from email. See
`12-payment-confirmation-states.md` §10.

### 5.5 Idempotency and ordering

- One applied charge per booking is enforced by the partial unique index and
  `Payments::ApplyPaidAttempt`. A duplicate provider charge is a real ledger
  row with `applied_at = nil`, not a silent no-op.
- Pass an idempotency key to Stripe when creating the session, so a retried
  form submit does not create two sessions.
- Stripe retries webhooks for up to three days. Deduplicate on event id and
  keep `Capture` idempotent.

### 5.6 Local testing

Use Stripe test mode and the Stripe CLI instead of extending the stub:

```bash
stripe listen --forward-to localhost:3000/webhooks/stripe
stripe trigger checkout.session.completed
```

The CLI prints the `whsec_...` secret for the local listener. The standard
test card is `4242 4242 4242 4242`, any future expiry, any CVC, and any
postal code.

Keep the stub for tests that need no network. Do not let the stub grow into a
second payment implementation; its job is to exercise our flow, not Stripe’s.

## 6. Recommendation

1. Keep `Payments::CheckoutSession` as the adapter contract. Add `status` and
   `payment_intent` to it.
2. Add `Payments::StripeCheckout` that returns that object from the Stripe
   API.
3. Add `checkout_attempts` and `stripe_events` per
   `12-payment-confirmation-states.md` §5.
4. Add `POST /webhooks/stripe` and `Payments::StripeWebhook` that verifies the
   signature and enqueues `ProcessPaymentJob`.
5. Make `ProcessPaymentJob` call `Payments::ReconcileAttempt` with the
   Checkout Session id. The reconciler records the attempt and applies a paid
   attempt through `Payments::ApplyPaidAttempt`.
6. Resolve the 15-minute hold versus 30-minute Stripe session expiry before
   writing the adapter. The invariant is that no open session outlives a live
   hold.
