# Base class for cancellation-domain failures.
#
# These are business refusals (the booking has already started, there is no
# charge to refund, the preview is stale), not programming errors. The
# caller is expected to explain them to the booker or admin.
class CancellationServiceError < BookingServiceError
end
