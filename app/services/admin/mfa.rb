module Admin
  # The second factor for admin sign-in (architecture/13 section 6).
  #
  # The feature ships off. `ADMIN_MFA_ENABLED=true` makes the password step
  # require a TOTP code. Enrollment is reachable while the flag is off, so
  # every admin can scan the QR code before the switch is flipped.
  module Mfa
    OTP_ISSUER = "Br Bookings"
    OTP_INTERVAL = 30
    # Accept one interval either side for clock drift.
    OTP_DRIFT = 30
    # How long the password step stays valid while the code is entered.
    PENDING_TTL = 5.minutes
    RECOVERY_CODE_COUNT = 10

    module_function

    def enabled?
      Rails.configuration.x.admin_mfa_enabled
    end

    # The OTP secret is a bearer credential, so it is encrypted at rest with a
    # key derived from secret_key_base. Rotating that base means re-enrollment.
    def encrypt_secret(secret)
      secret_box.encrypt_and_sign(secret)
    end

    def decrypt_secret(ciphertext)
      return if ciphertext.blank?

      secret_box.decrypt_and_verify(ciphertext)
    rescue ActiveSupport::MessageEncryptor::InvalidMessage
      nil
    end

    def recovery_code_digest(secret, code)
      OpenSSL::HMAC.hexdigest("SHA256", secret.to_s, normalize_code(code))
    end

    def normalize_code(code)
      code.to_s.strip.delete(" -").downcase
    end

    def secret_box
      @secret_box ||= ActiveSupport::MessageEncryptor.new(
        Rails.application.key_generator.generate_key("admin mfa otp secret", 32),
        cipher: "aes-256-gcm"
      )
    end
  end
end
