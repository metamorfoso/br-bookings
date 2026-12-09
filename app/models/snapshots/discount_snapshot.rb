module Snapshots
  # Dispatches a stored `Booking.discount_snapshot` payload to the reader
  # registered for its version (domain §6.1, decision 1c in
  # architecture/04-implementation-plan.md).
  class DiscountSnapshot < Snapshot
    VERSIONS = { 1 => DiscountSnapshotV1, 2 => DiscountSnapshotV2 }.freeze

    # Readers every registered version must answer, whatever its stored shape.
    # The admin booking page reads the tier name from either version.
    SHARED_READERS = %i[tier_display_name].freeze

    def self.versions
      VERSIONS
    end

    # @param hash [Hash] the raw jsonb payload
    # @param version [Integer] the snapshot version stored alongside the payload
    # @raise [ShapeError] when no reader is registered for the version, or the
    #   registered reader does not answer SHARED_READERS
    def self.from_h(hash, version: 1)
      reader = versions.fetch(version) do
        raise ShapeError, "unknown discount snapshot version #{version}"
      end
      reader.from_h(hash).assert_interface!(SHARED_READERS)
    end
  end
end
