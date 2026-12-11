class AddMfaToAdminUsers < ActiveRecord::Migration[8.1]
  def change
    # The TOTP secret is stored encrypted (Admin::Mfa::SecretBox), so the
    # column name says what it holds. Null means the admin has not started
    # enrollment.
    add_column :admin_users, :otp_secret_ciphertext, :text
    # Set only when the admin has proved they can generate a code.
    add_column :admin_users, :otp_enabled_at, :datetime
    # SHA-256 HMAC digests of the unused recovery codes, keyed by the OTP
    # secret. A used code is removed from the array.
    add_column :admin_users, :otp_recovery_code_digests, :jsonb, null: false, default: []
    # The timestamp of the last accepted code, so a code cannot be replayed
    # inside its 30-second window.
    add_column :admin_users, :otp_last_used_at, :datetime
  end
end
