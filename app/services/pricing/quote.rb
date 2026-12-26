module Pricing
  # A read-only price for the booking form's live summary
  # (architecture/09-public-booking-flow-plan.md §7.1).
  #
  # It runs the same `Calculator` as the submit path but passes the
  # requested bed count instead of allocated beds, so a quote can price a
  # mix before anything is held. It writes nothing: no snapshot, no line
  # items, no audit event.
  #
  # The `Result` deliberately omits `snapshot` and `line_items`, so a
  # caller cannot mistake a quote for the frozen record.
  class Quote
    # One credit group's contribution to the quote, for the form summary.
    CreditClaim = Struct.new(
      :code, :display_name, :percentage, :beds, :amount,
      keyword_init: true
    )

    Result = Struct.new(
      :booking, :base_price, :member_discount_amount,
      :override_discount_amount, :discount_amount, :total,
      :nights, :credit_claims, :policy,
      keyword_init: true
    )

    # @param booking [Booking] an unsaved or draft booking carrying the
    #   requested shape (dates, kind, bed count, party, member fields)
    def initialize(booking)
      @booking = booking
    end

    attr_reader :booking

    # @raise [BookingServiceError] when the booking cannot be priced
    # @return [Result]
    def call
      bed_count = booking.product&.room? ? 1 : booking.bed_count
      result = Calculator.new(booking, bed_count: bed_count).call

      Result.new(
        booking: booking,
        base_price: result.base_price,
        member_discount_amount: result.member_discount_amount,
        override_discount_amount: result.override_discount_amount,
        discount_amount: result.discount_amount,
        total: result.total,
        nights: result.nights,
        credit_claims: credit_claims(result),
        policy: result.policy
      )
    end

    private

    def credit_claims(result)
      discounts = result.member_discounts_by_group

      result.credit_groups.each_with_index.map do |group, index|
        CreditClaim.new(
          code: group.code,
          display_name: group.display_name,
          percentage: group.percentage,
          beds: group.beds,
          amount: discounts[index]
        )
      end
    end
  end
end
