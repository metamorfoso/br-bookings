# Service Layer Slice — Cancellation Services & Draft Discard

**Status:** implemented (2026-12-01)  
**Last updated:** 2026-12-01  
**Predecessor:** `06-pricing-services-plan.md` (pricing services)  
**Source of truth:** `01-domain-model.md` §3.9, §3.11, §3.15, §3.17, §4.1,
§4.2, §4.3, §4.4, §4.7, §6.3, §9, §11.2; `05-service-layer-plan.md`;
`06-pricing-services-plan.md`; `TODO.md` item 8.

> **Implemented.** The cancellation engine and draft discard are built:
> `Cancellation::PolicyResolver`, `Cancellation::RefundCalculator`,
> `Cancellation::Preview`, `Cancellation::SnapshotBuilder`,
> `BookingCanceller`, and `DraftDiscarder`. Drafts are no longer audited or
> cancellable, and `BookingPricer` writes its pricing event explicitly.
> 90 new tests; full suite 384 runs / 1021 assertions, green. RuboCop and
> Zeitwerk are clean; the schema is unchanged.

---

## 1. Scope

Build the **cancellation engine** and the **draft discard path**:

1. **Draft discard** — a draft is pre-booking form state, not a business
   record. It is hard-deleted with one application-log line and no audit
   row, cancellation row, payment, or email.
2. **Policy resolution** — resolve the applicable
   `CancellationPolicyRule` by date, lodge, accommodation type, and
   specificity (§3.15).
3. **Refund preview and computation** — compute the days-until-check-in
   figure in Pacific/Auckland, the rule’s percentage, and the refund
   amount, with an optional admin override (§3.15, §4.7).
4. **Cancellation record** — write exactly one `BookingCancellation` with
   the frozen §6.3 policy snapshot.
5. **Refund payment** — create the stub refund `Payment` when money is
   due; no zero-amount ledger artefact (§3.17, §4.7).
6. **Bed release and transition** — delete the `BedAssignment` rows,
   transition to `cancelled`, and append `cancelled`, `beds_released`, and
   (when a refund is made) `refund_processed` events (§4.4, §4.7, §9).
7. **Actor attribution** — admin cancellations are attributed to the
   admin, self-service cancellations to the guest/member (§9).
8. **Documentation** — remove `draft` from the cancellation lifecycle and
   record that the audit trail starts at `requested`.

### In scope

| Piece | Domain |
|---|---|
| Draft discard (hard delete, log only) | §4.7, §9 |
| Remove `draft → cancelled` | §4.1, §4.3, §4.7 |
| Draft edits are not audited | §9 |
| Pricing audit after removing draft edits | `06`, D7 |
| `CancellationPolicyRule` lookup and specificity | §3.15 |
| `matched_via`, `days_until_check_in` | §3.15, §6.3 |
| Refund percentage and amount | §3.15, §4.7 |
| Admin override and reason | §3.15, §4.7 |
| Refund preview / stale-preview guard | §3.15, §4.7 |
| `BookingCancellation.policy_snapshot` | §6.3 |
| Stub refund `Payment` | §3.17 |
| Bed release | §4.4 |
| Cancellation deadline | §4.7 |
| Actor attribution | §9 |
| Docs and status updates | — |

### Out of scope

- Cancellation **reversal** (`cancellation_reversed`) and refund
  corrections (`refund_corrected`) — a separate admin slice (§4.7).
- The public cancellation page and the admin cancellation UI.
- Transactional email (§8); the service returns the cancellation record
  for a future mailer.
- A real payment processor; v1 writes a stub `Payment`.
- `AbandonPendingPaymentJob` and the 24-hour hold expiry.
- Payment creation at confirmation; that belongs to the admin/booking
  flow. This slice consumes a charge that already exists.
- Re-pricing, refund reconciliation against partial charges, and
  multi-refund splitting.
- Changes to `Booking#decline`.
- ActiveAdmin and any UI.

### Explicitly not built

- No new database columns or migrations.
- No new `BookingEvent` types; `cancelled`, `beds_released`, and
  `refund_processed` already exist.
- No new state; `cancelled` already exists.
- No change to `Payment` semantics beyond writing the documented refund
  row.

---

## 2. Why this is the next slice

- It is the first item under **Next work** in `STATUS.md` and item 8 in
  `TODO.md`.
- All the persistence is already modelled: `BookingCancellation`,
  `CancellationPolicyRule`, the §6.3 snapshot reader, `Payment`, and
  `BedRelease`.
- It closes a real gap before the booking-creation path exists: a draft
  is currently cancellable, which would create a permanent cancellation
  record for a booking that was never submitted, priced, or charged.
- It is a prerequisite for the public booking flow (the cancel button),
  the admin booking queue, and the cancellation email.
- It is testable without any UI or payment provider.

---

## 3. What already exists

| Piece | State | Use in this slice |
|---|---|---|
| `Booking` | AASM states/events, `cancel`, `decline`, `abandon`, snapshots, audit callback, `pending_expires_at` | remove `draft` from `cancel`; add actor context; suppress draft edit events |
| `BookingReleaser` / `BedRelease` | transition + assignment deletion + `beds_released` event | reuse for `cancel!` |
| `BookingCancellation` | model, enums, validations, unique `booking_id`, `policy_snapshot!` | write one row per cancellation |
| `CancellationPolicyRule` | model, `active_on`, `by_specificity`, `covers_days_before_check_in?`, seeds | add the resolver query |
| `Snapshots::CancellationPolicySnapshotV1` | required keys, `matched_via` constant, amount parsing | round-trip the generated snapshot |
| `Payment` | kinds/status/processor, refund association, negative-amount test | write the stub refund |
| `BookingPricer` | prices a draft, relies on the draft `after_update` for the D7 event | give it an explicit audit event |
| `Availability::BedAvailability` | the single definition of “free” | no change |
| Test helpers | `build_booking`, `build_priced_booking`, `policy_snapshot_payload` | extend with cancellation builders |
| Seeds | three global cancellation rules, demo lodge | no change |

### Gaps in the existing code

- No service resolves a cancellation rule.
- No service computes a refund or renders a preview.
- No snapshot builder writes the §6.3 payload.
- No `BookingCanceller`; `BookingReleaser#cancel!` is a low-level
  primitive that would bypass the cancellation record.
- No `DraftDiscarder`.
- `Booking#cancel` still permits `draft`.
- Draft edits still append `BookingEvent` rows, which makes a draft
  undeletable (`dependent: :restrict_with_error` plus the DB trigger).
- `BookingPricer` relies on the draft `after_update` callback for its
  audit event, so blanket-suppressing draft events would erase the
  pricing totals.
- No actor override: an admin cancellation would currently be recorded
  as a member/guest action.
- `MATCHED_VIA` has no value for “no rule matched” or “policy not
  applicable”.
- No cancellation error classes.

---

## 4. Decisions

These are binding for the implementation. They resolve the ambiguity left
by the draft-cancellation review and the cancellation lifecycle.

| # | Question | Decision |
|---|---|---|
| D1 | Can a draft be cancelled? | No — drafts are discarded, not cancelled |
| D2 | When does the audit trail start? | At `requested`; draft edits are not audited |
| D3 | Which states can be cancelled? | `pending_payment`, `pending_admin_approval`, `confirmed` |
| D4 | Who can receive a refund? | Only a `confirmed` booking with a succeeded charge |
| D5 | How is “no rule” / “no payment” recorded? | `matched_via: "none"` / `"not_applicable"` |
| D6 | Refund amount and sign | Positive refund figures; negative `Payment.amount` |
| D7 | Who is the audit actor? | Admin id for admin actions; member/guest otherwise |
| D8 | Admin override | Admin only; reason required when it changes the outcome |
| D9 | Does `decline` create a cancellation? | No — decline is an approval outcome |
| D10 | How are races handled? | Booking row lock; draft discard also takes the lodge lock |
| D11 | Which reasons may a booker choose? | `guest_requested`, `member_no_longer_traveling`, `other` |
| D12 | What if the preview is stale? | `expected_refund_amount` mismatch raises; no writes |
| D13 | Reversal and refund correction | Deferred to a later admin slice |

### D1 — A draft is discarded, not cancelled

**Decided: remove `draft` from the AASM `cancel` transition and build a
separate `DraftDiscarder`.**

A draft is form state. It has no price, no `requested` event, no bed
hold, no payment, no confirmation link worth preserving, and no policy
decision to make. Cancelling it would consume the permanent
one-cancellation-per-booking slot (`BookingCancellation.booking_id` is
unique), write a policy snapshot for a booking that was never submitted,
and produce a “cancelled” record that no report can compare with real
cancellations.

The trade-off is deliberate: deleting the row means there is no durable
record that the draft existed. The application log is best-effort and
expires with normal log retention. That is the right trade for a form
that never became a booking.

The public UI action is **“Discard draft”**, not “Cancel booking”. A
discarded draft’s link simply 404s.

### D2 — The audit trail starts at `requested`

**Decided: a persisted draft has no `BookingEvent` rows.**

Changes:

- `Booking#record_attribute_change_event` returns early for `draft?`.
- `Booking#rotate_confirmation_token!` records `link_resent` only for a
  non-draft booking. Token rotation itself remains allowed; it is simply
  not a draft-audit fact.
- `Booking#destroy` is then possible for a draft with no events, because
  there is nothing for `dependent: :restrict_with_error` to block.

**The pricing exception.** `BookingPricer` currently relies on the draft
`after_update` callback to write the D7 `status_changed` event carrying
`base_price`, `discount_amount`, and `total`. If draft events are
suppressed and nothing replaces it, the pricing totals disappear from the
audit trail and the existing pricing tests fail.

`BookingPricer` must therefore write the event itself, immediately after
its `update!`, using the same diff exclusions as the callback. The event
is still inside the submit transaction:

```
allocate → price → (pricing status_changed) → submit → requested
```

If the submit fails, the transaction rolls back and the pricing event
disappears with it. The invariant is precise:

> On the production path, a **committed** draft has no events. The only
> event written while the row is still `draft` is the pricing event
> inside the submit transaction, which either commits with an immediate
> transition or rolls back.

`pending_expires_at` is operational metadata, not a business fact; it is
excluded from the automatic attribute diff so the post-transition clear
does not add a noise event.

This is a deliberate weakening of “every mutation produces an event”:
**every mutation of a submitted booking produces an event; pre-submit
state does not.**

### D3 — Cancellable states and the deadline

**Decided: `BookingCanceller` accepts `pending_payment`,
`pending_admin_approval`, and `confirmed` only.**

- `draft` → `DraftDiscarder`.
- `completed`, `abandoned`, `cancelled` → refused.
- Cancellation is permitted up to and including `start_date`; after that
  the stay has begun and early departure is out of scope (§4.7).
- `pending_expires_at` is cleared on cancellation because the hold no
  longer applies.

`Booking#cancel` itself is narrowed to the same three states. A direct
`booking.cancel` on a draft raises `AASM::InvalidTransition` rather than
producing a phantom cancellation.

### D4 — Refund eligibility

**Decided: only a `confirmed` booking with a succeeded charge can be
refunded.**

| State | Charge expected | `BookingCancellation` | Refund | `Payment` |
|---|---|---|---|---|
| `pending_payment` | no | yes, with `not_applicable` snapshot | 0 | no |
| `pending_admin_approval` | no | yes, with `not_applicable` snapshot | 0 | no |
| `confirmed` | yes | yes, with the resolved rule | rule or override | negative refund row |
| `confirmed` with no succeeded charge | — | refused (`NoChargeToRefund`) | — | — |

A pending cancellation still writes a `BookingCancellation`: it is a real
submitted request being withdrawn, and the permanent slot is correctly
consumed. It does not write a zero-amount `Payment`; that is a ledger
artefact, not a refund.

A confirmed booking with no charge is a data-integrity fault. Refusing
loudly is better than silently recording a 0% cancellation, because the
booking’s history says money moved when it did not.

### D5 — Snapshot vocabulary for “no rule” and “no payment”

The §6.3 snapshot requires every key, and `MATCHED_VIA` currently has only
the four real-rule values. A submitted booking can reach cancellation
with no matching rule, and a pending booking has no payment at all. Both
need an honest shape.

**Decided: add two values to `CancellationPolicySnapshotV1::MATCHED_VIA`:**

- `"none"` — no rule matched. The refund is 0 unless an admin overrides.
- `"not_applicable"` — the booking never reached `confirmed`, so no
  payment was taken and the policy was not evaluated.

No version bump is needed: no cancellation snapshots exist yet, and the
reader validates keys, not values. The constant is documentation and a
test target; adding values now is cheaper than inventing a fake rule.

Payloads:

**No rule matched**

```json
{
  "applied_rule_id": null,
  "applied_rule_name": "No rule matched",
  "applied_rule_description": "No cancellation policy applies to this booking, so no refund is due.",
  "matched_via": "none",
  "days_until_check_in": 9,
  "computed_refund_pct": 0,
  "refund_amount": "0.00",
  "actual_refund_pct": 0,
  "override_reason": null
}
```

**No payment taken**

```json
{
  "applied_rule_id": null,
  "applied_rule_name": "No payment taken",
  "applied_rule_description": "No payment had been taken for this booking, so no refund is due.",
  "matched_via": "not_applicable",
  "days_until_check_in": 9,
  "computed_refund_pct": 0,
  "refund_amount": "0.00",
  "actual_refund_pct": 0,
  "override_reason": null
}
```

An admin may override a no-rule cancellation (a goodwill refund). An
admin may **not** override a no-payment cancellation; there is nothing to
refund and a refund row would be fictitious.

### D6 — Refund sign, rounding, and zero amounts

`BookingCancellation.actual_refund_amount` and
`BookingCancellation.policy_snapshot.refund_amount` are **positive**
figures. `Payment.amount` is **negative** for a refund, because the
domain defines charges positive and refunds negative (§3.17), and the
existing `PaymentTest` pins that.

- Calculate with `BigDecimal`; round half-up to cents per refund
  (`Pricing::Amounts.round`).
- `actual_refund_amount = round(Booking.total × actual_refund_pct / 100)`.
- `payment.amount = -actual_refund_amount`.
- If the rounded refund is zero, create no `Payment`.
- `payment.currency = booking.currency`.
- Stub fields: `status: succeeded`, `processor: stub`,
  `stub_reason: "cancellation refund (stub)"`,
  `raw_response: {"stub" => true, "reason" => "cancellation refund"}`,
  `processed_at: Time.current`.

`Pricing::Amounts` is reused so cancellation and pricing share one
rounding rule. If a third consumer appears, promote it to a neutral
`Money` module; not now.

### D7 — Actor attribution

Today `Booking#actor_kind_for_audit` derives the actor from
`is_member_booking?`, so an admin cancellation would be recorded as a
member/guest action. `beds_released` would have the same problem.

**Decided: add `Booking#with_audit_actor(kind:, identifier:)`**, a block
helper that temporarily overrides `actor_kind_for_audit` and
`actor_identifier_for_audit`, restoring the previous values in `ensure`.

- Admin: `kind: "admin"`, `identifier: admin.id`.
- Self-service: no override; the existing member/guest logic applies.
- The block wraps `BookingReleaser#cancel!` and the
  `refund_processed` event, so every event in the cancellation sequence
  carries the same actor.

### D8 — Admin override

**Decided: `actual_refund_pct` is an admin-only parameter.**

- Self-service may not pass it; doing so raises
  `RefundOverrideNotPermitted`.
- The override must be `0..100` (the model validates the range).
- If it differs from `computed_refund_pct`, `override_reason` is
  required; otherwise `RefundOverrideReasonRequired` is raised.
- The snapshot records both the computed percentage and the actual
  percentage, so the audit can answer “what did the rule say?” and “what
  did we actually refund?”.
- A no-payment cancellation cannot be overridden.

### D9 — `decline` is not a cancellation

`Booking#decline` is the whole-lodge **approval decision**. It moves
`pending_admin_approval → cancelled`, records `admin_declined`, and
`BookingReleaser#decline!` releases the beds. It creates no
`BookingCancellation` and no refund, because no cancellation was
requested and no money moved.

That means the `cancelled` state can arise from a decline without a
cancellation record. This is deliberate and must be documented: the
“cancelled with a `BookingCancellation`” rule in §3.11 describes a
**cancellation**, not every path into the state.

Cancelling a pending approval is a different act and uses `cancel`, not
`decline`; it *does* create a cancellation record with a
`not_applicable` snapshot.

Reversal is out of scope, but when it is built it must refuse a declined
booking with no cancellation record rather than reversing it into a
confirmed booking with no price.

### D10 — Locking and races

- **`BookingCanceller`:** `booking.with_lock` around the re-check and all
  writes. The row lock serialises cancellation against admin edits and a
  second cancellation. No lodge lock is needed: cancellable states are
  post-submit, so no allocation is in flight.
- **`DraftDiscarder`:** take the **lodge advisory lock** first (the same
  `lodge:<id>` key `BookingSubmitter` uses), then `booking.with_lock`,
  then re-check `draft?`. This serialises discard against an in-flight
  submit. Lock order is lodge → booking, matching the submitter.
- **`BookingSubmitter`:** re-check the booking after taking the lodge
  lock (`reload`, `draft?`), raising `BookingNotSubmittable` if the
  draft was discarded. Without this, a discarded row leaves the submitter
  writing assignments against a deleted booking.
- The unique `booking_id` index remains the final guarantee; the
  service checks first so a race produces a domain error, not
  `RecordNotUnique`.

### D11 — Reasons

The model accepts the full enum. The service adds a self-service
whitelist:

- Self-service: `guest_requested`, `member_no_longer_traveling`,
  `other`.
- Admin: any reason.
- `other` requires an explanation (model validation).
- `cancelled_by_kind` is derived from the actor, not supplied by the
  caller.
- `admin_cancelled`, `payment_failed`, and `double_booking` are not
  offered to self-service.

### D12 — The preview must match what was confirmed

Domain §4.7 step 3 says a booker must never be committed to a figure they
were not shown. The service enforces this at the boundary:

- `BookingCanceller` accepts `expected_refund_amount: nil` (optional).
- When supplied, it is compared with the freshly computed actual refund.
- A mismatch raises `RefundChanged` carrying the expected and actual
  amounts; the transaction writes nothing.
- The UI re-displays the new preview and asks for confirmation again.

Admin callers may omit the expected amount; the admin UI shows its own
preview.

### D13 — Reversal and refund correction are deferred

`cancellation_reversed` and `refund_corrected` are real event types and
real workflows, but they are admin recovery operations, not part of the
booker cancellation path. They need their own design:

- reversing without re-writing beds if someone else took them;
- re-collecting or voiding a real processor refund;
- correcting the original cancellation row via events rather than a
  second row.

This slice writes the original cancellation correctly and leaves those
paths untouched.

One consequence: after a reversal the original `BookingCancellation`
row remains, so a second cancellation is refused until the correction
path exists. That is acceptable because reversal itself is out of scope;
the admin must use the correction workflow, not a fresh cancellation.

---

## 5. Design

### 5.1 Service layout

```
app/services/cancellation/
  policy_resolver.rb       # rule lookup + matched_via
  refund_calculator.rb     # days, percentages, amounts, eligibility
  preview.rb               # read-only entry point for the UI
  snapshot_builder.rb      # hash → exactly the §6.3 shape
app/services/
  booking_canceller.rb     # the atomic cancellation writer
  draft_discarder.rb       # hard delete + log
  cancellation_service_error.rb
  cancellation_not_allowed.rb
  cancellation_deadline_passed.rb
  cancellation_already_exists.rb
  no_charge_to_refund.rb
  refund_override_not_permitted.rb
  refund_override_reason_required.rb
  refund_changed.rb
  draft_not_discardable.rb
  booking_not_submittable.rb
```

`Cancellation::PolicyResolver` and `Cancellation::RefundCalculator` are
read-only. `Cancellation::Preview` composes them for the controller.
`BookingCanceller` is the only writer of the cancellation record,
refund payment, and transition. `DraftDiscarder` is the only writer of
draft deletion.

### 5.2 Public API

```ruby
# Read-only preview for the cancellation page.
preview = Cancellation::Preview.new(booking, as_of: Time.zone.today).call

preview.rule                  # CancellationPolicyRule or nil
preview.matched_via           # "default" | "per_lodge" | "per_type" |
                              # "per_lodge_and_type" | "none" | "not_applicable"
preview.days_until_check_in   # Integer
preview.computed_refund_pct   # BigDecimal
preview.actual_refund_pct     # BigDecimal (defaults to computed)
preview.computed_refund_amount
preview.actual_refund_amount
preview.refund_due?           # true only when a Payment is needed
preview.timing                # :immediate | :no_payment_taken | :nothing
preview.explanation           # the rule description, verbatim, or synthetic copy
```

```ruby
# Self-service.
cancellation = BookingCanceller.new(
  booking,
  actor: :self_service,
  reason: :guest_requested,
  explanation: nil,
  expected_refund_amount: preview.actual_refund_amount
).call

# Admin.
cancellation = BookingCanceller.new(
  booking,
  actor: admin_user,
  reason: :admin_cancelled,
  explanation: nil,
  actual_refund_pct: 75,
  override_reason: "Goodwill — guest contacted us before travel",
  expected_refund_amount: preview.actual_refund_amount
).call
```

```ruby
# Draft disposal.
DraftDiscarder.new(booking, actor: :self_service).call
# => booking id, after the row is gone
```

`actor: :self_service` means “the booker through their unique link”.
`actor: admin_user` means an admin action and sets
`cancelled_by_admin_id`.

### 5.3 The cancellation pipeline

```
BookingCanceller#call
  booking.with_lock
    guard: state, deadline, actor, reason, duplicate, charge
    preview = Cancellation::Preview
    assert expected_refund_amount (if supplied)
    snapshot = Cancellation::SnapshotBuilder
    booking_cancellation = BookingCancellation.create!(...)
    payment = create_refund_payment! if preview.refund_due?
    booking_cancellation.update!(refund_payment_id: payment.id) if payment
    booking.with_audit_actor(...) do
      BookingReleaser.new(booking).cancel!   # cancelled + beds_released
      booking.record_event(:refund_processed, ...) if payment
    end
    booking.update!(pending_expires_at: nil) if booking.pending_expires_at.present?
  return booking_cancellation
```

All of this is one database transaction. A failure at any step leaves
the booking untouched: no cancellation row, no payment, no released
beds, no state change, no events.

**Why the transition is last.** The cancellation record and refund are
the facts that justify the state change. If the transition succeeded
first and a later write failed, the booking would be `cancelled` with no
record of why. The transaction makes the order internal, but the intent
is record → refund → transition/release.

The resulting audit order is `cancelled`, `beds_released`,
`refund_processed`. `refund_processed` follows the transition because
the money is a consequence of the cancellation; the payment row itself is
written before the transition.

### 5.4 `Cancellation::PolicyResolver`

**Inputs:** `booking`, `on:` (default `Time.zone.today`).

**Algorithm:**

1. `days = (booking.start_date - on).to_i`.
2. Start from `CancellationPolicyRule.active_on(on)` (active, valid from
   on or before, valid to on or after).
3. Lodge scope: `lodge_id IS NULL OR lodge_id = booking.lodge_id`.
4. Accommodation type:
   - when `booking.accommodation_type_id` is present:
     `accommodation_type_id IS NULL OR accommodation_type_id = :id`;
   - when it is nil: `accommodation_type_id IS NULL`.
5. Day range:
   `days_before_check_in_min <= days` and
   `(days_before_check_in_max IS NULL OR days_before_check_in_max > days)`.
6. Order by `by_specificity` and take the first.
7. No row → `nil`.

**`matched_via`:**

| Matched rule scope | Value |
|---|---|
| lodge and accommodation type | `"per_lodge_and_type"` |
| lodge only | `"per_lodge"` |
| accommodation type only | `"per_type"` |
| neither | `"default"` |
| no rule | `"none"` |

`active_on` uses the cancellation date, not the check-in date, per §3.15:
a rule retired last week does not apply to a cancellation today, even if
it was live when the booking was made.

**Timezone:** `Time.zone` is `Auckland` (`config/application.rb`). “Today”
is `Time.zone.today`, never `Date.today` or UTC. A booking with
`start_date == today` has `days_until_check_in == 0` and is still
cancellable; a booking whose `start_date` is yesterday is past the
deadline.

### 5.5 `Cancellation::RefundCalculator` and `Cancellation::Preview`

**Eligibility matrix:**

| Booking state | `refund_due?` | `timing` |
|---|---|---|
| `pending_payment` | false | `:no_payment_taken` |
| `pending_admin_approval` | false | `:no_payment_taken` |
| `confirmed` with succeeded charge | amount > 0 | `:immediate` |
| `confirmed` with zero amount | false | `:nothing` |
| `confirmed` with no charge | raise `NoChargeToRefund` | — |

**Computation:**

```
days                  = (booking.start_date - as_of).to_i
rule                  = PolicyResolver.new(booking, on: as_of).call
computed_pct          = rule&.refund_percentage || 0
actual_pct            = override || computed_pct
computed_amount       = round(booking.total * computed_pct / 100)
actual_amount         = round(booking.total * actual_pct / 100)
actual_amount         = 0 unless booking.confirmed?   # no payment taken
```

For a pending booking, the policy is not evaluated for money: the
snapshot uses `matched_via: "not_applicable"` and a synthetic
explanation. The rule resolver may still be called internally to report
what would have applied, but the preview must not show a dollar amount.
In practice the preview short-circuits before resolving.

**Preview copy:** the preview object carries the rule’s `description`
verbatim (never its admin-facing `name`), plus the days-until-arrival
figure. The page renders three facts:

1. the exact amount, or “no payment has been taken yet” / “nothing will
   be refunded”;
2. “immediately” for timing;
3. the rule’s `description`, quoted.

`Cancellation::Preview` is the UI entry point; it does not lock and does
not write. It refuses a non-cancellable state (`draft`, `completed`,
`abandoned`, `cancelled`) with `CancellationNotAllowed`. `BookingCanceller`
recomputes from scratch under the lock.

### 5.6 `Cancellation::SnapshotBuilder`

Produces exactly `CancellationPolicySnapshotV1::REQUIRED_KEYS` and
nothing else.

| Key | Source |
|---|---|
| `applied_rule_id` | matched rule id, or `nil` |
| `applied_rule_name` | rule `name`, or synthetic “No rule matched” / “No payment taken” |
| `applied_rule_description` | rule `description`, or synthetic copy |
| `matched_via` | resolver value, or `none` / `not_applicable` |
| `days_until_check_in` | Integer |
| `computed_refund_pct` | `computed_pct.to_f` |
| `refund_amount` | `Pricing::Amounts.format(actual_amount)` |
| `actual_refund_pct` | `actual_pct.to_f` |
| `override_reason` | supplied reason or `nil` |

Percentages are JSON numbers, following the pricing snapshot precedent
(`member_discount_pct.to_f`). Amounts are strings. The builder
round-trips its own output through
`Snapshots::CancellationPolicySnapshot.from_h(hash, version: 1)` before
anything is saved, so a missing or extra key fails in the service.

### 5.7 `BookingCanceller` — guards and writes

**Guard order:**

1. `booking.with_lock` and reload.
2. State is `pending_payment`, `pending_admin_approval`, or `confirmed`.
3. `Time.zone.today <= booking.start_date`.
4. No existing `BookingCancellation`.
5. Actor is `:self_service` or an `AdminUser`.
6. Self-service reason is in the whitelist; `other` has an explanation.
7. Override is admin-only; pending bookings cannot be overridden.
8. Confirmed booking has a succeeded `Payment` charge.
9. If `expected_refund_amount` was supplied, it equals the fresh actual
   amount.

**Writes:**

- `BookingCancellation` with `reason`, `explanation`,
  `cancelled_by_kind`, `cancelled_by_admin_id`, `policy_snapshot`,
  `policy_snapshot_version: 1`, `actual_refund_pct`,
  `actual_refund_amount`, `cancelled_at: Time.current`.
- `Payment` (`kind: refund`, `status: succeeded`, `processor: stub`,
  negative amount) when `refund_due?`.
- `cancellation.refund_payment_id`.
- `BookingReleaser#cancel!` inside `with_audit_actor`.
- `refund_processed` event with the amount, percentage, and payment id.
- `pending_expires_at: nil`.

**Idempotence:** a second call sees the existing cancellation and raises
`CancellationAlreadyExists`; the unique index is the backstop. A
cancelled booking cannot be cancelled again, and reversal is out of
scope.

### 5.8 `DraftDiscarder`

**Inputs:** `booking`, `actor`.

**Guard (inside the locks):**

- `booking.draft?`
- no `booking_events`
- no `pricing_snapshot`
- no `bed_assignments`
- no `line_items`
- no `payments`
- no `booking_cancellation`

If any is present, raise `DraftNotDiscardable` with a message naming the
first offending relation. These checks stop a bug from silently deleting
money, occupancy, or audit evidence.

**Operation:**

```
Booking.with_advisory_lock!("lodge:#{booking.lodge_id}", transaction: true) do
  booking.with_lock do
    guard!
    id = booking.id
    booking.destroy!
  end
end
Rails.logger.info("draft_discarded booking_id=#{id} lodge_id=#{lodge_id} actor=#{actor_kind}#{admin_part}")
```

The log line is written **after** the transaction commits, so a rollback
cannot produce a false “discarded” line. It carries the booking id, lodge
id, actor, and (for an admin) the admin id. It deliberately does not
carry contact name, email, phone, notes, dates, party size, token, or any
other PII.

`destroy!` cascades the draft’s `BookingBedRequest` rows and any other
child rows. A pre-existing draft with events is refused rather than
force-deleted; there is no production draft data yet, so no cleanup
migration is needed.

### 5.9 Model and service changes

| File | Change |
|---|---|
| `app/models/booking.rb` | remove `draft` from `cancel`; add `with_audit_actor`; `record_attribute_change_event` returns for draft; exclude `pending_expires_at` from the diff; record `link_resent` only for non-draft |
| `app/models/snapshots/cancellation_policy_snapshot_v1.rb` | add `none` and `not_applicable` to `MATCHED_VIA` |
| `app/services/booking_pricer.rb` | write the `status_changed` event explicitly after `update!`, using the existing diff exclusions |
| `app/services/booking_submitter.rb` | reload and re-check `draft?` after taking the lodge lock; raise `BookingNotSubmittable` |
| `app/services/booking_releaser.rb` | comment: `cancel!` is only called by `BookingCanceller` in production; `abandon!` / `decline!` unchanged |
| `test/test_helper.rb` | `build_cancellation_rule`, `build_charge`, `build_cancellable_booking`, `build_cancelled_booking` helpers |
| — | no migration |

### 5.10 Error classes

All inherit `BookingServiceError`, with `CancellationServiceError` as the
group base.

| Error | Cause |
|---|---|
| `CancellationNotAllowed` | state is draft/completed/abandoned/cancelled |
| `CancellationDeadlinePassed` | today is after `start_date` |
| `CancellationAlreadyExists` | the booking already has a cancellation row |
| `NoChargeToRefund` | a confirmed booking has no succeeded charge |
| `RefundOverrideNotPermitted` | self-service supplied an override, or a pending booking was overridden |
| `RefundOverrideReasonRequired` | override differs but no reason |
| `RefundChanged` | `expected_refund_amount` no longer matches |
| `DraftNotDiscardable` | a draft has events, price, beds, payments, lines, or a cancellation |
| `BookingNotSubmittable` | submitter found the booking gone or no longer draft |

Messages are human-readable and safe to show to a booker.

### 5.11 Documentation changes

Implementation must update the source documents, not only the code:

- `01-domain-model.md`
  - §3.11: a `BookingCancellation` exists for a cancellation; a declined
    approval is the documented exception.
  - §3.15: no-rule snapshot and `matched_via` values.
  - §4.1 / §4.2 diagrams: remove `draft → cancelled`.
  - §4.3: cancellations from `pending_payment`,
    `pending_admin_approval`, and `confirmed` only.
  - §4.7: add draft discard, the deadline, the decline distinction, and
    the no-payment snapshot.
  - §6.3: the `none` / `not_applicable` vocabulary.
  - §9: audit starts at `requested`; draft edits and discards are
    log-only.
- `03-stack.md` §4.6: the state-machine snippet no longer cancels a
  draft.
- `05-service-layer-plan.md`: the “next slice” pointer moves to this
  document.
- `06-pricing-services-plan.md` D7 / §5.11: pricing now writes its audit
  event explicitly instead of relying on the draft `after_update`
  callback.
- `STATUS.md`: new status, test counts, and known limitations.
- `TODO.md`: mark cancellation done; move admin UI to next.
- `README.md` “Current state”: cancellation services are built; draft
  discard exists.

---

## 6. Test plan

New files under `test/services/cancellation/`, plus extensions.

### `test/services/cancellation/policy_resolver_test.rb` (~18)

1. exactly 14 days → full refund (`min` inclusive)
2. 13 days → half refund (`max` exclusive)
3. exactly 7 days → half refund
4. 6 days → no refund
5. 0 days (check-in day) → no refund, still cancellable
6. 15+ days → full refund
7. no matching rule → `nil`
8. inactive rule ignored
9. not-yet-valid rule ignored
10. expired rule ignored
11. lodge-scoped rule beats global
12. lodge+type beats lodge-only
13. type-only rule applies to a booking of that type
14. a type rule does not apply to a booking with no type
15. a rule for another lodge does not apply
16. `priority` breaks a tie within the same specificity and minimum
17. `matched_via` is correct for all five outcomes
18. “today” is Pacific/Auckland, not UTC

### `test/services/cancellation/refund_calculator_test.rb` (~18)

1. confirmed + 100% rule → full total
2. confirmed + 50% rule → half, rounded half-up
3. confirmed + 0% rule → 0, `timing: :nothing`
4. confirmed + no rule → 0, `matched_via: none`
5. admin override changes the actual amount but not the computed amount
6. override amount rounds half-up to cents
7. pending_payment → 0 refund, `no_payment_taken`
8. pending_admin_approval → 0 refund, `no_payment_taken`
9. confirmed with no succeeded charge → `NoChargeToRefund`
10. a failed charge does not count as a charge
11. a succeeded charge does count
12. refund amount never exceeds `Booking.total` for a 100% rule
13. percentage is a BigDecimal, not a float
14. currency is taken from the booking
15. `refund_due?` false for zero
16. `refund_due?` true for a positive amount
17. synthetic explanation for no rule
18. synthetic explanation for no payment

### `test/services/cancellation/snapshot_builder_test.rb` (~10)

1. exact §6.3 keys, no extras
2. matched rule fields are copied verbatim
3. no-rule payload uses `none` and synthetic copy
4. no-payment payload uses `not_applicable` and synthetic copy
5. amounts are 2-dp strings
6. percentages are JSON numbers
7. `days_until_check_in` is an integer
8. override reason is preserved
9. `nil` rule id is allowed
10. every payload round-trips through `CancellationPolicySnapshot.from_h`

### `test/services/booking_canceller_test.rb` (~28)

1. cancels a `pending_payment` booking
2. cancels a `pending_admin_approval` booking
3. cancels a `confirmed` booking
4. writes exactly one `BookingCancellation`
5. writes the snapshot and version 1
6. pending cancellation records 0 refund and no `Payment`
7. pending cancellation uses `not_applicable`
8. confirmed cancellation writes a negative refund `Payment`
9. refund amount and `actual_refund_amount` agree
10. `refund_payment_id` points at the refund row
11. no `Payment` for a zero refund
12. confirmed with no charge raises `NoChargeToRefund`
13. a failed charge is not refundable
14. releases every bed assignment
15. records `cancelled`
16. records `beds_released`
17. records `refund_processed` when a payment is made
18. does not record `refund_processed` for a zero refund
19. admin actor is recorded on every event
20. self-service guest actor is recorded
21. self-service member actor is recorded
22. admin cancellation sets `cancelled_by_admin_id`
23. self-service cancellation leaves it nil
24. `other` without an explanation raises
25. self-service override raises
26. override without a reason raises
27. stale `expected_refund_amount` raises `RefundChanged` and writes nothing
28. a second cancellation raises `CancellationAlreadyExists` and writes nothing

Add a small concurrency test: two threads cancel the same booking; one
wins, the other gets `CancellationAlreadyExists`, never
`RecordNotUnique`.

### `test/services/draft_discarder_test.rb` (~12)

1. deletes a clean draft
2. deletes its bed-request rows
3. writes no `BookingEvent`, `BookingCancellation`, or `Payment`
4. logs one `draft_discarded` line with the booking id
5. the log line contains no PII
6. refuses a non-draft booking
7. refuses a draft with a `BookingEvent`
8. refuses a priced draft
9. refuses a draft with bed assignments
10. refuses a draft with a payment
11. refuses a draft with a cancellation
12. discard vs submit: one wins; the submitter raises
    `BookingNotSubmittable`, not a raw foreign-key error

### `test/models/booking_test.rb` (extend / change, ~10)

- **Change** “cancel is permitted from every cancellable state”:
  `draft` is no longer cancellable; `pending_payment`,
  `pending_admin_approval`, and `confirmed` are.
- **Change** the attribute-change event tests (dates, party size,
  contact, bed count, target, price basis) to operate on a **submitted**
  booking, since draft edits are no longer audited.
- **Change** the token-rotation `link_resent` test to a submitted
  booking; add “rotation on a draft records no event”.
- **Change** the snapshot-columns-excluded test: a draft update no longer
  produces an event; move the assertion to the pricing event or drop it
  in favour of the existing `BookingPricer` test.
- Add “a draft update appends no event”.
- Add “a draft can be destroyed when it has no events”.
- Add actor attribution tests for `with_audit_actor`.

### `test/services/booking_pricer_test.rb` (extend, ~4)

- the pricing event is still written once, with `base_price`,
  `discount_amount`, `total`
- the event does not contain snapshot blobs
- a pricing update on a draft does not produce a second event
- a pricing failure rolls back the event with the rest of the submit

### `test/services/booking_submitter_test.rb` (extend, ~3)

- a successful submit still records `requested` after the pricing event
- the submitter refuses a booking that is no longer `draft` after the
  lodge lock (`BookingNotSubmittable`)
- no extra event is written by the `pending_expires_at` update

Actual total: **90 new tests**. The full suite is 384 runs / 1021
assertions.

---

## 7. Seeds and demo data

No seed changes are required.

- The three global cancellation rules are already seeded and the test
  suite runs the same seeder (`ReferenceDataSeeder`).
- The demo lodge has no lodge-specific rule, so the global rules apply.
- Tests build lodge/type-specific rules and confirmed bookings with a
  succeeded charge as needed.

Do not add a demo cancellation or a demo refund: both carry dates and
money that would go stale, and a cancelled demo booking would pollute the
admin list.

---

## 8. Verification

| Check | Expected |
|---|---|
| `bin/rails test test/services/cancellation` | green |
| `bin/rails test test/services` | green |
| `bin/rails test` (full) | green, ~380–400 runs, stable across three consecutive runs |
| `bin/rubocop` | clean |
| `bundle exec brakeman --quiet --no-pager --exit-on-warn --exit-on-error` | clean (0 warnings; the `bin/brakeman` wrapper's `--ensure-latest` check is separately red because the installed 8.1.0 is behind 8.1.1) |
| `bin/rails zeitwerk:check` | clean |
| `bin/rails db:prepare` + `db:schema:dump` | unchanged schema (no migration) |
| `bin/rails db:seed` twice | idempotent, counts unchanged |
| `bin/bundler-audit` | unchanged; still only the 9 pre-existing advisories |

A `bin/rails runner` smoke test against the demo lodge: submit a
two-night booking, add a succeeded stub charge, advance the date to 9
days before check-in, preview the cancellation (expect 50%), cancel, and
print the cancellation snapshot, the refund payment, and the released
assignment count.

---

## 9. Implementation order

1. **Audit boundary (separate commit).**
   - remove `draft` from `cancel`
   - suppress draft attribute events and draft `link_resent`
   - exclude `pending_expires_at`
   - give `BookingPricer` its explicit event
   - update the affected model and pricer tests
   - full suite green before moving on
2. **`Cancellation::PolicyResolver`** + tests.
3. **`Cancellation::RefundCalculator` / `Cancellation::Preview`** + tests.
4. **`Cancellation::SnapshotBuilder`** + the `MATCHED_VIA` vocabulary +
   tests.
5. **`BookingCanceller`** + error classes + tests.
6. **`DraftDiscarder`** + logging + tests.
7. **`BookingSubmitter` re-check** + discard/submit race test.
8. **Docs and status** — domain, stack, STATUS, TODO, README, and the
   pointer in `05`/`06`.
9. **Full verification** — suite ×3, RuboCop, Brakeman, Zeitwerk,
   schema, seeds.

Each step is a coherent commit; the suite stays green between them.
Step 1 must land before step 5, because the canceller assumes the
audit/draft invariants.

---

## 10. Risks and mitigations

| Risk | Mitigation |
|---|---|
| Suppressing draft audit erases the pricing totals | `BookingPricer` writes its own `status_changed` event; test asserts the three totals and no snapshot blobs. |
| A production draft keeps an event | The pricing event is only written on the submit path; a rollback removes it. Direct `BookingPricer` use in tests can leave a priced draft, which `DraftDiscarder` refuses. Add a rollback test. |
| A draft with existing events cannot be deleted | `DraftDiscarder` refuses and reports the offending relation. No production drafts exist yet. |
| A draft is discarded while a submit is in flight | Both take the lodge lock; the submitter re-checks `draft?` and raises `BookingNotSubmittable`. |
| A cancellation races another cancellation | `booking.with_lock`; the second sees the cancellation row and raises `CancellationAlreadyExists`. The unique index is the backstop. |
| Refund sign confusion | Positive `actual_refund_amount` / snapshot `refund_amount`; negative `Payment.amount`; tests pin both. |
| A zero refund creates a meaningless payment | No `Payment` when the rounded amount is zero. |
| A confirmed booking has no charge | `NoChargeToRefund` rather than a silent 0% record. |
| Admin actions are attributed to the guest | `with_audit_actor` wraps the whole sequence; tests assert the actor on `cancelled`, `beds_released`, and `refund_processed`. |
| The booker confirms a stale preview | `expected_refund_amount` mismatch raises `RefundChanged` and writes nothing. |
| `decline` is mistaken for a cancellation | Documented as an approval outcome; it creates no cancellation record and does not use `BookingCanceller`. |
| The snapshot vocabulary is wrong | The new values are documentation/test-only, no snapshots exist yet, and every payload round-trips through the reader. |
| Timezone off-by-one | `Time.zone.today` only; tests travel to Auckland dates and cover 0/7/14-day boundaries. |

---

## 11. Definition of done

- [x] `draft` removed from `Booking#cancel`; the model test is inverted
- [x] Draft edits, token rotation, and discard write no audit rows
- [x] `BookingPricer` writes its audit event explicitly; pricing totals
      survive the draft-audit change
- [x] `BookingSubmitter` re-checks `draft?` under the lodge lock
- [x] `Cancellation::PolicyResolver` with specificity, validity, scope,
      and `matched_via`
- [x] `Cancellation::RefundCalculator` / `Preview` with the eligibility
      matrix and Pacific/Auckland day count
- [x] `Cancellation::SnapshotBuilder` validates every §6.3 payload
- [x] `BookingCanceller` writes the cancellation, refund, release, and
      transition atomically
- [x] Admin override and stale-preview guards
- [x] `refund_processed` audit event when money moves
- [x] Actor attribution for admin and self-service
- [x] `DraftDiscarder` hard-deletes a clean draft and logs one PII-free
      line
- [x] 90 new tests, full suite green three times
- [x] RuboCop, Brakeman, Zeitwerk clean; schema unchanged
- [x] Domain, stack, STATUS, TODO, README, and the `05`/`06` pointers
      updated

---

## 12. Related documents

- `01-domain-model.md` — §3.11 `BookingCancellation`, §3.15 rules,
  §3.17 `Payment`, §4.1–§4.4 state machine and hold, §4.7 cancellation
  lifecycle, §6.3 snapshot, §9 audit trail.
- `03-stack.md` — §4.4 rules engine, §4.5 snapshots, §4.6 state machine.
- `04-implementation-plan.md` — snapshot value objects.
- `05-service-layer-plan.md` — allocation slice and the cancellation
  candidate.
- `06-pricing-services-plan.md` — D7 pricing audit, §5.11 pricer.
- `cancellation-engine-logic.html` — flowchart of the preview, commit path,
  guards, refund branches, draft discard, and refusal map.
- `STATUS.md` — current status and known limitations.
- `TODO.md` — item 8 and the deferred reversal/admin work.
