# A short, human-readable identifier a guest can read over the phone.
#
# This is not a credential. It identifies a booking to an admin; the raw
# confirmation token remains the only way to reach the booking page.
module BookingReference
  PREFIX = "BR-"
  LENGTH = 6
  # Crockford-style alphabet: no I, L, O or U, so the code survives being
  # read aloud or copied by hand.
  ALPHABET = "0123456789ABCDEFGHJKMNPQRSTVWXYZ".chars.freeze
  PATTERN = /\A#{PREFIX}[#{ALPHABET.join}]{#{LENGTH}}\z/

  def self.generate
    PREFIX + Array.new(LENGTH) { ALPHABET[SecureRandom.random_number(ALPHABET.length)] }.join
  end
end
