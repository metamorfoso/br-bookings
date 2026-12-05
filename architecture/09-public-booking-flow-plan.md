# Public Booking Flow — Vertical Slice Plan

**Status:** implemented (party-size changes supersede parts of this plan)  
**Last updated:** 2026-12-03  
**Predecessor:** `08-booking-creation-plan.md` (draft creation and hold expiry)  
**Source of truth:** `01-domain-model.md` §3.9, §3.10, §3.15, §4.4–§4.7,
§6, §7.0, §7.1, §7.3, §9, §11.4, §11.7; `03-stack.md` §4.12, §6.1–§6.5;
`02-operations.md` §3.3; `STATUS.md`; `TODO.md`.

> **Update 2026-12-04:** `10-payments-plan.md` supersedes decision D7 and
> the tokenless confirmation page. A bed booking now goes from the form to a
> tokenless payment screen, and the bearer-token access page is the
> confirmation page. Whole-lodge requests still land on the access page.

> **Update 2026-12-03:** party size was removed from the system. The
> booking is for beds only. There is no party-size input, no stored
> `party_size`, and no capacity check. Where this document still mentions
> `party_size`, treat it as superseded.

> **This is one slice and one flow:** *find a lodge → see free beds → see a
> live price → confirm → get an access link → use that link to view or
> cancel.* The endpoints stay small; the frontend is Hotwire, not a sequence
> of full-page form posts.

---

## 1. Scope

### In scope

| # | Piece | Built on |
|---|---|---|
| 1 | Lodge list and availability page for a lodge + date range | `Availability::BedAvailability`, `Policy`, `Lodge` |
| 2 | Booking form (lodge, dates, bed mix, party, contact, optional type, member fields) | `BookingCreator` |
| 3 | Real-time, read-only price quote as the member changes the form | new `Pricing::Quote`, `Pricing::Calculator` |
| 4 | In-place confirm guard: re-price under the lodge lock and update the summary if the price changed | `BookingSubmitter`, new `PriceChanged` |
| 5 | Submit the created draft | `BookingSubmitter` |
| 6 | Confirmation page that renders the access link | `BookingCreator::Result#raw_token`, `Booking.find_by_confirmation_token` |
| 7 | Cancellation preview and self-service cancellation | `Cancellation::Preview`, `BookingCanceller` |
| 8 | Minimal member access (shared credential, session flag) | domain §7.1 |
| 9 | Hotwire frontend: Turbo Drive, Turbo Streams, Stimulus, importmap | Rails 8.1 |
| 10 | Token redaction, no-store/no-referrer headers, rate limits | `03-stack.md` §6.1–§6.5 |
| 11 | Integration/system tests and slice documentation | Minitest, Capybara |

### Out of scope

- **Payment capture and `confirm`.** The flow ends at `pending_payment` (or
  `pending_admin_approval` for a whole lodge). No charge is taken and the
  confirmation page must say so.
- **Transactional email.** The raw token is shown once on the confirmation
  page; no email is sent. Lost links are an admin re-send problem for a later
  slice.
- **Admin UI / ActiveAdmin / approval queue.** Whole-lodge requests enter
  `pending_admin_approval` and wait.
- **A separate confirm page.** The confirm step is a summary region updated
  in place. A full-page review exists only as the no-JS fallback.
- **Live availability broadcasts from other users.** HTTP Turbo Streams are
  enough; ActionCable is not involved.
- **Client-side pricing.** The price always comes from the server.
- **Booking lookup by email.** Domain §7.4 deliberately forbids it.
- **Token rotation / re-send.**
- **JavaScript calendar or a date-range picker.** Server-rendered date form.
- **Admin edits, flat-rate overrides, re-pricing, cancellation reversal.**
- **New tables, columns, states, or event types.** No migration.
- **Slugs for lodges.** UUIDs in URLs for v1.

### Explicitly not changed

- `BookingCreator`, `BookingCanceller`, `Availability::BedAvailability`, the
  AASM graph, the audit rules, and the request/draft semantics.
- The controller composes the services; it does not allocate, price, or
  write request rows.

Two additive service changes are in scope:

1. `Pricing::Calculator` gains an optional `bed_count:` keyword so a quote
   can price the requested mix without allocated beds.
2. `BookingSubmitter` gains an optional `expected_total:` guard so the final
   submit can detect a price discrepancy after taking the lodge lock.

---

## 2. What already exists

| Piece | State | Use in this slice |
|---|---|---|
| `Availability::BedAvailability` | Built; the single definition of "free" | Availability counts, whole-lodge check |
| `BookingCreator` | Built; returns `Result(booking, raw_token)` | Form submission |
| `BookingSubmitter` | Built; allocate → price → transition under a lodge lock | Submit after create |
| `BookingPricer` | Built; the only pricing writer | Final authoritative price |
| `Pricing::Calculator` | Built; pure, writes nothing | Read-only quote |
| `DraftDiscarder` | Built; deletes a clean draft | Cleanup after a failed submit |
| `BookingCanceller` | Built; cancellation row, refund, release, audit | Self-service cancellation |
| `Cancellation::Preview` | Built; read-only refund preview | Cancellation copy |
| `Lodge#effective_policy`, `Policy` flags | Built | Availability page options |
| `Booking.find_by_confirmation_token` | Built | Access page |
| `Lodge#active_beds`, `Bed.active` | Built | Availability totals |
| Public routes/controllers/views | **Missing** | This slice |
| Hotwire (Turbo/Stimulus/importmap) | **Missing** | This slice |
| Member credential gate | **Missing** | Minimal gate (D7) |
| Token path redaction | **Missing** | `03-stack.md` §6.2 |
| Rate limiting | **Missing** | Rails `rate_limit` |

### Gaps this slice closes

- There is no URL a member can open.
- `BookingCreator` and `BookingSubmitter` have no caller.
- There is no way to see the price before beds are held.
- The raw confirmation token has no delivery surface.
- `BookingCanceller` has no self-service caller.
- A failed submit leaves an orphan draft; the flow now discards it (D4).
- Token-bearing URLs are not yet filtered from the Rails log.
- The public surface has no JavaScript pipeline or HTML-over-the-wire layer.

### Gaps this slice does **not** close

- No payment, so `pending_payment` still expires after 24 hours with no way
  to pay.
- No email, so the access link is shown once and not delivered.
- Whole-lodge requests still need an admin to approve.
- `BookingSubmitter` still keys the approval route off `booking_kind`, not
  `requires_admin_approval` (`08` follow-up 1).

---

## 3. UX model

This is the important architectural change from the first draft: the flow is
**not** a sequence of full-page form posts. It is a server-rendered page with
three live regions:

1. **Availability** — free beds by kind, from `BedAvailability`.
2. **Booking summary** — price, explanation, and the confirm button.
3. **Form fields** — untouched while the summary updates, so focus and typing
   are never lost.

```text
GET /lodges/:id/availability
  server renders:
    - date form
    - availability table
    - booking form
    - initial booking summary (price for the default/selected mix)

member changes a pricing field
  -> debounced POST /bookings/review
  -> Turbo Stream replaces #booking-summary
     price, explanatory text, hidden quoted_total, confirm button

member clicks "Confirm and hold these beds"
  -> POST /bookings with quoted_total
       price matches     -> 303 GET /bookings/confirmation
       price changed     -> 200 Turbo Stream replaces #booking-summary
                            (new price, "Price updated" text, new button)
       beds taken        -> 200 Turbo Stream replaces #booking-summary
                            (explanation, updated availability, disabled button)
```

The confirm step is not a URL. It is the moment the summary's button is
pressed. The server's final guard is the only authority.

### Why this shape

- **The quote is read-only and can lag.** It is a convenience. The submit is
  the only thing that holds beds.
- **The final guard is cheap.** `BookingSubmitter` already takes the lodge
  lock and prices before transitioning; comparing the locked total to the
  quoted total is a few lines and a rollback.
- **No full page on a price discrepancy.** A Turbo Stream updates the three
  things that changed: price, explanation, button.
- **Progressive enhancement.** The same endpoints render full pages when
  JavaScript is unavailable.

### Default selection

To avoid an empty price panel on first load:

- If the policy offers beds and a bed kind is free, preselect **one bed of
  the smallest-capacity available kind** and render the initial quote
  server-side.
- If only whole-lodge is offered, preselect whole lodge.
- If nothing is available, render "No beds available for these dates" and no
  confirm button.

This is a UX default, not a business rule; the member can change it. It also
gives the page a price immediately without an initial XHR.

---

## 4. Routes and endpoints

```
GET    /                                      -> lodge list
GET    /lodges/:lodge_id/availability         -> availability + form + initial quote
POST   /bookings/review                       -> read-only quote (Turbo Stream or full HTML fallback)
POST   /bookings                              -> create + submit; expected_total guard
GET    /bookings/confirmation                 -> tokenless confirmation / "save this link"
GET    /bookings/:token                       -> access page (view + cancel section)
POST   /bookings/cancel                       -> self-service cancellation
POST   /member/verify                         -> enter shared member credential
DELETE /member                                -> leave member mode
```

### Route file

```ruby
root "public/lodges#index"

scope module: "public" do
  resources :lodges, only: [] do
    get :availability, on: :member
  end

  resources :bookings, only: [ :create ]

  post "bookings/review", to: "bookings#review", as: :review_bookings

  get  "bookings/confirmation", to: "bookings#confirmation",
       as: :bookings_confirmation
  get  "bookings/:token", to: "bookings#show", as: :booking,
       constraints: { token: /[A-Za-z0-9_-]+/ }
  post "bookings/cancel", to: "bookings#cancel", as: :cancel_booking

  post   "member/verify", to: "member_sessions#create", as: :member_verify
  delete "member",        to: "member_sessions#destroy", as: :member_logout
end
```

Static routes must be declared **before** `GET /bookings/:token`, or the token
route swallows them.

### Why these shapes

- **`POST /bookings/review` is the quote endpoint.** It carries form data in
  the body (no PII in the URL), writes nothing, and can respond with either a
  Turbo Stream (JS) or a full review page (no-JS fallback).
- **`POST /bookings` is the only write path.** It composes `BookingCreator`
  then `BookingSubmitter`, exactly as before, but now accepts `quoted_total`.
- **`GET /bookings/confirmation` is tokenless.** If `POST /bookings`
  redirected to `/bookings/:token`, Rails would log
  `Redirected to …/bookings/<token>` and the token would land in the Rails
  log despite the path filter. The raw token is held in the session for the
  confirmation render and appears only in the link shown to the user.
- **The access page uses the path token** (`GET /bookings/:token`), as domain
  §7.3 and `03-stack.md` §6.2 require.
- **Cancellation submits to a tokenless path** (`POST /bookings/cancel`)
  with the token in the request body, as `03-stack.md` §6.3 requires. There is
  **no** `GET /bookings/:token/cancel` route.
- **The cancellation UI lives on the access page.** It is a section, not a
  separate page, so the token never needs to be copied into another GET URL.

---

## 5. Decisions

| # | Question | Decision |
|---|---|---|
| D1 | Full-page flow or app-like flow? | Hotwire: Turbo Drive for navigation, Turbo Streams for the quote/confirm region, Stimulus for debounce and toggles |
| D2 | Where does the price come from? | Server-only. `Pricing::Quote` reads the same engine; no client-side pricing |
| D3 | When is the quote updated? | On pricing-field changes, debounced; server-rendered initial quote on page load |
| D4 | What happens when final submit fails? | Discard the clean draft, update the summary in place, keep the member on the form |
| D5 | Is there a confirm page? | No. The summary region is the confirm step. A full review page exists only as the no-JS fallback |
| D6 | How is a price discrepancy handled? | Final guard in `BookingSubmitter` compares the locked total to `quoted_total`; mismatch rolls back and streams a new quote |
| D7 | Where does the confirmation page live? | Tokenless `GET /bookings/confirmation`, backed by `session[:booking_token]` |
| D8 | Where does cancellation live? | Preview + form on `GET /bookings/:token`; `POST /bookings/cancel` with the token in the body |
| D9 | Is member access in scope? | Yes: one shared credential endpoint + session flag; `is_member_booking` never comes from a param |
| D10 | What does confirmation say? | "Beds held until …" or "awaiting approval", never "confirmed" — no payment exists |
| D11 | Date range rules | Default today → tomorrow; reject past check-in, reversed ranges, and ranges over 60 nights |
| D12 | How is the token kept out of logs? | No token in redirects; prepend `ActionDispatch::Request#filtered_path`; nginx rule per ops |
| D13 | Double-submit protection | Session nonce + in-flight button state + rate limit; durable idempotency is follow-up |
| D14 | Which errors are shown verbatim? | User-fixable booking errors; pricing/config faults get a generic message and a log line |
| D15 | Does the flow require JavaScript? | No. Live quote is enhanced; full-page fallback works |
| D16 | Is the token rotated or emailed? | No; shown once, no email, no re-send in this slice |

### D1 — Hotwire, not an SPA

Use **Turbo Drive** for the remaining page navigations, **Turbo Streams** for
the live quote and confirm guard, and **Stimulus** for debounce, whole-lodge
toggling, and submit state.

- Rails-native, server-rendered, ERB stays the source of truth.
- No separate JSON API and no duplicated money formatting.
- Progressive enhancement: the same controllers render full HTML when JS is
  absent.
- No ActionCable. HTTP Turbo Streams are enough. Broadcasts from other users
  are out of scope.

The app currently has no JS pipeline. Add:

```ruby
# Gemfile
gem "turbo-rails"
gem "stimulus-rails"
gem "importmap-rails"
```

```bash
bin/rails importmap:install turbo:install stimulus:install
```

Then add `javascript_importmap_tags` to
`app/views/layouts/application.html.erb`. No Node or bundler is required.

### D2 — The server is the only pricer

The browser never calculates a price. It sends the pricing fields and renders
the server's HTML. This preserves the single source of truth and avoids a
second implementation of discounts, overrides, night types, and rounding.

The quote endpoint is read-only. The final submit is the only writer.

### D3 — Quote on change, initial quote on load

- The availability page renders an initial `Pricing::Quote` server-side for
  the default selection (D-default above). No initial XHR, no empty panel.
- Stimulus listens to **pricing fields only**:
  `start_date`, `end_date`, `booking_kind`, bed counts, `party_size`,
  `accommodation_type_id`, `member_work_party_credits`.
- It debounces ~250–300 ms, aborts the previous request, and ignores
  out-of-order responses.
- Contact fields do not trigger a quote. The quote request omits them
  entirely.
- The summary shows "Updating price…" and disables confirm while a request is
  in flight.
- The quote **prices** the requested mix; it does not allocate or reserve
  beds. Availability and party capacity are checked authoritatively at
  confirm. The availability table beside the form remains the truthful
  "is it free?" signal.

### D4 — A failed final submit returns to the form, not a new page

A final submit can fail because:

- the price changed under the lock (`PriceChanged`);
- the beds were taken (`BedRequestUnfulfillable`, `WholeLodgeUnavailable`);
- the party no longer fits (`PartyTooLarge`);
- pricing is not configured (`PricingServiceError`);
- a validation races (rare).

In every case the draft is clean after the submit transaction rolls back.
`Public::BookingForm` discards it, then the controller responds with:

- a Turbo Stream replacing `#booking-summary` with the error, the fresh
  quote, and the right button state; or
- the availability page (422) for the no-JS fallback.

The member never leaves the form. Their contact details and dates are intact.

### D5 — No confirm page

The confirm step is the summary region:

- price breakdown;
- explanatory text ("Beds are free", "Only 2 bunks left", "Price updated
  after checking availability", "Those beds were just taken");
- hidden `quoted_total`;
- confirm button.

Clicking confirm submits the whole form to `POST /bookings`. If the price
matches, the response is a redirect. If it does not, the response is a Turbo
Stream that updates the region and asks the member to confirm the new price.

A full `review.html.erb` exists only for the no-JS fallback (`POST
/bookings/review` with `Accept: text/html`).

### D6 — The final guard lives in `BookingSubmitter`

`BookingSubmitter` already owns the ordering and the lodge lock. Add an
optional `expected_total:`:

```ruby
BookingSubmitter.new(booking, expected_total: form.quoted_total).call
```

After `BookingPricer` writes the price and **before** `transition!`:

```ruby
def guard_expected_total!
  return if expected_total.nil?

  expected = Pricing::Amounts.round(expected_total)
  actual   = Pricing::Amounts.round(booking.total)
  return if expected == actual

  raise PriceChanged.new(expected: expected, actual: actual)
end
```

`PriceChanged` is a `BookingServiceError` carrying both amounts. The raise
unwinds the transaction, so the assignments, snapshot, line items, and
pricing event are all rolled back. The draft created by `BookingCreator`
remains clean; the controller discards it and re-quotes from the form values.

The hidden `quoted_total` is a UX guard, not a security boundary. The server
always computes the authoritative total.

### D7 — Confirmation is tokenless

`POST /bookings` on success:

```ruby
session[:booking_token] = result.raw_token
redirect_to bookings_confirmation_path, status: :see_other
```

`GET /bookings/confirmation` reads `session[:booking_token]`, finds the
booking, and renders:

- the booking summary and status;
- the **access link** — the absolute `GET /bookings/:token` URL — in a
  copyable form;
- a plain warning that the link is the only way back in, because email is
  not built yet.

If the session has no token (direct visit, cleared cookie), redirect to the
lodge list with a neutral message.

This page is deliberately **not** the access page. Its URL contains no
secret, so it can be bookmarked or shared without granting access. The
access page `GET /bookings/:token` remains the bearer-credential surface.

**Why not redirect straight to `/bookings/:token`?** Rails logs
`Redirected to <location>` at info level, and `filter_parameters` does not
touch that string. A token in the `Location` header would therefore be
written to the Rails log. The tokenless redirect avoids the leak by
construction.

After a successful cancellation the controller redirects to the same
confirmation page, so the post-cancel URL is also tokenless.

### D8 — Cancellation is a section of the access page

`GET /bookings/:token`:

1. Finds the booking by token; unknown/blank token → `404`.
2. Stores `session[:booking_token] = params[:token]` so a later redirect
   after cancellation can return to the confirmation page.
3. Renders the booking summary and, when cancellable, the refund preview
   from `Cancellation::Preview`.
4. Renders a cancellation form:

```erb
<%= form_with url: cancel_booking_path, method: :post do |f| %>
  <%= hidden_field_tag :token, params[:token] %>
  <%= hidden_field_tag :expected_refund_amount, refund.actual_refund_amount %>
  <%= select_tag :reason, options_for_select(self_service_reasons) %>
  <%= text_area_tag :explanation %>
  <%= submit_tag "Cancel booking" %>
<% end %>
```

`POST /bookings/cancel`:

- Finds the booking by the **body** token (`params[:token]`), never by a
  path segment.
- Calls `BookingCanceller.new(booking, actor: :self_service, reason:,
  explanation:, expected_refund_amount:).call`.
- On success: `session[:booking_token] = token`; redirect to
  `/bookings/confirmation` with a success message.
- On `RefundChanged`: no writes; re-render the access page `422` with the
  new preview and the reason/explanation preserved, so the member can
  confirm the new figure.
- On other `CancellationServiceError`: re-render the access page `422`
  with the message.

The `expected_refund_amount` hidden field is the existing staleness guard;
it is why the UI does not silently commit to a figure the member did not
see.

### D9 — Minimal member access

There are no accounts. The member path is a shared credential:

- `POST /member/verify` with `credential`.
- Compare against `ENV["MEMBER_BOOKING_CREDENTIAL"]` using a
  length-independent digest comparison
  (`ActiveSupport::SecurityUtils.secure_compare` over SHA-256 digests).
- On success: `session[:member_verified_at] = Time.current.to_i`, then
  `redirect_back fallback_location: root_path, allow_other_host: false`.
- On failure: the same redirect with
  `flash[:alert] = "That credential is not correct."` (post/redirect/get,
  so the availability page keeps its date range). Do not reveal whether the
  env var is set.
- If the env var is blank, the member form is hidden and verification is
  refused (fail closed).
- Expire member mode after 12 hours: compare
  `Time.current.to_i - session[:member_verified_at]`.
- `DELETE /member` clears the flag and redirects back.

The booking form sets `is_member_booking` from the **session**, never from a
form param. The member selects one of the active `MemberDiscount` tier
`code`s, shown only in member mode; the form maps that code to the tier's
`min_credits` before `BookingCreator` is called. A guest's code is dropped
entirely, matching domain §3.14 ("a guest's credits are ignored entirely").

Rate-limit verification (D13): 5 attempts/minute/IP.

### D10 — Confirmation copy is truthful about payment

This slice cannot charge. The confirmation/access page therefore says:

- `pending_payment`: "Your beds are held until {pending_expires_at}. No
  payment has been taken yet."
- `pending_admin_approval`: "Your whole-lodge request has been received and
  is awaiting approval. Your beds are held."
- `confirmed`: "Your booking is confirmed." (reachable only via admin/payment
  paths, not this flow)
- `cancelled`: cancellation summary.
- `abandoned`: "This hold has expired."
- `draft` / `completed`: not reachable through the token flow; treat as
  `404`.

No "Pay now" button, no fake payment status.

### D11 — Date-range validation

`Public::LodgeAvailability` parses and validates the query params:

| Rule | Failure |
|---|---|
| Both dates parse as ISO-8601 | "Choose valid check-in and check-out dates." |
| `start_date >= Time.zone.today` | "Check-in cannot be in the past." |
| `end_date > start_date` | "Check-out must be after check-in." |
| `(end_date - start_date) <= 60` | "Choose a stay of 60 nights or fewer." |
| Missing params | Default to today → tomorrow |

Invalid input renders the date form with errors and **no booking form**; it
does not fall back silently to a different range.

`end_date` is checkout (exclusive), matching `Booking#night_dates` and
`Availability::BedAvailability#nights`.

### D12 — Token redaction

Three layers, defence in depth:

1. **No token in a redirect.** D7/D8 keep every `Location` tokenless.
2. **Rails request log.** Prepend a module to
   `ActionDispatch::Request#filtered_path`:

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

   This leaves routing untouched (the stack's middleware sketch warns that
   mutating `PATH_INFO` can break routing). It redacts `/bookings/<token>`
   and leaves `/bookings/confirmation`, `/bookings/cancel`, and `/bookings`
   alone.
3. **nginx.** The production `map` rule in `02-operations.md` §3.3 must
   match `/bookings/<token>` and anything beneath it that carries a token.
   This slice adds no token-bearing sub-path, so the existing anchored rule
   is sufficient; adding one later is a new redaction rule.

Also add `:credential` and `:member_credential` to
`config/initializers/filter_parameter_logging.rb`. `:token` is already
filtered for the cancellation body.

`Referrer-Policy: no-referrer` and `Cache-Control: no-store` are set on
`GET /bookings/:token`, `GET /bookings/confirmation`, and the availability
page. The layout adds `rel="noreferrer"` to any external link.

### D13 — Duplicate-submit protection

A double-click can create two bookings and hold two sets of beds. Full
protection needs a durable idempotency key; this slice does the cheap part:

- `GET /lodges/:id/availability` puts a random nonce in the session and in
  a hidden form field. It survives the review fallback page.
- `POST /bookings` with a nonce that was already consumed redirects to the
  confirmation page instead of creating a second booking.
- Stimulus disables the confirm button while a request is in flight.
- `rate_limit to: 10, within: 1.minute, only: :create` and
  `rate_limit to: 60, within: 1.minute, only: :review`.
- The confirm button is disabled on click where JS is available.

**Known limitation:** two truly concurrent posts with the same nonce can
both pass the check. A durable idempotency key is follow-up F2; the rate
limit and the lodge lock make this unlikely and bounded.

### D14 — Error mapping

`Public::BookingForm` catches `BookingServiceError` and classifies it. The
controller decides whether the response is a Turbo Stream or a full page.

| Family | Example | UI |
|---|---|---|
| Price discrepancy | `PriceChanged` | Stream new quote; "Price updated — confirm again"; no draft kept |
| Availability | `BedRequestUnfulfillable`, `WholeLodgeUnavailable` | Stream summary + fresh availability; "Those beds were just taken"; confirm disabled until re-quote |
| Form/user | `PartyTooLarge`, `EmptyBedRequest`, `InvalidBedRequest`, `AccommodationTypeNotOffered`, `NoActiveBeds`, `LodgeNotBookable` | Show `error.message`; summary updated; confirm disabled until fields change |
| Pricing/config | `PricingServiceError` (`PricingTableNotFound`, `PricingCellMissing`, `DiscountTierNotFound`, `FlatRateUnsupported`, …) | Log the class and message; show "This lodge is not taking bookings for those dates right now. Please contact the club." |
| State/race | `BookingNotSubmittable`, `AlreadyPriced` | Log; show the generic message; discard if still a clean draft |
| Unexpected | anything else | Let it raise (500); do not swallow |

Model validation failures (`ActiveRecord::RecordInvalid`) copy
`booking.errors` onto the form and re-render without a generic message.
No booking row exists in that case.

`ActiveRecord::RecordNotUnique` from assignment insertion is treated as
"those beds were just taken" and discarded, because the lodge lock should
have converted it into `BedRequestUnfulfillable`; if it still happens, the
member gets a usable message rather than a 500.

### D15 — No-JS fallback

The endpoints are the same:

- `POST /bookings/review` with `Accept: text/html` renders
  `public/bookings/review.html.erb` (details + summary + confirm button).
- `POST /bookings` with `Accept: text/html` on failure renders the
  availability page with the updated summary and `422`; on success it
  redirects.
- Date changes remain a GET form.
- The no-JS review page is a full page; that is acceptable because it is the
  fallback, not the primary experience.

This is not optional polish: it keeps the flow usable if the JS fails to load
and makes the server contract testable without a browser.

### D16 — No token rotation, no email

The raw token is minted by `BookingCreator` and shown once. There is no
re-send, no rotation, and no email in this slice. The confirmation page says
so. Admin re-send is a later slice; `Booking#rotate_confirmation_token!`
already exists.

---

## 6. Frontend architecture

### 6.1 Setup

Add to the layout:

```erb
<%= javascript_importmap_tags %>
```

`app/javascript/application.js`:

```js
import "@hotwired/turbo-rails"
import "./controllers"
```

`app/javascript/controllers/index.js` is generated by
`stimulus:install`; it eager-loads the controllers.

No Node, no `yarn`, no `bun`. `importmap-rails` serves the pinned modules
from the gems and `app/javascript`.

### 6.2 Regions and partials

The availability page is one form with a summary region:

```erb
<%= form_with url: review_bookings_path, method: :post,
      data: {
        controller: "booking-quote",
        booking_quote_url_value: review_bookings_path,
        turbo_stream: true
      },
      html: { id: "booking-form" } do |f| %>

  <%# lodge/date hidden fields, booking kind, bed counts, party,
      contact, accommodation type, member fields %>

  <%= render "public/bookings/summary",
        form: f, booking: @booking, quote: @quote, message: @message %>
<% end %>
```

`_summary.html.erb`:

```erb
<div id="booking-summary" aria-live="polite">
  <% if quote %>
    <dl>
      <dt>Base price</dt><dd><%= money(quote.base_price) %></dd>
      <dt>Discounts</dt><dd><%= money(quote.discount_amount) %></dd>
      <dt>Total</dt><dd><%= money(quote.total) %></dd>
    </dl>
    <%= hidden_field_tag :quoted_total, money_value(quote.total) %>
  <% end %>

  <p><%= message %></p>

  <button type="submit"
          form="booking-form"
          formaction="<%= bookings_path %>"
          formmethod="post"
          data-booking-quote-target="confirm"
          data-turbo-submits-with="Holding beds…"
          <%= "disabled" unless quote %>>
    <%= quote ? "Confirm and hold these beds" : "Choose beds to see a price" %>
  </button>
</div>
```

- The form's default action is the quote endpoint; the confirm button
  overrides it with `formaction="/bookings"`.
- The summary is the only region replaced by a quote response.
- The hidden `quoted_total` updates with every quote.
- The form fields live outside the summary, so they are never re-rendered.

Optional second region if availability counts need to update on a final
failure:

```erb
<div id="availability-summary"><%= render "availability", ... %></div>
```

The controller can emit a second `turbo_stream.replace` for it.

### 6.3 Stimulus: `booking_quote_controller`

Responsibilities:

- Find pricing inputs via `data-quote-field`.
- On `input`/`change`, debounce ~250–300 ms.
- Disable the confirm button immediately and show "Updating price…".
- Build a `FormData` containing **pricing fields only** plus the CSRF token.
- `fetch(reviewUrl, { method: "POST", body, headers: { Accept:
  "text/vnd.turbo-stream.html", "X-CSRF-Token": csrf } })`.
- Abort the previous request with `AbortController`; ignore `AbortError`.
- Ignore out-of-order responses with a monotonically increasing request id.
- On success: `window.Turbo.renderStreamMessage(await response.text())`
  (`turbo-rails` assigns the Turbo instance to `window.Turbo`).
- On network failure: keep the confirm button disabled and show "Could not
  update the price. Try again."
- On `turbo:submit-start` for the final confirm: set the confirm button to
  its submitting state (Turbo's `data-turbo-submits-with` also works).

Pseudo-code:

```js
import { Controller } from "@hotwired/stimulus"
import "@hotwired/turbo-rails"

export default class extends Controller {
  static targets = ["confirm"]
  static values = { url: String, delay: { type: Number, default: 300 } }

  connect() {
    this.sequence = 0
    this.abortController = null
    this.onInput = this.onInput.bind(this)
    this.element.querySelectorAll("[data-quote-field]").forEach((el) => {
      el.addEventListener("input", this.onInput)
      el.addEventListener("change", this.onInput)
    })
  }

  disconnect() {
    this.abortController?.abort()
    // remove listeners
  }

  onInput() {
    this.setPending(true)
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.refresh(), this.delayValue)
  }

  async refresh() {
    const id = ++this.sequence
    this.abortController?.abort()
    this.abortController = new AbortController()

    const formData = this.pricingFormData()
    try {
      const response = await fetch(this.urlValue, {
        method: "POST",
        body: formData,
        headers: {
          Accept: "text/vnd.turbo-stream.html",
          "X-CSRF-Token": this.csrfToken()
        },
        signal: this.abortController.signal
      })
      if (id !== this.sequence) return
      window.Turbo.renderStreamMessage(await response.text())
    } catch (error) {
      if (error.name === "AbortError") return
      this.showError("Could not update the price. Try again.")
    }
  }
}
```

`booking_kind_controller` (small, optional but useful):

- Toggle the bed-count section and the whole-lodge note on the `bed`/`lodge`
  radio.
- Trigger a quote on change.
- No server logic; the server still validates the shape.

### 6.4 Server response contracts

`Public::BookingsController#review`:

```ruby
respond_to do |format|
  format.turbo_stream do
    render turbo_stream: turbo_stream.replace(
      "booking-summary",
      partial: "public/bookings/summary",
      locals: { form: form, booking: form.booking, quote: quote, message: message }
    )
  end

  format.html do
    if review
      render :review
    else
      render "public/lodges/availability", status: :unprocessable_entity
    end
  end
end
```

Use **200** for the Turbo Stream response even when the quote is invalid or
unavailable; the body carries the state and the button is disabled. The HTML
fallback uses `422` for invalid input. This keeps Turbo's stream handling
simple and avoids treating a normal "those beds are gone" state as a server
error.

`Public::BookingsController#create`:

```ruby
if result.success?
  session[:booking_token] = result.raw_token
  redirect_to bookings_confirmation_path, status: :see_other
else
  respond_to do |format|
    format.turbo_stream do
      render turbo_stream: [
        turbo_stream.replace("booking-summary", partial: "public/bookings/summary",
                             locals: { ... }),
        turbo_stream.replace("availability-summary", partial: "public/bookings/availability",
                             locals: { ... })
      ]
    end

    format.html { render "public/lodges/availability", status: :unprocessable_entity }
  end
end
```

The final form has `data-turbo-stream="true"`, so Turbo Drive processes a
stream response to a normal form submission. On success the 303 redirect is
followed normally.

### 6.5 Turbo Drive and token pages

- `GET /bookings/:token` and `GET /bookings/confirmation` must be
  `Cache-Control: no-store` and carry
  `<meta name="turbo-cache-control" content="no-cache">`.
- The access link on the confirmation page must have
  `data-turbo-prefetch="false"` so hovering it does not request the bearer
  URL early.
- The availability page should also be `no-cache`; a cached guest/member
  state or stale quote is not useful. The final guard is the backstop.
- Turbo Drive navigation is fine for the token page: the URL remains in the
  address bar and the server still sees the path (and filters it from logs).

---

## 7. Server interfaces

### 7.1 `Pricing::Quote`

Read-only. No writes, no snapshot, no line items.

```ruby
quote = Pricing::Quote.new(booking).call
# => Pricing::Quote::Result
#    booking, base_price, member_discount_amount, override_discount_amount,
#    discount_amount, total, nights, tier, policy
```

Implementation:

```ruby
module Pricing
  class Quote
    Result = Struct.new(
      :booking, :base_price, :member_discount_amount,
      :override_discount_amount, :discount_amount, :total,
      :nights, :tier, :policy,
      keyword_init: true
    )

    def initialize(booking) = @booking = booking

    def call
      result = Calculator.new(booking, bed_count: booking.bed_count).call
      Result.new(
        booking: booking,
        base_price: result.base_price,
        member_discount_amount: result.member_discount_amount,
        override_discount_amount: result.override_discount_amount,
        discount_amount: result.discount_amount,
        total: result.total,
        nights: result.nights,
        tier: result.tier,
        policy: result.policy
      )
    end
  end
end
```

`Result` deliberately omits `snapshot` and `line_items`, so a caller cannot
mistake a quote for the frozen record.

### 7.2 `Pricing::Calculator` change

Current: the bed basis uses `beds.size`. New: optional `bed_count:`.

```ruby
Calculator.new(booking, beds: allocated)                  # submit, unchanged
Calculator.new(booking, bed_count: booking.bed_count)     # quote
```

- Add `@bed_count`.
- `bed_count` defaults to `beds.size`.
- `Night#beds` uses `bed_count`.
- `base_price` uses `bed_count` for the `bed` basis.
- The normal submit path passes allocated beds and is unchanged in behaviour.

### 7.3 `Public::LodgeAvailability`

Read-only presenter, testable without a controller.

```ruby
page = Public::LodgeAvailability.new(
  lodge: lodge,
  start_date: "2026-01-09",
  end_date:   "2026-01-11"
)

page.valid?
page.errors
page.start_date
page.end_date
page.nights
page.policy
page.bed_offered?
page.whole_lodge_offered?
page.kinds                  # [{ kind: "bunk", total: 4, free: 3 }, ...]
page.free_beds
page.active_beds
page.whole_lodge_available? # free_beds.size == active_beds.size && active_beds.any?
```

It delegates every "is it free?" question to
`Availability::BedAvailability`. It does not re-implement the closure or
assignment rules. It merges `free_counts_by_kind` with the lodge's active
bed counts only to include kinds that currently have zero free beds.

`page.policy` is for display. The authoritative gate remains
`TargetResolver#permitted_policy!` inside `BookingCreator`,
`BookingSubmitter`, and `Pricing::Calculator`.

### 7.4 `Public::BookingForm`

Thin form object over `BookingCreator`, with no business logic of its own.

```ruby
form = Public::BookingForm.new(
  lodge: lodge,
  member_verified: session[:member_verified_at].present?,
  params: params
)

form.review
# => Review(booking:, quote:) on success
# => nil on a handled failure; form.errors is populated
#    Review = Struct.new(:booking, :quote, keyword_init: true)

form.submit
# => BookingCreator::Result on success
# => nil on a handled failure; form.errors / form.outcome is populated
```

Responsibilities:

- Strong-param the booking fields (the controller may do this first).
- Build `requests` as `{ kind => count }`, dropping blanks and zeros.
- Force `requests = nil` for `booking_kind: "lodge"`.
- Resolve `accommodation_type` from the lodge's **active** offered types.
- Set `is_member_booking` from `member_verified`, never from params.
- Drop `member_work_party_credits` unless member-verified.
- Validate `party_size` and the credit count at the form layer.
- `#review`:
  - build the unsaved booking via `BookingCreator#build`;
  - validate only the pricing-relevant fields (dates, party, kind, requests,
    type) and ignore contact errors;
  - call `Pricing::Quote`;
  - write nothing.
- `#submit`:
  - `BookingCreator#call` (full validation, draft write);
  - `BookingSubmitter#call(expected_total: quoted_total)`;
  - on `PriceChanged`, discard the clean draft, re-quote, set
    `outcome = :price_changed`;
  - on availability/form errors, discard and set `outcome = :unavailable`;
  - on success, return the `BookingCreator::Result`.
- Preserve submitted values for the summary and no-JS re-render.

### 7.5 `Public::BookingsController`

| Action | Responsibility |
|---|---|
| `review` | Build form, `review`, respond with Turbo Stream summary or full review page |
| `create` | Build form, `submit`, set session token + redirect on success; stream summary on guard/availability failure; HTML fallback |
| `confirmation` | Read session token, find booking, render summary + access link |
| `show` | Find by path token, set session token, render access page + cancellation preview |
| `cancel` | Find by body token, call `BookingCanceller`, redirect or re-render `422` |

Before actions: find lodge / booking, set security headers, rate limits.
`rescue_from ActiveRecord::RecordNotFound` → `head :not_found` (no
information about whether a token ever existed).

### 7.6 `BookingSubmitter` guard

```ruby
def initialize(booking, expected_total: nil)
  @booking = booking
  @expected_total = expected_total
end

def call
  Booking.transaction do
    with_lodge_lock do
      ensure_submittable!
      beds = allocator.allocate
      allocator.write_assignments!(beds)
      BookingPricer.new(booking, beds: beds).call
      guard_expected_total!     # new
      transition!
    end
  end

  booking
end

private

def guard_expected_total!
  return if expected_total.nil?

  expected = Pricing::Amounts.round(expected_total)
  actual   = Pricing::Amounts.round(booking.total)
  return if expected == actual

  raise PriceChanged.new(expected: expected, actual: actual)
end
```

`PriceChanged`:

```ruby
class PriceChanged < BookingServiceError
  attr_reader :expected, :actual

  def initialize(expected: nil, actual: nil)
    @expected = expected
    @actual = actual
    super("The price changed from #{Pricing::Amounts.format(expected)} " \
          "to #{Pricing::Amounts.format(actual)}. Review the new total before confirming.")
  end
end
```

---

## 8. Flow, step by step

```
GET /lodges/:id/availability
  active lodge + valid date range
  -> Public::LodgeAvailability
  -> availability.free_counts_by_kind (single source of truth)
  -> policy flags -> which booking kinds are offered
  -> default mix (one bed of the smallest free kind, or whole lodge)
  -> Public::BookingForm#review (initial quote, no writes)
  -> render date form + availability + booking form + summary

member edits a pricing field
  -> Stimulus debounce
  -> POST /bookings/review (pricing fields + CSRF)
  -> Public::BookingForm#review
       -> BookingCreator#build (unsaved)
       -> pricing-field validation
       -> Pricing::Quote (read-only)
     on validation/pricing error:
       -> summary partial with message + disabled button
  -> Turbo Stream replace #booking-summary
  -> confirm button reflects the latest quote

member clicks "Confirm and hold these beds"
  -> POST /bookings (all fields + quoted_total + nonce)
  -> Public::BookingForm#submit
       -> BookingCreator#call (draft + request rows + token)
       -> BookingSubmitter#call(expected_total:)
            -> lodge lock
            -> allocate
            -> price
            -> guard_expected_total!
                 mismatch -> PriceChanged -> transaction rollback
            -> transition + hold
     on success:
       -> session[:booking_token] = raw_token
       -> 303 /bookings/confirmation
     on PriceChanged:
       -> discard the clean draft
       -> re-quote from form values
       -> Turbo Stream replace #booking-summary
          ("Price updated — confirm again", new quoted_total)
     on availability error:
       -> discard the clean draft
       -> re-quote / refresh availability
       -> Turbo Stream replace #booking-summary
          (and #availability-summary if needed)

GET /bookings/confirmation
  -> booking = Booking.find_by_confirmation_token(session[:booking_token])
  -> render status + summary + access link (GET /bookings/:token)

GET /bookings/:token
  -> booking = Booking.find_by_confirmation_token(params[:token]) or 404
  -> session[:booking_token] = params[:token]
  -> Cancellation::Preview.new(booking).call (if cancellable)
  -> render summary + cancellation section

POST /bookings/cancel
  -> booking = Booking.find_by_confirmation_token(params[:token]) or 404
  -> BookingCanceller.new(booking, actor: :self_service, ...).call
  -> session[:booking_token] = params[:token]
  -> 303 /bookings/confirmation
```

---

## 9. Edge cases

| Case | Behaviour |
|---|---|
| Lodge inactive | `404` on availability and booking |
| No policy for the check-in date | Availability page explains; no booking form |
| Policy offers neither kind | Availability page explains; no booking form |
| Bed count exceeds free | Number input `max`; quote says unavailable; submit refuses |
| Whole lodge not fully free | No whole-lodge option; forced submit refuses |
| Dates changed while form open | Quote and submit re-check under the lodge lock |
| Beds taken between quote and confirm | Final guard path: no hold, summary updated with the fresh quote/availability, confirm disabled until re-quote |
| Party larger than selected bed capacity | Quote can still price; final submit refuses; summary explains |
| No pricing table / cell | Quote fails before writes; generic message; confirm disabled |
| Rate card or credits change after quote | Final guard catches it; new price streamed; member confirms again |
| Member credential wrong | Redirect back with alert; no member mode |
| Member session expired | Form behaves as guest; credits dropped |
| Guest submits credits | Ignored |
| Double-click confirm | Button disabled in flight; nonce/rate limit backstop |
| Confirmation page opened directly | Redirect to lodge list |
| Unknown token | `404`; no "exists but expired" distinction |
| Booking already cancelled | Access page shows cancellation; no cancel form |
| Cancellation after check-in | Preview hidden; POST returns `CancellationDeadlinePassed` |
| Confirmed booking with no succeeded charge | Preview raises `NoChargeToRefund`; no cancel form; generic "contact the club" message |
| Refund changed since preview | No writes; new preview + `422` |
| Hold expires while viewing | Next render shows `abandoned`; cancel is refused |
| Token in URL | Redacted from Rails request log; `no-referrer`; not cached; no Turbo prefetch |
| Token in redirect | Impossible by design (D7/D8) |
| Quote request fails (network) | Summary shows "Could not update the price"; confirm disabled until retry |
| Quote response arrives out of order | Stimulus ignores it via sequence number |
| JS fails to load | Full-page review fallback still works |

---

## 10. Security, privacy, performance

### Security

- **Server-only pricing.** `quoted_total` is a UI guard; the server recomputes
  the authoritative total.
- **CSRF.** The quote `fetch` sends the CSRF token header; the normal form
  submission includes Rails' authenticity token.
- **Token handling.** Path token only on `GET /bookings/:token`; cancel token
  in the body; no token in redirects; log path filter; nginx rule per ops.
- **Turbo cache.** Token and confirmation pages are `no-store` /
  `turbo-cache-control: no-cache`; disable prefetch on the access link.
- **No IP or user-agent persistence.** Rate limiting is in-memory/cache, per
  domain §11.6.
- **Quote requests omit contact fields.** No unnecessary PII in the
  high-frequency endpoint.
- **Rate limits.** Quote 60/min; create 10/min; cancel 10/min; member verify
  5/min.
- **No ActionCable.** No websocket surface, no broadcasts, no additional
  credential exposure.

### Privacy

- Confirmation/access pages show contact details and booking PII; they are
  `no-store`, `no-referrer`, and not Turbo-cached.
- The quote endpoint receives only pricing fields; the final submit receives
  contact details over TLS.
- The raw token is never stored in the database or logs.

### Performance

- The initial quote is rendered server-side; no extra round trip on load.
- Quote requests are debounced, aborted, and ignored when stale.
- `BedAvailability` currently runs two queries per bed; acceptable at club
  scale. Batching is follow-up F9.
- Turbo Drive removes full-page reloads for navigation; Turbo Streams keep
  the form fields stable.
- No ActionCable, no polling, no background jobs added.

---

## 11. Tests

### `test/services/pricing/quote_test.rb`

- a quote equals the total written by `BookingPricer` for the same lodge,
  dates, mix, party, and member tier
- quote writes nothing (no booking, snapshot, line items, or events)
- whole-lodge quote uses the lodge rate and the active bed count
- a guest quote ignores credits; a member quote applies the tier
- an unpriced lodge raises `PricingServiceError` and writes nothing
- `Calculator` with `bed_count:` and no `beds:` returns the same amounts as
  the normal submit path

### `test/services/booking_submitter_test.rb`

- `expected_total` matching the locked total submits normally
- a mismatched `expected_total` raises `PriceChanged` and leaves the booking
  in `draft`
- the mismatch rolls back assignments, snapshot, line items, and events
- no `expected_total` preserves the existing behaviour
- the guard runs under the lodge lock (a second request still serialises)

### `test/forms/public/booking_form_test.rb`

- bed booking: request hash is normalized; zeros dropped; `is_member_booking`
  comes from the session flag, not a param
- whole-lodge: request params are dropped; `BookingCreator` receives none
- guest credits are dropped
- accommodation type must be an active offered type
- `review` writes nothing and ignores missing contact fields
- `review` rejects invalid dates/party/kind/empty requests
- model validation failure on submit populates form errors and writes nothing
- each `BookingServiceError` family is classified correctly
- a failed submit discards the draft (`Booking.count` unchanged)
- `PriceChanged` discards the draft and exposes the new quote
- success returns a `BookingCreator::Result` whose booking is
  `pending_payment` and whose token resolves

### `test/integration/public_availability_test.rb`

- lodge list excludes inactive lodges
- availability page renders free counts, policy options, the form, and an
  initial quote
- date form reloads with new params
- invalid dates show errors and no booking form
- inactive/unknown lodge is `404`
- the initial quote for the default mix equals the persisted submit total

### `test/integration/public_quote_test.rb`

- `POST /bookings/review` with `Accept: text/vnd.turbo-stream.html` returns
  `text/vnd.turbo-stream.html` and a `replace #booking-summary` stream
- the quote response includes the total, the hidden `quoted_total`, and an
  enabled confirm button
- an invalid/unavailable mix returns a disabled button and an explanation
- no booking, assignment, snapshot, line item, or event is written
- the quote endpoint omits/ignores contact fields
- a guest and a member receive different quotes for the same mix
- the quote endpoint is rate-limited (if the test cache store supports it)

### `test/integration/public_booking_flow_test.rb`

- happy path: GET availability → POST review → review shows the price and
  writes nothing → POST /bookings with the matching `quoted_total` → 303
  confirmation → page contains the `GET /bookings/:token` link → `Booking`
  is `pending_payment` with assignments, line items, total, and
  `pending_expires_at`
- the review total equals the persisted total
- raw token is not stored in the database and not in a redirect `Location`
- whole-lodge: review shows the lodge rate; submit reaches
  `pending_admin_approval`, `pending_expires_at` nil, all active beds held
- member booking: verified session produces `is_member_booking: true` and
  the member discount on both review and submit
- final guard mismatch: submit with a stale `quoted_total` returns a Turbo
  Stream with the new total, writes no booking, and discards the draft
- beds taken after quote: final submit returns a stream with the availability
  message, writes no booking, and discards the draft
- model validation failure → `422`, no booking row
- double sequential confirm with the same nonce does not create a second
  booking
- confirmation page without a session token redirects to the lodge list
- access page: unknown token `404`; `Cache-Control: no-store` and
  `Referrer-Policy: no-referrer` present
- access page shows bed mix, totals, and status copy; no bed numbers exposed

### `test/integration/public_cancellation_test.rb`

- pending booking: preview says no payment taken; POST cancels; creates a
  `BookingCancellation` with zero refund and no refund `Payment`; releases
  beds; redirects to tokenless confirmation
- confirmed booking with a succeeded charge: preview shows the rule
  description and amount; POST creates the refund `Payment` and releases
- `other` without explanation is refused
- deadline passed / already cancelled / not cancellable render `422`
- `expected_refund_amount` mismatch writes nothing and re-displays the new
  figure
- cancelled access page shows the cancellation record and no form

### `test/integration/token_redaction_test.rb`

- `ActionDispatch::Request#filtered_path` redacts `/bookings/<token>`
- it leaves `/bookings`, `/bookings/confirmation`, and `/bookings/cancel`
  alone
- a successful `POST /bookings` redirect has no token in `Location`

### `test/system/public_booking_flow_test.rb` (JS; optional if CI lacks Chrome)

- visit the availability page; the initial quote is visible
- change the bed mix and party; the quote updates without a page reload
- the confirm button is disabled while the quote is updating
- click confirm; the confirmation page and access link appear
- whole-lodge toggle shows/hides bed inputs and re-quotes
- no full-page navigation occurs during quote updates

### Verification

- `bin/rails test` green (expected ~480–520 runs)
- `bin/rails test:system` green where a browser is available
- `bin/rubocop` clean
- `bin/rails zeitwerk:check` clean
- `bundle exec brakeman -q` unchanged
- no schema change (`db:schema:dump` identical)

---

## 12. Files

### New

```
app/javascript/application.js
app/javascript/controllers/application.js
app/javascript/controllers/index.js
app/javascript/controllers/booking_quote_controller.js
app/javascript/controllers/booking_kind_controller.js
config/importmap.rb
app/controllers/public/base_controller.rb
app/controllers/public/lodges_controller.rb
app/controllers/public/bookings_controller.rb
app/controllers/public/member_sessions_controller.rb
app/forms/public/booking_form.rb
app/services/public/lodge_availability.rb
app/services/pricing/quote.rb
app/services/price_changed.rb
app/views/public/lodges/index.html.erb
app/views/public/lodges/availability.html.erb
app/views/public/bookings/review.html.erb
app/views/public/bookings/_summary.html.erb
app/views/public/bookings/_availability.html.erb
app/views/public/bookings/confirmation.html.erb
app/views/public/bookings/show.html.erb
app/views/public/bookings/_form.html.erb
app/views/public/bookings/_cancellation.html.erb
app/views/public/shared/_errors.html.erb
app/helpers/public/bookings_helper.rb
config/initializers/booking_token_redaction.rb
test/services/public/lodge_availability_test.rb
test/services/pricing/quote_test.rb
test/forms/public/booking_form_test.rb
test/integration/public_availability_test.rb
test/integration/public_quote_test.rb
test/integration/public_booking_flow_test.rb
test/integration/public_cancellation_test.rb
test/integration/token_redaction_test.rb
test/application_system_test_case.rb
test/system/public_booking_flow_test.rb
```

### Changed

```
Gemfile / Gemfile.lock                          # turbo-rails, stimulus-rails, importmap-rails
app/views/layouts/application.html.erb          # javascript_importmap_tags, main/flash/member mode
app/assets/stylesheets/application.css          # public styles + loading/disabled states
app/services/pricing/calculator.rb              # optional bed_count: keyword
app/services/pricing/night.rb                   # per-night count from bed_count
app/services/booking_submitter.rb               # expected_total guard
test/services/pricing/calculator_test.rb        # quote path coverage
test/services/booking_submitter_test.rb         # guard coverage
test/test_helper.rb                             # member/priceable-lodge helpers
config/routes.rb
config/initializers/filter_parameter_logging.rb # :credential, :member_credential
architecture/03-stack.md                        # route surface + Hotwire stack entry
architecture/STATUS.md                          # after implementation
architecture/TODO.md                            # after implementation
```

No migration, no schema change.

---

## 13. Build order

1. **Hotwire foundation.** Add the three gems, run the installers, add
   `javascript_importmap_tags`, and verify a trivial Stimulus controller and
   Turbo navigation work.
2. **Read-only availability.** Lodge list, `Public::LodgeAvailability`,
   availability page, date validation, initial summary placeholder.
3. **Quote service.** `Pricing::Calculator#bed_count`, `Pricing::Quote`, and
   the quote tests. No UI yet.
4. **Live quote.** `POST /bookings/review`, summary partial, Stimulus
   debounce/abort/fetch, Turbo Stream response, no-JS review fallback.
5. **Final submit + guard.** `BookingSubmitter#expected_total`, `PriceChanged`,
   `Public::BookingForm#submit`, stream responses, discard-on-failure.
6. **Access and cancellation.** Session confirmation page, access page,
   cancellation section, token redaction, security headers.
7. **Polish and verification.** Rate limits, error copy, CSS, system test,
   docs, full CI.

Each step leaves a working page; the live quote and guard are the only
JavaScript-dependent behaviours, and both have full-page fallbacks.

---

## 14. Acceptance criteria

- [ ] A member can go from the lodge list to a date range, see accurate free
      bed counts, and see a price without submitting.
- [ ] Changing the mix, party, dates, accommodation type, or member credits
      updates the price in place, without a full page reload.
- [ ] The confirm button is disabled while a quote is in flight and when the
      current selection is unpriceable/unavailable.
- [ ] The review/quote writes nothing; the final submit is the only writer.
- [ ] The review total equals the persisted total for the same inputs.
- [ ] A price discrepancy caught under the lodge lock updates the summary and
      asks for confirmation again; no partial booking is written.
- [ ] A beds-taken or pricing failure leaves no orphan booking and keeps the
      member on the form with a usable message.
- [ ] The booking is created by `BookingCreator` and submitted by
      `BookingSubmitter`; the controller contains no allocation or pricing.
- [ ] A successful submit lands on a tokenless confirmation page that shows
      the `GET /bookings/:token` access link.
- [ ] The raw token is shown in the page body, is not persisted, is not in a
      redirect `Location`, and is redacted from the request log.
- [ ] The access page shows status, totals, and a refund preview, and can
      cancel through `BookingCanceller`.
- [ ] Cancellation releases beds, writes the cancellation record and audit
      events, and shows the result.
- [ ] Unknown tokens return `404`; token pages are `no-store`, `no-referrer`,
      and not Turbo-prefetched.
- [ ] The no-JS fallback completes the same flow.
- [ ] Full test/lint/security gate is green.

---

## 15. Follow-ups this slice exposes

| # | Item | Belongs to |
|---|---|---|
| F1 | Durable idempotency key for `POST /bookings` (true concurrent double-submit) | Public flow / schema |
| F2 | Transactional email: send the access link instead of showing it once | Email slice |
| F3 | Payment capture + `confirm`, with the booking row locked and reloaded (domain §4.4) | Payments |
| F4 | Admin booking lookup by email + re-send (token rotation) | Admin UI |
| F5 | Admin approval queue for `pending_admin_approval` | Admin UI |
| F6 | Token re-send / rotation UI | Admin UI |
| F7 | Slugs for lodge URLs | Later |
| F8 | Batch the availability queries (currently two per bed) if a lodge grows | Performance |
| F9 | Quote caching (policy/table/tier lookups) if the live quote gets hot | Performance |
| F10 | ActionCable/broadcast availability if multi-user live updates become useful | Later |
| F11 | Rate-limit tuning and a shared cache store in production | Ops |
| F12 | Client-side optimistic quote for instant feedback (only if server round-trip feels slow) | Later |

---

## 16. Open questions

1. **Default mix.** Preselect one bed of the smallest free kind (plan) vs. no
   selection with a “Choose beds to see a price” state. The former gives an
   immediate price; the latter is less presumptuous.
2. **Quote trigger.** 300 ms after the last change (plan) vs. on blur only.
   On-change feels more “real-time”; blur reduces requests.
3. **Whole-lodge control.** Radio + Stimulus toggle (plan) vs. two separate
   tabs/cards. The radio is simpler and works without JS.
4. **Member gate.** Include the shared-credential POST + session now, or ship
   guest-only first? (Plan recommends include; it is one endpoint and one
   session flag.)
5. **Review-page edits (no-JS).** The fallback carries the payload in hidden
   fields; “Back” uses browser history. A server-side “edit details” path is
   not planned for v1.
6. **System test browser.** Is Chrome/Chromedriver available in CI? If not,
   the JS system test is local-only and the integration tests carry the
   contract.

---

## 17. Related documents

- `01-domain-model.md` — §3.9, §3.10, §3.15, §4.4–§4.7, §6, §7, §9, §11.4,
  §11.7
- `03-stack.md` — §4.12 public flow, §6.1–§6.5 token handling
- `02-operations.md` — §3.3 nginx token redaction
- `08-booking-creation-plan.md` — `BookingCreator`, hold expiry, follow-up 6
- `07-cancellation-services-plan.md` — `BookingCanceller`, preview, reasons
- `06-pricing-services-plan.md` — `Pricing::Calculator`, snapshots, line items
- `STATUS.md`, `TODO.md` — progress trackers
