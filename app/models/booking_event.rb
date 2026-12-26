# Append-only audit record (domain §3.13). **Never updated, never deleted.**
#
# The `diff_snapshot` must not contain PII (domain §10.2). Excluded fields
# are recorded as a one-way fingerprint so a change can be *proven* without
# retaining the value.
class BookingEvent < ApplicationRecord
  enum :event_type, {
    requested: 0,
    payment_succeeded: 1,
    payment_failed: 2,
    admin_approved: 3,
    admin_declined: 4,
    confirmed: 5,
    cancelled: 6,
    refund_processed: 7,
    cancellation_reversed: 8,
    refund_corrected: 9,
    link_resent: 10,
    contact_details_changed: 11,
    dates_changed: 12,
    # 13 is retired. Values above are not renumbered, so stored rows keep
    # their meaning.
    target_changed: 14,
    price_basis_changed: 15,
    notes_updated: 16,
    status_changed: 17,
    flat_rate_override_applied: 18,
    beds_released: 19,
    admin_login: 20,
    system_cleanup: 21,
    rooms_released: 22
  }, prefix: true

  enum :actor_kind, {
    admin: 0,
    member: 1,
    guest: 2,
    system: 3
  }, prefix: true

  # The literal actor identifier for member-initiated events (domain §1, §9).
  SHARED_MEMBER_CREDENTIAL = "shared_member_credential".freeze

  belongs_to :booking

  validates :created_at, presence: true

  scope :ordered, -> { order(:created_at, :id) }
  scope :of_type, ->(event_type) { where(event_type: event_type) }

  # Append-only: a persisted event cannot be updated.
  def readonly?
    persisted?
  end

  def destroy
    raise ActiveRecord::ReadOnlyRecord, "booking_events is append-only"
  end

  def destroy!
    destroy
  end

  class << self
    # Builds the diff for a set of changed attributes, applying the PII rule
    # from domain §10.2.
    #
    # Included fields carry their old and new values. Excluded fields carry
    # only the fact of the change and a one-way fingerprint:
    #
    #   { "contact_email" => { "changed" => true, "fingerprint" => "sha256:…" } }
    #
    # @param changes [Hash] the ActiveRecord changes hash
    # @return [Hash] a diff suitable for `diff_snapshot`
    def build_diff(changes)
      changes.each_with_object({}) do |(attribute, (old_value, new_value)), diff|
        if PII_EXCLUDED_FIELDS.include?(attribute.to_s)
          diff[attribute.to_s] = {
            "changed" => old_value != new_value,
            # Fingerprint the value that now exists. When the field was
            # cleared, fall back to the old value, so a change is still
            # provable without retaining either value.
            "fingerprint" => fingerprint(new_value.nil? ? old_value : new_value)
          }.compact
        else
          diff[attribute.to_s] = {
            "old" => normalise_value(old_value),
            "new" => normalise_value(new_value)
          }
        end
      end
    end

    # A one-way fingerprint of a value. Proves a value changed without
    # retaining the value itself.
    def fingerprint(value)
      return nil if value.nil?

      "sha256:#{Digest::SHA256.hexdigest(value.to_s)}"
    end

    private

    def normalise_value(value)
      case value
      when BigDecimal then value.to_s("F")
      when Time, DateTime then value.iso8601
      when Date then value.iso8601
      when Symbol then value.to_s
      else value
      end
    end
  end

  # Fields whose *values* must never enter the audit trail (domain §10.2).
  PII_EXCLUDED_FIELDS = %w[
    contact_name contact_email contact_phone
    special_notes confirmation_token_hash
  ].freeze
end
