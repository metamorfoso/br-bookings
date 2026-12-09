# Base class for the frozen JSON snapshot value objects (domain §6).
#
# Snapshots are permanent records: written once at booking time, never
# recomputed. Two rules follow from that (stack §4.5):
#
# 1. Amounts serialise as **strings** ("52.50"), never JSON numbers. JSON
#    numbers are float-inexact, and a permanent record must not carry
#    rounding ambiguity.
# 2. The shape is enforced at the boundary, so schema drift is caught at
#    read time rather than discovered years later.
#
# Each concrete snapshot registers a versioned reader class. A future shape
# change means: bump the version, add a reader, register it. Records written
# under an older shape keep parsing against the older reader. A record whose
# version has no registered reader raises loudly rather than silently
# yielding nil fields.
module Snapshots
  # Base class for the frozen JSON snapshot value objects (domain §6).
  #
  # Snapshots are permanent records: written once at booking time, never
  # recomputed. Two rules follow from that (stack §4.5):
  #
  # 1. Amounts serialise as **strings** ("52.50"), never JSON numbers. JSON
  #    numbers are float-inexact, and a permanent record must not carry
  #    rounding ambiguity.
  # 2. The shape is enforced at the boundary, so schema drift is caught at
  #    read time rather than discovered years later.
  #
  # Each concrete snapshot registers a versioned reader class. A future shape
  # change means: bump the version, add a reader, register it. Records written
  # under an older shape keep parsing against the older reader. A record whose
  # version has no registered reader raises loudly rather than silently
  # yielding nil fields.
  class Snapshot
    # Raised when a snapshot's shape does not match its registered version.
    class ShapeError < StandardError; end

    # Raised when a registered reader does not answer the shared interface.
    # A subclass of ShapeError so the boundary that already degrades an
    # unreadable snapshot also degrades an incomplete reader.
    class InterfaceError < ShapeError; end

    class << self
      # Parses a stored snapshot hash against a specific version.
      #
      # Subclasses (the dispatchers) override this with their own version
      # registry.
      #
      # @param hash [Hash] the raw jsonb payload
      # @param version [Integer] the snapshot version
      # @raise [ShapeError] when no reader is registered for the version
      def from_h(hash, version: 1)
        raise NotImplementedError, "#{name} must define its own version registry"
      end
    end

    # Verifies that this reader answers each shared reader name. The version
    # dispatchers call this, so a reader that dropped a method the interface
    # promised fails at the boundary, where the caller can degrade one panel,
    # instead of raising NoMethodError deep inside a view.
    #
    # @param readers [Array<Symbol>] reader names every version must answer
    # @return [Snapshot] self, so dispatch can chain
    # @raise [InterfaceError] when a name is missing
    def assert_interface!(readers)
      missing = readers.reject { |name| respond_to?(name) }
      return self if missing.empty?

      raise InterfaceError, "#{self.class.name} does not answer #{missing.join(', ')}"
    end

    # Required keys — every one must be present in the stored payload.
    def self.required_keys
      []
    end

    # Optional keys — present-or-absent in the stored payload.
    def self.optional_keys
      []
    end

    # @param hash [Hash] the raw jsonb payload
    # @return [Snapshot] the parsed snapshot
    def self.from_h(hash)
      payload = hash || {}
      unless payload.is_a?(Hash)
        raise ShapeError, "#{name} snapshot must be a JSON object, got #{payload.class}"
      end

      missing = required_keys.reject { |key| payload.key?(key) }
      unless missing.empty?
        raise ShapeError, "#{name} snapshot is missing required keys: #{missing.join(', ')}"
      end

      unknown = payload.keys - required_keys - optional_keys
      unless unknown.empty?
        raise ShapeError, "#{name} snapshot has unknown keys: #{unknown.sort.join(', ')}"
      end

      new(payload)
    end

    attr_reader :raw

    def initialize(payload)
      @raw = payload
    end

    # True when this is a real, parsed snapshot. `Unreadable` overrides it, so
    # a caller can tell "empty data" from "could not be read".
    def unreadable? = false
    def readable? = true

    # The canonical JSON-ready hash. Amounts are strings.
    def to_h
      raw
    end

    private

    # Reads an amount from the payload, returning a BigDecimal.
    #
    # @raise [ShapeError] when the amount is present but not a parseable string
    def amount(key)
      value = raw[key]
      return nil if value.nil?

      BigDecimal(value.to_s)
    rescue ArgumentError
      raise ShapeError, "#{self.class.name} snapshot key #{key} is not a valid amount: #{value.inspect}"
    end

    # Reads an amount, defaulting to zero.
    def amount_or_zero(key)
      amount(key) || BigDecimal(0)
    end
  end
end
