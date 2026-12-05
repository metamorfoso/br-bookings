# Durable inbox for provider webhook events
# (architecture/12-payment-confirmation-states.md §7.3).
#
# The insert and the job enqueue are not atomic. A row with a null
# `processed_at` and no queued job is picked up by `ReconcileCheckoutsJob`,
# so the inbox is the durable record and the queue is an optimization.
class StripeEvent < ApplicationRecord
  # `type` is the event type, not an STI discriminator.
  self.inheritance_column = :_type_disabled

  validates :event_id, presence: true
  validates :type, presence: true

  scope :unprocessed, -> { where(processed_at: nil) }

  def processed?
    processed_at.present?
  end

  def mark_processed!
    update!(processed_at: Time.current) unless processed?
  end
end
