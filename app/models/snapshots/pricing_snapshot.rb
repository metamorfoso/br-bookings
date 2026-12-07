module Snapshots
  # Dispatches a stored `Booking.pricing_snapshot` payload to the reader
  # registered for its version (domain §6.2, decision 1c in
  # architecture/04-implementation-plan.md).
  #
  # The `price_basis` field is the single most important one in the payload:
  # without it the base price is unexplainable six months later.
  class PricingSnapshot < Snapshot
    # The registered readers, keyed by snapshot version.
    VERSIONS = { 1 => PricingSnapshotV1, 2 => PricingSnapshotV2 }.freeze

    def self.versions
      VERSIONS
    end

    # @param hash [Hash] the raw jsonb payload
    # @param version [Integer] the snapshot version stored alongside the payload
    # @raise [ShapeError] when no reader is registered for the version
    def self.from_h(hash, version: 1)
      reader = versions.fetch(version) do
        raise ShapeError, "unknown pricing snapshot version #{version}"
      end
      reader.from_h(hash)
    end
  end
end
