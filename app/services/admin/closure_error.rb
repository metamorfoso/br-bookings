module Admin
  # A closure batch cannot be written as asked. The message is shown to the
  # admin and nothing is persisted.
  class ClosureError < StandardError
  end
end
