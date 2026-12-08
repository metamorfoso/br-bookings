namespace :admin do
  desc "Create or update an admin user. Usage: ADMIN_PASSWORD=... bin/rails 'admin:create[email,name]'"
  task :create, %i[email name] => :environment do |_task, args|
    email = args[:email].to_s.strip.downcase
    name = args[:name].to_s.strip
    password = ENV["ADMIN_PASSWORD"].to_s

    abort "Usage: ADMIN_PASSWORD=... bin/rails 'admin:create[email,name]'" if email.blank? || name.blank?
    abort "ADMIN_PASSWORD must be at least 12 characters." if password.length < 12

    admin = AdminUser.find_or_initialize_by(email: email)
    admin.name = name if name.present?
    admin.password = password
    admin.password_confirmation = password
    admin.role = :super_admin
    admin.active = true
    admin.save!

    puts "Admin #{admin.email} is ready."
  end

  desc "Set an admin password. Usage: ADMIN_PASSWORD=... bin/rails 'admin:set_password[email]'"
  task :set_password, %i[email] => :environment do |_task, args|
    email = args[:email].to_s.strip.downcase
    password = ENV["ADMIN_PASSWORD"].to_s

    abort "ADMIN_PASSWORD must be at least 12 characters." if password.length < 12

    admin = AdminUser.find_by!(email: email)
    admin.password = password
    admin.password_confirmation = password
    admin.save!

    puts "Password updated for #{admin.email}."
  end
end
