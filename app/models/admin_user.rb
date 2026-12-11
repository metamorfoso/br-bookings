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

  # --- Two-factor authentication (architecture/13 section 6) --------------
  #
  # The secret is only active once the admin has proved they can generate a
  # code, so `otp_secret` can exist while `otp_enabled_at` is nil (a setup in
  # progress).

  def mfa_enrolled?
    otp_enabled_at.present? && otp_secret.present?
  end

  def otp_secret
    Admin::Mfa.decrypt_secret(otp_secret_ciphertext)
  end

  def otp_secret=(value)
    self.otp_secret_ciphertext = value.present? ? Admin::Mfa.encrypt_secret(value) : nil
  end

  def provisioning_uri
    totp.provisioning_uri(email)
  end

  # Starts (or restarts) enrollment without activating the factor. Calling it
  # twice keeps the same secret, so refreshing the setup page does not
  # invalidate a QR code the admin already scanned.
  def start_mfa_enrollment!
    return if otp_secret.present?

    assign_attributes(
      otp_secret: ROTP::Base32.random,
      otp_enabled_at: nil,
      otp_recovery_code_digests: [],
      otp_last_used_at: nil
    )
    save!
  end

  # Activates the factor and returns the plaintext recovery codes. They are
  # shown once; only their digests are stored.
  def enable_mfa!
    raise "Start enrollment before enabling two-factor authentication." if otp_secret.blank?

    codes = Array.new(Admin::Mfa::RECOVERY_CODE_COUNT) { format_recovery_code(SecureRandom.hex(5)) }
    update!(
      otp_enabled_at: Time.current,
      otp_last_used_at: nil,
      otp_recovery_code_digests: codes.map { |code| Admin::Mfa.recovery_code_digest(otp_secret, code) }
    )
    codes
  end

  def disable_mfa!
    update!(
      otp_secret_ciphertext: nil,
      otp_enabled_at: nil,
      otp_recovery_code_digests: [],
      otp_last_used_at: nil
    )
  end

  # A non-destructive check, used while the admin proves the authenticator
  # works. Advance the replay marker only in `verify_totp`.
  def valid_totp?(code)
    totp_timestamp(code).present?
  end

  # A code is accepted once. `after` rejects the previous interval, which is
  # what stops a replayed code inside its 30-second window.
  def verify_totp(code)
    timestamp = totp_timestamp(code)
    return false unless timestamp

    update!(otp_last_used_at: Time.zone.at(timestamp))
    true
  end

  def verify_recovery_code(code)
    return false unless mfa_enrolled?

    digest = Admin::Mfa.recovery_code_digest(otp_secret, code)
    matched = false

    with_lock do
      index = otp_recovery_code_digests.index do |stored|
        ActiveSupport::SecurityUtils.secure_compare(stored, digest)
      end
      next unless index

      remaining = otp_recovery_code_digests.dup
      remaining.delete_at(index)
      update!(otp_recovery_code_digests: remaining)
      matched = true
    end

    matched
  end

  private

  def normalize_email
    self.email = email.to_s.strip.downcase.presence
  end

  def totp
    ROTP::TOTP.new(otp_secret, issuer: Admin::Mfa::OTP_ISSUER)
  end

  def totp_timestamp(code)
    return if otp_secret.blank?

    totp.verify(
      Admin::Mfa.normalize_code(code),
      drift_ahead: Admin::Mfa::OTP_DRIFT,
      drift_behind: Admin::Mfa::OTP_DRIFT,
      after: otp_last_used_at
    )
  end

  def format_recovery_code(hex)
    "#{hex[0, 5]}-#{hex[5, 5]}".upcase
  end
end
