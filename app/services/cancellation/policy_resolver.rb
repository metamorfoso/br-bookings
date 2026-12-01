module Cancellation
  # Resolves the cancellation policy rule for a booking (domain §3.15).
  #
  # The lookup is date-based on the cancellation date, not the check-in
  # date: a rule retired last week no longer applies to a cancellation
  # today, even if it was live when the booking was made.
  class PolicyResolver
    attr_reader :booking, :on

    # @param booking [Booking]
    # @param on [Date] the cancellation date, in the app time zone
    def initialize(booking, on: Time.zone.today)
      @booking = booking
      @on = on.to_date
    end

    # @return [CancellationPolicyRule, nil] the most specific applicable
    #   rule, or nil when no rule matches
    def call
      candidates.by_specificity.first
    end

    # Days from the cancellation date to check-in. The cancellation date
    # itself is day 0; a stay that starts today is still cancellable.
    #
    # @return [Integer]
    def days_until_check_in
      (booking.start_date - on).to_i
    end

    # How the rule was matched (domain §3.15, §6.3).
    #
    # @param rule [CancellationPolicyRule, nil]
    # @return [String]
    def matched_via(rule)
      return "none" if rule.nil?
      return "per_lodge_and_type" if rule.lodge_id.present? && rule.accommodation_type_id.present?
      return "per_lodge" if rule.lodge_id.present?
      return "per_type" if rule.accommodation_type_id.present?

      "default"
    end

    private

    def candidates
      scope = CancellationPolicyRule
              .active_on(on)
              .where("lodge_id IS NULL OR lodge_id = ?", booking.lodge_id)
              .where("days_before_check_in_min <= ?", days_until_check_in)
              .where("days_before_check_in_max IS NULL OR days_before_check_in_max > ?",
                     days_until_check_in)

      if booking.accommodation_type_id.present?
        scope.where("accommodation_type_id IS NULL OR accommodation_type_id = ?",
                    booking.accommodation_type_id)
      else
        # A booking with no accommodation type can only match a rule that
        # is not type-scoped. `= NULL` never matches in SQL, so make that
        # explicit rather than relying on the expression's nil semantics.
        scope.where(accommodation_type_id: nil)
      end
    end
  end
end
