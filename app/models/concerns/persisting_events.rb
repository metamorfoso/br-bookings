# Makes AASM's non-bang event methods persist the state change.
#
# AASM's convention is that the non-bang event method (`submit`) changes the
# in-memory state only, and the bang method (`submit!`) persists it. That is
# the right default for AASM, but the wrong default for this domain:
#
#   "Every change to a Booking must produce a corresponding BookingEvent"
#   (domain §4.3), and the audit trail is only meaningful if it cannot
#   drift from the booking's actual state.
#
# A transition that silently fails to persist is worse than one that raises:
# the caller believes the booking moved on, the audit trail records the
# transition, and the database still says otherwise.
#
# With this concern, `booking.submit` persists. `booking.submit!` still
# exists and behaves identically, so code that reaches for the bang form
# keeps working.
#
# Call `persist_aasm_events!` *after* the `aasm do ... end` block, because
# AASM defines the event methods when the state machine is declared.
module PersistingEvents
  extend ActiveSupport::Concern

  class_methods do
    # Redefines each non-bang AASM event method so that it persists.
    #
    # @param machine_name [Symbol] the AASM state machine's name
    def persist_aasm_events!(machine_name = :default)
      aasm(machine_name).events.each do |event|
        define_method(event.name) do |*args, **kwargs, &block|
          aasm_fire_event(machine_name, event.name, { persist: true }, *args, **kwargs, &block)
        end
      end
    end
  end
end
