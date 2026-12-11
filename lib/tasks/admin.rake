namespace :admin do
  # Shared writer for both task forms. Keeping the rules here means the
  # bracket task and the env task cannot drift.
  upsert_admin = lambda do |email:, name:, password:|
    email = email.to_s.strip.downcase
    name = name.to_s.strip
    password = password.to_s

    abort "Provide an email and a name." if email.blank? || name.blank?
    abort "ADMIN_PASSWORD must be at least 12 characters." if password.length < 12

    admin = AdminUser.find_or_initialize_by(email: email)
    admin.name = name
    admin.password = password
    admin.password_confirmation = password
    admin.role = :super_admin
    admin.active = true
    admin.save!

    puts "Admin #{admin.email} is ready."
  end

  desc "Create or update an admin from ADMIN_EMAIL, ADMIN_NAME, and ADMIN_PASSWORD"
  task bootstrap: :environment do
    upsert_admin.call(
      email: ENV["ADMIN_EMAIL"],
      name: ENV["ADMIN_NAME"],
      password: ENV["ADMIN_PASSWORD"]
    )
  end

  desc "Create or update an admin. Usage: ADMIN_PASSWORD=... bin/rails 'admin:create[email,name]'"
  task :create, %i[email name] => :environment do |_task, args|
    upsert_admin.call(
      email: args[:email],
      name: args[:name],
      password: ENV["ADMIN_PASSWORD"]
    )
  end

  desc "Set an admin password from ADMIN_EMAIL and ADMIN_PASSWORD, or pass the email as an argument"
  task :set_password, %i[email] => :environment do |_task, args|
    email = (args[:email].presence || ENV["ADMIN_EMAIL"]).to_s.strip.downcase
    password = ENV["ADMIN_PASSWORD"].to_s

    abort "Provide ADMIN_EMAIL or pass the email as an argument." if email.blank?
    abort "ADMIN_PASSWORD must be at least 12 characters." if password.length < 12

    admin = AdminUser.find_by!(email: email)
    admin.password = password
    admin.password_confirmation = password
    admin.save!

    puts "Password updated for #{admin.email}."
  end

  desc "Show which admins have enrolled in two-factor authentication"
  task mfa_status: :environment do
    required = Admin::Mfa.enabled? ? "required" : "not required"
    puts "Two-factor authentication is #{required} (ADMIN_MFA_ENABLED)."
    puts

    AdminUser.order(:email).each do |admin|
      state = admin.mfa_enrolled? ? "enrolled" : "not enrolled"
      state += " (#{admin.otp_recovery_code_digests.size} recovery codes left)" if admin.mfa_enrolled?
      puts format("%-40s %-8s %s", admin.email, admin.active? ? "active" : "inactive", state)
    end
  end

  desc "Clear an admin's two-factor enrollment from ADMIN_EMAIL or an argument"
  task :reset_mfa, %i[email] => :environment do |_task, args|
    email = (args[:email].presence || ENV["ADMIN_EMAIL"]).to_s.strip.downcase
    abort "Provide ADMIN_EMAIL or pass the email as an argument." if email.blank?

    admin = AdminUser.find_by!(email: email)
    admin.disable_mfa!

    puts "Two-factor authentication cleared for #{admin.email}."
  end
end
