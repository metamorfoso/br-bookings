module Pricing
  # Turns the frozen pricing snapshot into `LineItem` attributes (domain
  # §3.12, decision D5).
  #
  # One line per night, so `sum(amount)` equals `Booking.total` exactly and
  # no booking-level discount has to be allocated across lines. The
  # description is built from the snapshot, not from live bed records, so
  # an old booking reads the same as it did on the day it was made.
  class LineItemBuilder
    # @param result [Pricing::Result]
    def initialize(result)
      @result = result
    end

    attr_reader :result

    # @return [Array<Hash>] attributes for `LineItem.create!`
    def call
      snapshot.fetch("nights").each_with_index.map do |night, index|
        base = Amounts.decimal(night["base_price"])
        member = Amounts.decimal(night["member_discount_amount"])
        override = Amounts.decimal(night["override_discount_amount"])
        final = Amounts.decimal(night["final_price"])

        {
          kind: kind,
          description: description_for(night),
          quantity: 1,
          unit_price: final,
          base_price: base,
          discount_amount: member + override,
          amount: final,
          display_order: index
        }
      end
    end

    private

    def booking = result.booking
    def snapshot = result.snapshot

    def kind
      booking.price_basis == "lodge" ? "lodge_charge" : "bed_charge"
    end

    def description_for(night)
      date = Date.iso8601(night.fetch("date"))
      "#{date.strftime('%a %-d %b')} — #{line_label}"
    end

    # A bed line names the bed count ("3 beds at Lodge X"); a lodge line
    # says "whole lodge at Lodge X" (decision D5).
    def line_label
      label = snapshot.dig("target", "label").to_s
      booking.price_basis == "lodge" ? label.sub(/\AWhole lodge/, "whole lodge") : label
    end
  end
end
