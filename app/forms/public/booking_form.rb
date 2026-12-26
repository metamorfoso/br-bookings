module Public
  # The booking form object (architecture/09-public-booking-flow-plan.md
  # §7.4). A thin adapter over `BookingCreator`, `Pricing::Quote` and
  # `BookingSubmitter`; it holds no pricing or allocation logic of its own.
  #
  # Two entry points:
  #
  # * `#review` builds an unsaved booking and returns its read-only quote.
  #   It ignores contact-field errors and writes nothing.
  # * `#submit` creates the draft, submits it with the final price guard,
  #   and discards the clean draft on any handled failure so the member
  #   stays on the form with no orphan row.
  class BookingForm
    Review = Struct.new(:booking, :quote, keyword_init: true)

    # The quote is built before contact details are needed, so those errors
    # are the only ones a live price may ignore. Every claim, date, kind, or
    # bed-count error must surface at review exactly as it would at submit.
    CONTACT_ATTRIBUTES = %i[contact_name contact_email contact_phone].freeze

    # Failures the member can fix by changing the form.
    FORM_ERRORS = [
      EmptyBedRequest, InvalidBedRequest, InvalidMemberTierCode,
      IncompleteWorkPartyClaims,
      AccommodationTypeNotOffered, NoActiveBeds, LodgeNotBookable,
      LodgeBookingTakesNoRequest, RoomRequired, RoomBookingTakesNoBedRequest,
      RoomRequiresRoomBooking
    ].freeze

    # Availability raced away between the quote and the final submit.
    AVAILABILITY_ERRORS = [ BedRequestUnfulfillable, WholeLodgeUnavailable,
                            RoomUnavailable ].freeze

    GENERIC_PRICING_MESSAGE =
      "This lodge is not taking bookings for those dates right now. Please contact the club.".freeze

    attr_reader :lodge, :params, :errors, :outcome, :booking, :quote, :message

    # @param lodge [Lodge]
    # @param member_verified [Boolean] whether the member session is active
    # @param params [Hash, ActionController::Parameters]
    def initialize(lodge:, member_verified:, params: {})
      @lodge = lodge
      @member_verified = member_verified
      @params = normalize_params(params)
      @errors = []
    end

    def member_verified?
      !!@member_verified
    end

    def quoted_total
      value = params[:quoted_total]
      value.presence
    end

    # The work-party tiers a member can claim, as [label, code] pairs.
    # `non_member` is excluded: it is what a guest, or a member who claims
    # no work-party credits, receives automatically.
    def member_tier_options
      member_tiers.map { |tier| [ "#{tier.code} — #{tier.display_name}", tier.code ] }
    end

    # Whether the member is splitting codes across beds rather than using
    # one code for the whole booking. Inferred from the request, so the
    # form stays open after a failed submit.
    def per_bunk_mode?
      per_bunk_selections.present?
    end

    # The code chosen for one bed, for re-rendering the per-bed selects.
    #
    # @param kind [String] the bed kind
    # @param index [Integer] the zero-based bed index within that kind
    # @return [String, nil]
    def per_bunk_code_for(kind, index)
      per_bunk_selections&.fetch("#{kind}-#{index}", nil)
    end

    def accommodation_type
      @accommodation_type ||= begin
        id = params[:accommodation_type_id]
        id.presence && offered_accommodation_types.find_by(id: id)
      end
    end

    def offered_accommodation_types
      offered_ids = LodgeAccommodationType
                    .where(lodge_id: lodge.id, active: true)
                    .select(:accommodation_type_id)
      lodge.accommodation_types.where(id: offered_ids, active: true)
    end

    def bed_count_for(kind)
      return nil if requests.nil?

      requests[kind.to_s]
    end

    # The per-bed form keys, in the order the form renders them: every bed
    # of the first kind, then every bed of the next. Public because the
    # form template renders one work-party select per key.
    #
    # @return [Array<String>] e.g. `["bunk-0", "bunk-1", "queen-0"]`
    def bed_slots
      return [] unless booking_kind == "bed"

      requests.flat_map do |kind, count|
        Array.new(count.to_i) { |index| "#{kind}-#{index}" }
      end
    end

    # The cancellation windows a guest can act on for the selected stay.
    # Returns an empty list while the dates are missing or invalid.
    def cancellation_terms
      return [] unless parsed_start_date && parsed_end_date
      return [] unless parsed_end_date > parsed_start_date

      Cancellation::Terms.new(
        lodge: lodge,
        accommodation_type: accommodation_type,
        start_date: parsed_start_date
      ).call
    end

    def requests
      @requests ||= normalized_requests
    end

    def selected_room
      return nil unless booking_kind == "room"

      lodge.rooms.find_by(id: params[:room_id])
    end

    # Builds the unsaved booking and its quote.
    #
    # @return [Review, nil] nil on a handled failure; `errors` is populated.
    def review
      reset!
      return nil unless validate_dates! && validate_accommodation_type!

      booking = creator.build
      @booking = booking

      unless pricing_fields_valid?(booking)
        return nil
      end

      @quote = Pricing::Quote.new(booking).call
      Review.new(booking: booking, quote: @quote)
    rescue *FORM_ERRORS => e
      @outcome = :invalid
      add_error(e.message)
      nil
    rescue PricingServiceError => e
      @outcome = :pricing_error
      @message = GENERIC_PRICING_MESSAGE
      Rails.logger.warn("pricing_quote_failed #{e.class}: #{e.message}")
      nil
    rescue ActiveRecord::RecordInvalid => e
      @booking = e.record
      @outcome = :invalid
      copy_model_errors(e.record)
      nil
    end

    # Creates and submits the booking.
    #
    # @return [BookingCreator::Result, nil] nil on a handled failure.
    def submit
      reset!
      return nil unless validate_dates! && validate_accommodation_type!

      result = creator.call
      @booking = result.booking
      BookingSubmitter.new(result.booking, expected_total: quoted_total).call

      @outcome = :success
      result
    rescue PriceChanged => e
      handle_failed_submit(:price_changed, e.message)
      refresh_quote
      nil
    rescue *AVAILABILITY_ERRORS => e
      handle_failed_submit(:unavailable, e.message)
      refresh_quote
      nil
    rescue *FORM_ERRORS => e
      handle_failed_submit(:invalid, e.message)
      refresh_quote
      nil
    rescue BookingNotSubmittable => e
      handle_failed_submit(:unavailable, "This booking could not be submitted. Please try again.")
      Rails.logger.warn("booking_not_submittable #{e.class}: #{e.message}")
      nil
    rescue PricingServiceError => e
      handle_failed_submit(:pricing_error, GENERIC_PRICING_MESSAGE)
      Rails.logger.warn("pricing_submit_failed #{e.class}: #{e.message}")
      nil
    rescue ActiveRecord::RecordInvalid => e
      @booking = e.record
      @outcome = :invalid
      copy_model_errors(e.record)
      nil
    rescue ActiveRecord::RecordNotUnique
      handle_failed_submit(:unavailable, "Those beds were just taken. Choose again.")
      refresh_quote
      nil
    end

    private

    def reset!
      @errors = []
      @outcome = nil
      @message = nil
      @booking = nil
      @quote = nil
    end

    def normalize_params(params)
      hash = params.respond_to?(:to_unsafe_h) ? params.to_unsafe_h : params.to_h
      hash.deep_symbolize_keys
    end

    # --- Request shaping ---------------------------------------------------

    def normalized_requests
      return nil unless booking_kind == "bed"

      raw = params[:bed_counts]
      pairs = raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw
      pairs = pairs.to_h if pairs.respond_to?(:to_h)
      return {} unless pairs.is_a?(Hash)

      pairs.each_with_object({}) do |(kind, count), result|
        next if count.nil? || count.to_s.strip.empty?
        next if count.to_s.strip == "0"

        result[kind.to_s] = count
      end
    end

    def booking_kind
      value = params[:booking_kind].presence
      return value if value.present?

      policy = lodge.effective_policy(parsed_start_date)
      return "bed" if policy&.allows_bed_target?
      return "room" if policy&.allows_room_target?
      return "lodge" if policy&.allows_whole_target?

      "bed"
    end

    def creator
      @creator ||= BookingCreator.new(**creator_attributes)
    end

    def creator_attributes
      {
        lodge: lodge,
        booking_kind: booking_kind,
        start_date: parsed_start_date,
        end_date: parsed_end_date,
        contact_name: params[:contact_name],
        contact_email: params[:contact_email],
        contact_phone: params[:contact_phone],
        requests: requests,
        room: selected_room,
        accommodation_type: accommodation_type,
        is_member_booking: member_verified?,
        credit_claims: credit_claims,
        special_notes: params[:special_notes]
      }
    end

    # A guest's codes are ignored entirely. A member either selects one of
    # the active work-party tier codes for the whole booking, or one per
    # bed. Equal codes aggregate into a single claim, because pricing only
    # needs a count per tier.
    #
    # @return [Array<Hash>] `[{credits:, bed_count:}]`
    def credit_claims
      @credit_claims ||= claimed_beds_by_tier.map do |credits, beds|
        { credits: credits, bed_count: beds }
      end
    end

    # @return [Hash{Integer => Integer}] claimed beds keyed by tier credits.
    #   A blank code is a real choice: those beds claim no credits and belong
    #   to the zero-credit member tier.
    def claimed_beds_by_tier
      codes = claimed_codes
      return {} if codes.empty?

      codes.each_with_object({}) do |code, counts|
        credits = code.blank? ? 0 : tier_credits_for(code)
        counts[credits] = counts.fetch(credits, 0) + 1
      end
    end

    # The codes claimed, one entry per bed, or empty when nothing was
    # claimed. A single code is expanded to one entry per requested bed.
    def claimed_codes
      return [] unless member_verified?

      if per_bunk_mode?
        slots = bed_slots
        missing = slots.reject { |slot| per_bunk_selections.key?(slot) }
        raise IncompleteWorkPartyClaims if missing.any?

        slots.map { |slot| per_bunk_selections[slot].to_s.strip }
      else
        code = params[:member_work_party_code].to_s.strip
        [ code ] * total_beds
      end
    end

    def tier_credits_for(code)
      tier = member_tiers.find { |candidate| candidate.code == code }
      raise InvalidMemberTierCode.new(code: code) if tier.nil?

      tier.min_credits
    end

    def total_beds
      return 1 unless booking_kind == "bed"

      requests.values.sum { |count| count.to_i }
    end

    def per_bunk_selections
      return nil unless booking_kind == "bed"

      raw = params[:per_bunk_codes]
      return nil if raw.blank?

      hash = raw.respond_to?(:to_unsafe_h) ? raw.to_unsafe_h : raw.to_h
      hash.stringify_keys
    end

    def member_tiers
      @member_tiers ||= MemberDiscount
                        .active_on(parsed_start_date || Time.zone.today)
                        .where.not(code: [ MemberDiscount::NON_MEMBER_CODE,
                                           MemberDiscount::MEMBER_ZERO_CODE ])
                        .order(:priority, :min_credits)
                        .to_a
    end

    # --- Validation --------------------------------------------------------

    def parsed_start_date
      @parsed_start_date ||= parse_date(params[:start_date])
    end

    def parsed_end_date
      @parsed_end_date ||= parse_date(params[:end_date])
    end

    def parse_date(value)
      return nil if value.blank?

      Date.iso8601(value.to_s)
    rescue Date::Error, TypeError
      nil
    end

    def validate_dates!
      if parsed_start_date.nil? || parsed_end_date.nil?
        add_error("Choose valid check-in and check-out dates.")
        return false
      end

      @outcome = :invalid

      if parsed_start_date < Time.zone.today
        add_error("Check-in cannot be in the past.")
      elsif parsed_end_date <= parsed_start_date
        add_error("Check-out must be after check-in.")
      elsif (parsed_end_date - parsed_start_date).to_i > 60
        add_error("Choose a stay of 60 nights or fewer.")
      end

      return true if errors.empty?

      @outcome = nil
      false
    end

    def validate_accommodation_type!
      return true if params[:accommodation_type_id].blank?
      return true if accommodation_type.present?

      @outcome = :invalid
      add_error("That accommodation type is not offered by this lodge.")
      false
    end

    def pricing_fields_valid?(booking)
      return true if booking.valid?

      relevant = booking.errors.reject { |error| CONTACT_ATTRIBUTES.include?(error.attribute) }
      return true if relevant.empty?

      @outcome = :invalid
      relevant.each { |error| add_error("#{error.attribute.to_s.humanize} #{error.message}") }
      false
    end

    # --- Failure handling --------------------------------------------------

    def handle_failed_submit(outcome, message)
      @outcome = outcome
      @message = message
      discard_draft
    end

    def discard_draft
      return unless @booking&.persisted?

      @booking.reload
      return unless @booking.draft?

      DraftDiscarder.new(@booking, actor: :self_service).call
    rescue DraftNotDiscardable => e
      Rails.logger.warn("draft_discard_failed #{e.message}")
    rescue ActiveRecord::RecordNotFound
      nil
    end

    # Re-prices the submitted values after the draft was discarded, so the
    # summary shows the new price for the member to confirm again.
    def refresh_quote
      fresh = BookingCreator.new(**creator_attributes).build
      @booking = fresh
      @quote = Pricing::Quote.new(fresh).call
    rescue BookingServiceError => e
      @quote = nil
      add_error(e.message)
    end

    def copy_model_errors(record)
      record.errors.full_messages.each { |message| add_error(message) }
    end

    def add_error(message)
      @errors << message
    end
  end
end
