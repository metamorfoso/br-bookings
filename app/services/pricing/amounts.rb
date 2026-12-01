module Pricing
  # Money helpers for the pricing engine.
  #
  # Every amount is a `BigDecimal`; no float ever enters the calculation
  # (decision D8 in architecture/06-pricing-services-plan.md). Snapshot
  # amounts serialise as 2-decimal strings, because a permanent record must
  # not carry float ambiguity (domain §6, stack §4.5).
  module Amounts
    module_function

    # Reads a database value (decimal, float, string) as a BigDecimal.
    #
    # @param value [Numeric, String, nil]
    # @return [BigDecimal]
    def decimal(value)
      return BigDecimal("0") if value.nil?

      BigDecimal(value.to_s)
    end

    # Rounds half-up to cents. Half-up means 99.125 → 99.13; banker's
    # rounding would give 99.12 and is not used (decision D8).
    #
    # @param value [Numeric, String]
    # @return [BigDecimal]
    def round(value)
      decimal(value).round(2, half: :up)
    end

    # The string form stored in a snapshot: exactly two decimal places.
    #
    # @param value [Numeric, String, nil]
    # @return [String]
    def format(value)
      Kernel.format("%.2f", decimal(value))
    end

    # Sums amounts without introducing a float.
    #
    # @param values [Enumerable<Numeric>]
    # @return [BigDecimal]
    def sum(values)
      values.sum(BigDecimal("0")) { |value| decimal(value) }
    end
  end
end
