module Pricing
  # One night's derivation (domain §6.2). A value object: the calculator
  # builds these and `SnapshotBuilder` / `LineItemBuilder` read them. They
  # are never persisted directly.
  #
  # `price_basis` is the booking's basis, not the snapshot's
  # `base_price_basis`; `base_price_basis/0` maps the one to the other
  # (`"bed"` → `"bed_rate"`).
  Night = Struct.new(
    :date,
    :night_type,
    :beds,
    :base_price,
    :price_basis,
    :member_discount_pct,
    :member_discount_amount,
    # One discount per credit group, aligned with `Result#credit_groups`.
    :credit_discounts,
    :override_discount_amount,
    :final_price,
    :override_discounts,
    keyword_init: true
  ) do
    # The snapshot's `base_price_basis` value (domain §6.2).
    def base_price_basis
      "#{price_basis}_rate"
    end

    # Everything taken off the base price for this night.
    def discount_amount
      Amounts.decimal(member_discount_amount) + Amounts.decimal(override_discount_amount)
    end

    # The per-night snapshot entry, exactly `PricingSnapshotV1::NIGHT_KEYS`.
    def to_h
      {
        "date" => date.iso8601,
        "night_type" => night_type,
        "beds" => beds,
        "base_price" => Amounts.format(base_price),
        "base_price_basis" => base_price_basis,
        "member_discount_pct" => member_discount_pct.to_f,
        "member_discount_amount" => Amounts.format(member_discount_amount),
        "override_discount_amount" => Amounts.format(override_discount_amount),
        "final_price" => Amounts.format(final_price)
      }
    end
  end
end
