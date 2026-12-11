# Zero-credit member tier verification plan

**Status:** plan
**Scope:** fix the member per-bed work-party bug and prove it stays fixed

## Goal

A member bed with no work party credits must be recorded as a member on a
zero-credit member tier. It must not disappear from the booking's claims, must
not be priced as a non-member, and must not turn into a silent underquote.

Non-member stays a separate concept. The two tiers may price the same today.
They must remain separately recorded so a future rule can price them
differently.

## The invariant

For a bed booking:

```text
sum(credit_claims.bed_count) == booking.bed_count
every claim has a tier, including credits == 0
non-member bookings have no claims
```

Exact claim coverage is correct once zero-credit member beds are real claims.
The bug exists because the form drops the blank selection, so the sum can never
cover the bed count.

## 1. Write the failing acceptance test first

Add a form or integration test that exercises the current failure end to end.
It must fail on the pre-fix code.

```ruby
test "a member bed with no work party credits is priced and submitted" do
  form = build_form(
    member_verified: true,
    per_bunk_codes: { "bunk-0" => "RM60", "double-0" => "" }
  )

  review = form.review
  assert_not_nil review
  assert_equal BigDecimal("255.00"), review.quote.total

  submitting = build_form(
    member_verified: true,
    per_bunk_codes: { "bunk-0" => "RM60", "double-0" => "" },
    quoted_total: "255.00"
  )

  result = submitting.submit
  assert_not_nil result
  assert_equal BigDecimal("255.00"), result.booking.total
end
```

The pre-fix code fails twice. Review returns NZ$210. Submit raises
`RecordInvalid` on claim coverage.

Run the new test against the pre-fix code and keep the output. That proves the
test targets the actual bug rather than merely passing after the change.

## 2. Add the data and model pieces

- Add a zero-credit member tier, for example code `member_zero`, range
  `[0, 1)`, percentage `0` for now. The non-overlapping ranges let
  `MemberDiscount.covering(0)` find it.
- Keep `non_member` as the sentinel for bookings where `is_member_booking?`
  is false. Its empty range `[0, 0)` is why normal `covering(0)` lookup must
  not find it.
- Relax `BookingCreditClaim` from `credits > 0` to `credits >= 0`.
- Add a validation that a non-member booking cannot carry credit claims, so
  guest and non-member bookings cannot enter the member-zero path.
- Exclude the zero-credit tier from the positive-code dropdown. The blank
  option remains the UI for "no work party credits", and maps to `credits: 0`
  internally.

Which tier rows exist matters in production. `db:prepare` does not reseed an
existing database, so add a data migration or an explicit release step for the
zero-credit member tier.

## 3. Make the form produce complete claims

For a member booking, blank must become a zero-credit claim, not an empty
result.

- In `claimed_codes`, a blank single code should expand to a zero entry for
  every requested bed, not return `[]`.
- In `claimed_beds_by_tier`, do not reject blank codes. Map a blank code to
  `credits: 0`.
- Two blank beds should aggregate into one claim with
  `credits: 0, bed_count: 2`.
- A mixed party should produce two claims, RM60 with one bed and member-zero
  with one bed.
- Guests still get no claims.

After this, exact coverage validation is correct. The calculator denominator
also becomes the real bed count, because every bed is represented.

## 4. Separate member-zero from non-member in pricing

Change `ClaimsResolver` so the two paths are explicit.

- A non-member booking, or a guest, resolves to the `non_member` tier.
- A member with no claims resolves to the zero-credit member tier, not
  `non_member`.
- A member with claims resolves each claim through the normal scoped tier
  lookup. `credits: 0` finds the member-zero tier.
- A whole-lodge member booking keeps the single-group share behaviour.

This is what makes future price divergence possible. It also means the stored
snapshot records `tier_code: "member_zero"` rather than `non_member` for a
member's blank bed.

## 5. Make quote and submit agree

The silent undercharge happened partly because review filtered out the claim
error while submit did not.

In `BookingForm#pricing_fields_valid?`, stop allowlisting pricing attributes.
Ignore only the contact fields that the live quote legitimately does not have
yet. Any claim, date, kind, or bed-count error then surfaces at review and
submit with the same severity.

Add a test that deliberately creates a partial claim set and asserts review
returns `nil` with an error, not a quote. That test protects against the
filtering behaviour returning.

## 6. Add a pricing invariant that fails loudly

After the fix, this should always hold for a bed booking:

```ruby
groups.sum(&:beds) == bed_count
```

Add a guard in `Pricing::Calculator` that raises a `PricingServiceError` when
a bed-basis booking violates it. This would have turned the original NZ$210
quote into a visible error instead of a wrong price. It also catches any future
change that drops claims again.

## 7. Prove the distinction, not just the price

Add a test that temporarily prices the zero-credit member tier differently from
`non_member`.

```ruby
MemberDiscount.find_by!(code: "member_zero").update!(percentage: 10)
```

Then assert:

- A member with a blank bed gets the 10 percent member-zero discount.
- A guest with no claims gets the `non_member` zero percent price.
- The two totals differ.
- The discount snapshot records the two different tier codes.

With both seeded at zero percent, a price-only test cannot tell whether the
code recorded the right concept. This test can.

## 8. Run the proof matrix

At minimum:

| Case | Assertion |
|---|---|
| Member, RM60 plus blank per bed | Two claims, quote NZ$255, submit succeeds at NZ$255 |
| Member, all beds blank | Zero-credit claims cover every bed |
| Member, no claims submitted directly | Resolves to `member_zero`, not `non_member` |
| Guest, no claims | Resolves to `non_member`, no claims stored |
| Member-zero priced at 10 percent | Member blank bed differs from guest price |
| Claims cover one bed of two | Model invalid, review shows an error, no quote |
| Claims cover three beds of two | Model invalid |
| Calculator with partial claims | Raises the invariant error |
| Snapshot | Two claim rows with the correct tier codes and amounts |
| Downstream | Line items, charge amount, and cancellation refund use the same total |

## 9. Run the gates

```bash
bin/rails test
bin/rubocop
bin/rails zeitwerk:check
```

## 10. Mutation-check the tests

To prove the tests guard the fix, temporarily break each piece and confirm the
matching test fails.

- Remove blank normalization. The mixed per-bed acceptance test fails.
- Resolve member zero to `non_member`. The tier-distinction test fails.
- Change the calculator denominator back to positive-credit beds only. The
  total test or invariant fails.
- Reintroduce the review attribute filter. The masking test fails.

That gives confidence the bug is closed, and that the same failure cannot
return silently.

## Rollout

Existing confirmed bookings are already priced and snapshotted, so they need no
backfill. Existing drafts with partial claims are disposable and can be
discarded. Add the zero-credit member tier to existing databases through a data
migration or an explicit release step, then run the gates above.
