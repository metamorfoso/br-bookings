module Snapshots
  # The single choke point for reading a stored snapshot.
  #
  # A malformed record, an unregistered version, or a reader that raises is
  # reported to Rails.error and the logger, then returned as an Unreadable
  # reader so the caller degrades instead of raising. Reporting is loud on
  # purpose: a caught error here still means a bug or bad data exists.
  module Guard
    module_function

    # @param label [String] the snapshot being read, for the report
    # @param version [Integer] the version recorded on the row
    # @param context [Hash] ids that make the report actionable
    # @return [Snapshot, Unreadable]
    def call(label:, version:, context: {})
      yield
    rescue StandardError => e
      report(e, label: label, version: version, context: context)
      Unreadable.new(label: label, error: e)
    end

    def report(error, label:, version:, context:)
      Rails.error.report(
        error,
        handled: true,
        severity: :error,
        context: { snapshot: label, snapshot_version: version }.merge(context)
      )
      Rails.logger.error(
        "snapshot_read_failed snapshot=#{label} version=#{version.inspect} " \
        "#{context.map { |key, value| "#{key}=#{value}" }.join(' ')} " \
        "error=#{error.class}: #{error.message}"
      )
    rescue StandardError
      # Reporting must never take down the read path it is reporting on.
      nil
    end
  end
end
