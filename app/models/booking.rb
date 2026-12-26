# The central record (domain §3.9). Captures everything about a reservation.
#
# A booking records *what was requested*: which lodge, which kind of
# booking, and which beds of which kinds. Two structural decisions are
# load-bearing here:
#
# 1. `booking_kind` is the **kind of booking** — a product descriptor, not a
#    pointer to a polymorphic target. Every booking is at exactly one lodge,
#    so there is no table to discriminate; the field selects the policy
#    switch, the approval route and which request shape applies instead
#    (domain §11.19).
#
# 2. `lodge_id` and `bed_count` are **inputs**, known from the booking form
#    before any bed is assigned. The beds themselves are recorded in
#    BedAssignment rows, which are the authority on occupancy (domain
#    §3.10). `bed_count` is the total across the booking's request rows.
class Booking < ApplicationRecord
  include AASM
  include PersistingEvents

  BOOKING_KINDS = %w[bed room lodge].freeze
  PRICE_BASES = %w[bed room lodge].freeze
  CURRENCY = "NZD".freeze

  # The actor identifiers used by the audit trail (domain §1, §9).
  SHARED_MEMBER_CREDENTIAL = BookingEvent::SHARED_MEMBER_CREDENTIAL

  # How long a self-service bed hold lasts once the booking leaves draft
  # (domain §4.4, architecture/12-payment-confirmation-states.md §11).
  # Stripe Checkout sessions cannot expire sooner than 30 minutes after
  # creation, so a shorter hold would let an open session outlive it. The two
  # minute margin covers the gap between booking creation and session
  # creation.
  PENDING_HOLD_WINDOW = 32.minutes

  # How long an approved whole-lodge request has to be paid. Approval is an
  # admin action and the member may not be online when it happens, so this
  # window is deliberately longer than the self-service hold.
  APPROVED_PAYMENT_WINDOW = 24.hours

  # A bank transfer takes days, not minutes. When no online payment provider
  # is configured, the submitter uses this window instead of the 32-minute
  # card hold (architecture/13 section 5.3).
  MANUAL_PAYMENT_WINDOW = 7.days

  enum :status, {
    draft: 0,
    pending_payment: 1,
    pending_admin_approval: 2,
    confirmed: 3,
    completed: 4,
    cancelled: 5,
    abandoned: 6
  }, prefix: true

  # The basis the rate lookup keyed off (domain §3.9). Stored separately
  # from `booking_kind` because the pricing basis is what the rate lookup
  # and the overrides key off, and keeping them distinct lets a future
  # policy express "this lodge is sold as a unit but priced per bed"
  # without a schema change. It is set explicitly by the booking-creation
  # path, not derived from `booking_kind` (domain §11.19).
  enum :price_basis, {
    bed: 0,
    lodge: 1,
    room: 2
  }, prefix: true

  belongs_to :accommodation_type, optional: true
  belongs_to :lodge
  belongs_to :room, optional: true
  belongs_to :approved_by_admin, class_name: "AdminUser", optional: true
  belongs_to :flat_rate_set_by_admin, class_name: "AdminUser", optional: true

  has_many :line_items, dependent: :destroy
  # The audit trail is append-only and outlives the booking (domain §9,
  # §10.3). `restrict_with_error` makes the intent explicit rather than
  # letting the database's foreign key raise a raw constraint error.
  has_many :booking_events, dependent: :restrict_with_error
  has_one  :booking_cancellation, dependent: :destroy
  # What was asked for: which bed kinds, and how many of each (domain
  # §3.9a). The rows are written together and never changed.
  has_many :bed_requests, class_name: "BookingBedRequest", dependent: :destroy
  # Which beds claim which work-party tier (domain §3.14). Empty means no
  # credits were claimed, which prices as the non-member tier.
  has_many :credit_claims, class_name: "BookingCreditClaim", dependent: :destroy,
                           inverse_of: :booking
  has_many :bed_assignments, dependent: :destroy
  has_many :beds, through: :bed_assignments
  has_many :room_assignments, dependent: :destroy
  has_many :rooms, through: :room_assignments
  has_many :payments, dependent: :destroy
  has_many :checkout_attempts, dependent: :destroy
  # The one charge that actually confirmed the booking
  # (architecture/12-payment-confirmation-states.md §5.5). A duplicate or
  # late charge is a real row with `applied_at` nil, so this scope is what
  # callers mean when they ask for "the" charge.
  has_one :applied_charge, -> { where(kind: "charge", status: "succeeded").where.not(applied_at: nil) },
          class_name: "Payment"

  validates :contact_name, presence: true
  validates :contact_email, presence: true
  validates :contact_phone, presence: true
  # Uniqueness is enforced by the unique index and the creation retry, not a
  # pre-save uniqueness validator, which would have the same race.
  validates :reference, presence: true, format: { with: BookingReference::PATTERN }
  validates :start_date, presence: true
  validates :end_date, presence: true
  validates :booking_kind, inclusion: { in: BOOKING_KINDS }
  validates :currency, presence: true
  validate :end_date_after_start_date
  validate :credit_claims_require_membership
  validate :credit_claims_cover_bed_count
  validate :room_target_matches_booking_kind
  validate :room_belongs_to_lodge

  before_validation :normalize_contact_email
  before_validation :assign_reference, on: :create

  # Every change to a *submitted* booking must produce a corresponding
  # BookingEvent (domain §4.3, §9). The transition events below cover state
  # changes; this callback covers attribute changes (admin edits), and
  # applies the PII diff rule from domain §10.2.
  #
  # A draft is pre-booking form state, not a business record. Draft edits
  # are deliberately not audited, so a clean draft can be hard-deleted by
  # `DraftDiscarder` (the append-only trail would otherwise make it
  # undeletable).
  after_update :record_attribute_change_event

  scope :with_status, ->(status) { where(status: status) }
  scope :for_email, ->(email) { where(contact_email: email.to_s.strip.downcase) }
  scope :starting_before, ->(date) { where(start_date: ..date) }

  # ---------------------------------------------------------------------
  # State machine (domain §4, stack §4.6)
  # ---------------------------------------------------------------------

  aasm column: :status, enum: true, whiny_persistence: true do
    state :draft, initial: true
    state :pending_payment
    state :pending_admin_approval
    state :confirmed
    state :completed
    state :cancelled
    state :abandoned

    # NOTE: the bed-allocation hook that stack §4.6 shows here
    # (`resolve_target_and_allocate_beds!`) is deliberately NOT here.
    # The model does not depend on the service layer; `BookingSubmitter`
    # owns the ordering — it allocates the beds and then fires this
    # transition, in one transaction (domain §4.4, §4.5). This transition
    # moves the state graph and records the event; the assignment rows
    # are the service layer's business.
    event :submit do
      after { record_event(:requested) }
      transitions from: :draft, to: :pending_payment
    end

    event :submit_for_approval do
      after { record_event(:requested) }
      transitions from: :draft, to: :pending_admin_approval
    end

    event :approve do
      # Entering `pending_payment` starts the approved-payment window. This
      # is longer than the self-service hold because the member may not be
      # online when the admin approves.
      before { self.pending_expires_at = Time.current + APPROVED_PAYMENT_WINDOW }
      after { record_event(:admin_approved) }
      transitions from: :pending_admin_approval, to: :pending_payment
    end

    event :decline do
      after { record_event(:admin_declined) }
      transitions from: :pending_admin_approval, to: :cancelled
    end

    event :confirm do
      after { record_event(:confirmed) }
      transitions from: :pending_payment, to: :confirmed
    end

    event :fail_payment do
      after { record_event(:payment_failed) }
      transitions from: :pending_payment, to: :abandoned
    end

    # Cancelling releases the bed hold (domain §4.4). `BookingReleaser`
    # fires this transition and then deletes the `BedAssignment` rows.
    #
    # A draft is not cancellable: it is discarded, not cancelled. Cancelling
    # a draft would create a permanent `BookingCancellation` for a booking
    # that was never submitted, priced, or charged (decision D1 in
    # architecture/07-cancellation-services-plan.md).
    event :cancel do
      after { record_event(:cancelled) }
      transitions from: %i[pending_payment pending_admin_approval confirmed],
                 to: :cancelled
    end

    event :complete do
      after { record_event(:status_changed) }
      transitions from: :confirmed, to: :completed
    end

    # Abandoning the booking releases its bed hold (domain §4.4).
    # `BookingReleaser` fires this transition and then deletes the
    # `BedAssignment` rows, recording a `beds_released` event; the event
    # recorded here is the state change itself.
    event :abandon do
      # The event says which state the booking left and which it entered
      # (decision D12). AASM's from/to state are set by the transition and
      # read inside the event's after hook.
      after do
        record_event(:status_changed, diff: {
          "status" => {
            "old" => aasm.from_state.to_s,
            "new" => aasm.to_state.to_s
          }
        })
      end
      transitions from: %i[pending_payment pending_admin_approval], to: :abandoned
    end

    # Cancellation reversal: the BookingCancellation row is preserved
    # untouched; the reversal is recorded as an audit event (domain §4.7).
    event :reverse_cancellation do
      after { record_event(:cancellation_reversed) }
      transitions from: :cancelled, to: :confirmed
    end
  end

  # AASM's non-bang event methods only change the in-memory state. A booking
  # transition is a durable business fact and must persist (domain §4.3), so
  # the non-bang methods are redefined to persist. Must come after the
  # `aasm` block, which is where AASM defines the event methods.
  persist_aasm_events!

  # ---------------------------------------------------------------------
  # Derived values
  # ---------------------------------------------------------------------

  # The number of nights: end_date is exclusive (checkout day).
  def nights
    return 0 if start_date.blank? || end_date.blank?

    (end_date - start_date).to_i
  end

  # The calendar nights this booking occupies, as Date objects.
  def night_dates
    return [] if start_date.blank? || end_date.blank?

    (start_date...end_date).to_a
  end

  # ---------------------------------------------------------------------
  # Confirmation token (domain §3.9, §11.4)
  # ---------------------------------------------------------------------

  # Generates a fresh raw token, stores its SHA-256 hash, and returns the
  # raw token exactly once. The previous token stops working immediately.
  #
  # @return [String] the raw token
  def rotate_confirmation_token!
    raw = SecureRandom.urlsafe_base64(24)
    update!(
      confirmation_token_hash: self.class.token_hash(raw),
      confirmation_token_rotated_at: Time.current
    )
    # A draft is not audited (domain §9, decision D2 in
    # architecture/07-cancellation-services-plan.md); token rotation is a
    # submitted-booking operation, and a draft is discarded rather than
    # re-sent.
    record_event(:link_resent) unless draft?
    raw
  end

  # Finds the booking a raw confirmation token belongs to.
  def self.find_by_confirmation_token(raw)
    return nil if raw.blank?

    find_by(confirmation_token_hash: token_hash(raw))
  end

  def self.token_hash(raw)
    Digest::SHA256.hexdigest(raw.to_s)
  end

  # ---------------------------------------------------------------------
  # Snapshots (domain §6, stack §4.5)
  # ---------------------------------------------------------------------

  # The product descriptor for this booking's kind (BookingProduct).
  def product
    BookingProduct.for(booking_kind)
  end

  def room?
    booking_kind == "room"
  end

  def room_booking?
    room?
  end

  def pricing_snapshot!
    Snapshots::Guard.call(
      label: "pricing_snapshot",
      version: pricing_snapshot_version,
      context: { booking_id: id }
    ) do
      Snapshots::PricingSnapshot.from_h(pricing_snapshot, version: pricing_snapshot_version)
    end
  end

  def discount_snapshot!
    Snapshots::Guard.call(
      label: "discount_snapshot",
      version: discount_snapshot_version,
      context: { booking_id: id }
    ) do
      Snapshots::DiscountSnapshot.from_h(discount_snapshot, version: discount_snapshot_version)
    end
  end

  # Whether the pricing engine has written its frozen record (domain §6.2).
  # A booking is priced exactly once, at submit time; the snapshot is the
  # durable evidence that it happened.
  def priced?
    pricing_snapshot.present?
  end

  # ---------------------------------------------------------------------
  # Audit trail (domain §9, §10.2)
  # ---------------------------------------------------------------------

  # Appends an audit event. Every mutation of a submitted Booking must
  # produce one; pre-submit draft state is not audited (domain §9).
  #
  # @param event_type [String, Symbol] one of BookingEvent's event types
  # @param actor_kind [String, Symbol] one of BookingEvent's actor kinds
  # @param actor_identifier [String, nil] who acted
  # @param diff [Hash, nil] field-level changes; PII is redacted by
  #   BookingEvent.build_diff
  # @param notes [String, nil]
  # @return [BookingEvent]
  def record_event(event_type, actor_kind: actor_kind_for_audit, actor_identifier: actor_identifier_for_audit,
                   diff: nil, notes: nil)
    booking_events.create!(
      event_type: event_type,
      actor_kind: actor_kind,
      actor_identifier: actor_identifier,
      diff_snapshot: diff || {},
      notes: notes,
      created_at: Time.current
    )
  end

  # Runs the block with an explicit audit actor.
  #
  # The default actor is derived from the booking (shared member credential
  # or the booker's email). Admin actions need to override that without
  # threading actor arguments through every state-machine callback.
  #
  # @param kind [String, Symbol] "admin", "member", "guest" or "system"
  # @param identifier [String, nil] the admin id, or the default identifier
  # @return [Object] the block's return value
  def with_audit_actor(kind:, identifier: nil)
    previous_kind = @audit_actor_kind
    previous_identifier = @audit_actor_identifier
    @audit_actor_kind = kind
    @audit_actor_identifier = identifier
    yield
  ensure
    @audit_actor_kind = previous_kind
    @audit_actor_identifier = previous_identifier
  end

  # The default actor for events recorded on this booking.
  def actor_kind_for_audit
    @audit_actor_kind.presence || (is_member_booking? ? "member" : "guest")
  end

  def actor_identifier_for_audit
    @audit_actor_identifier.presence ||
      (is_member_booking? ? SHARED_MEMBER_CREDENTIAL : contact_email)
  end

  # The fields whose change is worth an event of its own (domain §5). Other
  # changed fields are folded into a single `status_changed` event so the
  # audit trail does not fill up with one event per incidental write.
  #
  # `status` is deliberately absent: every state transition has its own
  # AASM event (requested, confirmed, cancelled, ...) and records it in the
  # transition's `after` hook. Listing it here as well would double-record
  # every transition.
  AUDITED_FIELD_EVENTS = {
    "start_date" => "dates_changed",
    "end_date" => "dates_changed",
    "booking_kind" => "target_changed",
    "lodge_id" => "target_changed",
    "room_id" => "target_changed",
    "bed_count" => "target_changed",
    "price_basis" => "price_basis_changed",
    "flat_rate_override" => "flat_rate_override_applied",
    "contact_email" => "contact_details_changed",
    "contact_name" => "contact_details_changed",
    "contact_phone" => "contact_details_changed",
    "special_notes" => "notes_updated"
  }.freeze

  # Appends the audit event for an attribute change.
  #
  # The diff carries old and new values for the business fields, and only a
  # fingerprint for the PII fields (domain §10.2).
  #
  # The confirmation token fields are excluded: rotating the token has its
  # own event (`link_resent`), and the hash is a PII field whose value must
  # never reach the audit trail (domain §10.2).
  #
  # The snapshot blobs and their version columns are excluded too. They are
  # derived from the totals written in the same update, not separate
  # business facts, and copying two large JSON payloads into every pricing
  # event would bury the three amounts that matter (decision D7 in
  # architecture/06-pricing-services-plan.md).
  #
  # `pending_expires_at` is operational hold metadata, not a business fact;
  # clearing it on cancellation must not add an audit event.
  DERIVED_SNAPSHOT_FIELDS = %w[
    pricing_snapshot discount_snapshot
    pricing_snapshot_version discount_snapshot_version
  ].freeze

  UNAUDITED_OPERATIONAL_FIELDS = %w[pending_expires_at].freeze

  def record_attribute_change_event
    # Drafts are pre-booking form state, not business records (domain §9,
    # decision D2 in architecture/07-cancellation-services-plan.md). The
    # pricing writer records its own event inside the submit transaction.
    return if draft?

    changes = saved_changes.except("updated_at", "status",
                                   "confirmation_token_hash", "confirmation_token_rotated_at",
                                   *DERIVED_SNAPSHOT_FIELDS, *UNAUDITED_OPERATIONAL_FIELDS)
    return if changes.empty?

    event_type = AUDITED_FIELD_EVENTS
                .filter_map { |field, event| event if changes.key?(field) }
                .first || "status_changed"

    record_event(
      event_type,
      diff: BookingEvent.build_diff(changes)
    )
  end

  private

  def normalize_contact_email
    self.contact_email = contact_email.to_s.strip.downcase.presence
  end

  def assign_reference
    return if reference.present?

    self.reference = unique_reference
  end

  def unique_reference
    loop do
      candidate = BookingReference.generate
      return candidate unless self.class.exists?(reference: candidate)
    end
  end

  def end_date_after_start_date
    return if end_date.blank? || start_date.blank?
    return if end_date > start_date

    errors.add(:end_date, "must be after start_date")
  end

  # A claim is a member-tier fact. A guest or non-member booking must not
  # carry one, or it could enter the member-zero pricing path.
  def credit_claims_require_membership
    return if credit_claims.empty?
    return if is_member_booking?

    errors.add(:credit_claims, "can only belong to a member booking")
  end

  # Claims describe a split of the beds the booking requests, so together
  # they must cover exactly that many. A lodge booking has no per-bed
  # request, so its single claim is a share of one price and is not counted
  # against `bed_count`.
  def credit_claims_cover_bed_count
    return if credit_claims.empty?

    if booking_kind == "bed"
      claimed = credit_claims.sum { |claim| claim.bed_count.to_i }
      return if claimed == bed_count.to_i

      errors.add(:credit_claims, "must cover every bed in the booking")
    elsif booking_kind == "room"
      if credit_claims.size != 1 || credit_claims.first.bed_count.to_i != 1
        errors.add(:credit_claims, "must be one claim covering the room")
      end
    end
  end

  def room_target_matches_booking_kind
    if booking_kind == "room"
      errors.add(:room, "is required for a room booking") if room_id.blank?
    elsif room_id.present?
      errors.add(:room_id, "must be blank for a #{booking_kind} booking")
    end
  end

  def room_belongs_to_lodge
    return if room.blank? || lodge.blank?
    return if room.lodge_id == lodge_id

    errors.add(:room, "must belong to the lodge")
  end
end
