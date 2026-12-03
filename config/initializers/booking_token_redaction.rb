# Keep the bearer token out of the Rails request log without touching
# routing (architecture/09-public-booking-flow-plan.md D12, 03-stack.md §6.2).
#
# `filtered_path` is what the request log prints. Redacting there leaves
# `PATH_INFO` untouched, so the router still sees the real token.
module BookingTokenPathFilter
  PATTERN = %r{
    \A/bookings/
    (?! confirmation (?:[/?#]|\z) | cancel (?:[/?#]|\z))
    [A-Za-z0-9_-]+
  }x

  def filtered_path
    super.sub(PATTERN, "/bookings/[FILTERED]")
  end
end

ActionDispatch::Request.prepend(BookingTokenPathFilter)
