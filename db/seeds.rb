# Idempotent seeds — safe to re-run.
#
# The seeded reference data lives in `lib/seeds.rb` and is applied by
# `ReferenceDataSeeder` (`lib/reference_data_seeder.rb`), which the test
# suite also uses so that tests exercise the same rows a fresh deployment
# would have.
#
# Everything seeded here is a *starting point*, not a system constant. Every
# seeded field, including the prose descriptions, stays fully admin-editable
# (domain §3.14, §3.15).

ReferenceDataSeeder.call

puts "Seeded #{AccommodationType.count} accommodation types, " \
     "#{MemberDiscount.count} member discount tiers, " \
     "#{CancellationPolicyRule.count} cancellation policy rules, " \
     "#{Lodge.count} lodges with #{Bed.count} beds and #{Room.count} rooms."
