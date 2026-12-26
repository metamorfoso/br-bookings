# Applies the seeded reference data. Idempotent — safe to re-run.
#
# Used by `db/seeds.rb` in every environment, and by the test suite so that
# tests exercise the same rows a fresh deployment would have.
class ReferenceDataSeeder
  # `find_or_create_by!` can race when several test workers boot at once:
  # both see the row missing and both try to insert it. The unique index
  # rejects the loser, which then finds the row the winner created.
  class << self
    def call
      new.call
    end

    # Runs the block, retrying once on a unique-constraint race.
    def find_or_create!(scope, attributes)
      scope.find_or_create_by!(attributes) do |record|
        yield record if block_given?
      end
    rescue ActiveRecord::RecordNotUnique
      scope.find_by!(attributes)
    end
  end

  def call
    seed_accommodation_types
    seed_member_discounts
    seed_cancellation_policy_rules
    seed_demo_lodge
    self
  end

  private

  # The demo lodge: a worked example of a bookable property, with a bed
  # mix, a rate card and a policy. Without it a fresh deployment has no
  # lodge to book against and the pricing and allocation paths have
  # nothing to run against.
  def seed_demo_lodge
    lodge = self.class.find_or_create!(Lodge, name: Seeds::DEMO_LODGE[:name]) do |record|
      record.description = Seeds::DEMO_LODGE[:description]
      record.street = Seeds::DEMO_LODGE[:street]
      record.city = Seeds::DEMO_LODGE[:city]
      record.postcode = Seeds::DEMO_LODGE[:postcode]
      record.region = Seeds::DEMO_LODGE[:region]
      record.country = Seeds::DEMO_LODGE[:country]
      record.active = true
    end

    seed_demo_beds(lodge)
    seed_demo_rooms(lodge)
    seed_demo_pricing_table(lodge)
    seed_demo_policy(lodge)
  end

  def seed_demo_beds(lodge)
    Seeds::DEMO_BEDS.each do |attributes|
      self.class.find_or_create!(
        Bed,
        lodge_id: lodge.id,
        kind: attributes[:kind],
        label: attributes[:label]
      ) do |bed|
        bed.capacity = attributes[:capacity]
        bed.active = true
      end
    end
  end

  def seed_demo_rooms(lodge)
    Seeds::DEMO_ROOMS.each do |attributes|
      room = self.class.find_or_create!(Room, lodge_id: lodge.id, name: attributes[:name]) do |record|
        record.active = true
        record.description = attributes[:description]
      end
      if room.description.blank? && attributes[:description].present?
        room.update!(description: attributes[:description])
      end
    end

    # Remove the single-room demo seed from the earlier seed version when it
    # was never booked, so the demo lodge shows the two family rooms.
    legacy = lodge.rooms.find_by(name: "Bunk room 1")
    legacy.destroy if legacy && !legacy.room_assignments.exists?
  end

  def seed_demo_pricing_table(lodge)
    table = self.class.find_or_create!(
      PricingTable,
      scope_kind: "lodge",
      scope_id: lodge.id,
      name: Seeds::DEMO_PRICING_TABLE[:name]
    ) do |record|
      record.cells = Seeds::DEMO_PRICING_TABLE[:cells]
      record.valid_from = Seeds::VALID_FROM
      record.valid_to = nil
      record.active = true
    end

    # Existing demo tables predate room rates; add them without touching any
    # admin-edited bed or lodge rates already stored.
    if table.cells.is_a?(Hash) && table.cells["room"].blank?
      table.update!(cells: table.cells.merge("room" => Seeds::DEMO_PRICING_TABLE[:cells]["room"]))
    end
  end

  def seed_demo_policy(lodge)
    policy = self.class.find_or_create!(Policy, target_kind: "lodge", target_id: lodge.id) do |record|
      record.allows_whole_target = Seeds::DEMO_POLICY[:allows_whole_target]
      record.allows_bed_target = Seeds::DEMO_POLICY[:allows_bed_target]
      record.allows_room_target = Seeds::DEMO_POLICY[:allows_room_target]
      record.valid_from = Seeds::VALID_FROM
      record.valid_to = nil
      record.active = true
    end

    # Make the seeded demo lodge offer rooms when re-seeding an existing
    # database; other admin choices stay untouched.
    policy.update!(allows_room_target: true) unless policy.allows_room_target?
  end

  def seed_accommodation_types
    Seeds::ACCOMMODATION_TYPES.each do |attributes|
      self.class.find_or_create!(AccommodationType, code: attributes[:code]) do |type|
        type.label = attributes[:label]
        type.description = attributes[:description]
        type.active = true
      end
    end
  end

  def seed_member_discounts
    Seeds::MEMBER_DISCOUNTS.each do |attributes|
      self.class.find_or_create!(MemberDiscount, code: attributes[:code]) do |tier|
        tier.display_name = attributes[:display_name]
        tier.description = attributes[:description]
        tier.min_credits = attributes[:min_credits]
        tier.max_credits = attributes[:max_credits]
        tier.percentage = attributes[:percentage]
        tier.priority = attributes[:priority]
        tier.valid_from = Seeds::VALID_FROM
        tier.valid_to = nil
        tier.is_default = true
        tier.active = true
      end
    end
  end

  def seed_cancellation_policy_rules
    Seeds::CANCELLATION_POLICY_RULES.each do |attributes|
      self.class.find_or_create!(
        CancellationPolicyRule,
        name: attributes[:name],
        days_before_check_in_min: attributes[:days_before_check_in_min],
        lodge_id: nil,
        accommodation_type_id: nil
      ) do |rule|
        rule.description = attributes[:description]
        rule.days_before_check_in_max = attributes[:days_before_check_in_max]
        rule.refund_percentage = attributes[:refund_percentage]
        rule.priority = attributes[:priority]
        rule.valid_from = Seeds::VALID_FROM
        rule.valid_to = nil
        rule.is_default = true
        rule.active = true
      end
    end
  end
end
