# Admin/staff account (domain §3.16). Separate from the booking system:
# members and guests have no accounts at all (domain §7.0).
class AdminUser < ApplicationRecord
  # v1 has only `super_admin`; the field is reserved for future distinctions.
  enum :role, {
    super_admin: 0
  }, prefix: true

  # `has_secure_password` stores a bcrypt digest in `password_digest`,
  # matching the Rails default (domain §3.16).
  has_secure_password :password

  has_many :approved_bookings, class_name: "Booking", foreign_key: :approved_by_admin_id,
                               dependent: :nullify, inverse_of: :approved_by_admin
  has_many :pricing_overrides, foreign_key: :created_by_admin_id,
                               dependent: :nullify, inverse_of: :created_by_admin

  validates :email, presence: true, uniqueness: { case_sensitive: false }
  validates :name, presence: true
  # Admin accounts are the only accounts in the system, so the password is
  # the whole gate (architecture/13 section 6). `has_secure_password`
  # already requires a password on create; this sets the floor.
  validates :password, length: { minimum: 12 }, if: -> { new_record? || password.present? }

  before_validation :normalize_email

  private

  def normalize_email
    self.email = email.to_s.strip.downcase.presence
  end
end
