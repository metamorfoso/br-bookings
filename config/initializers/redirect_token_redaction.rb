require "action_controller/log_subscriber"
require "action_dispatch/log_subscriber"

# The final redirect puts the bearer token in a `Location` header, and Rails
# logs `Redirected to <url>` verbatim. `filter_parameters` never touches that
# string, so both log subscribers get an event with a redacted location
# (architecture/10-payments-plan.md §10, D9).
#
# The event is rebuilt rather than mutated because the payload is shared with
# other subscribers. Static booking paths are left unchanged; a token path
# may be absolute (`http://host/bookings/<token>`) or relative.
module RedirectTokenRedaction
  PATTERN = %r{
    /bookings/
    (?!
      payment (?:[/?#]|\z) |
      pay     (?:[/?#]|\z) |
      review  (?:[/?#]|\z) |
      cancel  (?:[/?#]|\z)
    )
    [A-Za-z0-9_-]+
  }x

  def redirect_to(event)
    super(redacted_event(event))
  end

  def redirect(event)
    super(redacted_event(event))
  end

  private

  def redacted_event(event)
    location = event.payload[:location]
    return event if location.blank?

    redacted = location.to_s.sub(PATTERN, "/bookings/[FILTERED]")
    return event if redacted == location.to_s

    ActiveSupport::Notifications::Event.new(
      event.name,
      event.time && Time.at(event.time),
      event.end && Time.at(event.end),
      event.transaction_id,
      event.payload.merge(location: redacted)
    )
  end
end

ActionController::LogSubscriber.prepend(RedirectTokenRedaction)
ActionDispatch::LogSubscriber.prepend(RedirectTokenRedaction)
