module Snapshots
  # Dispatches a stored `BookingCancellation.policy_snapshot` payload to the
  # reader registered for its version (domain §6.3, decision 1c in
  # architecture/04-implementation-plan.md).
  class CancellationPolicySnapshot < Snapshot
    VERSIONS = { 1 => CancellationPolicySnapshotV1 }.freeze

    def self.versions
      VERSIONS
    end

    # @param hash [Hash] the raw jsonb payload
    # @param version [Integer] the snapshot version stored alongside the payload
    # @raise [ShapeError] when no reader is registered for the version
    def self.from_h(hash, version: 1)
      reader = versions.fetch(version) do
        raise ShapeError, "unknown cancellation policy snapshot version #{version}"
      end
      reader.from_h(hash)
    end
  end
end
