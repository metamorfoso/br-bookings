# Admin/staff account (domain §3.16). Separate from the booking system:
# members and guests have no accounts at all (domain §7.0).
class AdminUser < ApplicationRecord
  # v1 has only `super_admin`; the field is reserved for future distinctions.
  enum :role, {
    super_admin: 0
  }, prefix: true

  # `has_secure_password` derives the digest column from the attribute name
  # (`<attribute>_digest`), but the domain names the column `password_hash`
  # (domain §3.16). The alias below bridges the two, so the schema keeps the
  # domain's name and no second column is needed.
  has_secure_password :password

  has_many :approved_bookings, class_name: "Booking", foreign_key: :approved_by_admin_id,
                               dependent: :nullify, inverse_of: :approved_by_admin
  has_many :pricing_overrides, foreign_key: :created_by_admin_id,
                               dependent: :nullify, inverse_of: :created_by_admin

  validates :email, presence: true, uniqueness: { case_sensitive: false }
  validates :name, presence: true

  before_validation :normalize_email

  # The stored bcrypt hash lives in `password_hash` (domain §3.16).
  def password_digest
    password_hash
  end

  def password_digest=(value)
    self.password_hash = value
  end

  private

  def normalize_email
    self.email = email.to_s.strip.downcase.presence
  end
end
