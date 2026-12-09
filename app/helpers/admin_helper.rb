module AdminHelper
  STATUS_LABELS = {
    "draft" => "Draft",
    "pending_payment" => "Awaiting payment",
    "pending_admin_approval" => "Awaiting approval",
    "confirmed" => "Confirmed",
    "completed" => "Completed",
    "cancelled" => "Cancelled",
    "abandoned" => "Abandoned"
  }.freeze

  def admin_nav_class(path)
    return "active" if request.path == path
    return "active" if path != admin_root_path && request.path.start_with?(path)

    nil
  end

  def admin_status_badge(status)
    key = status.to_s
    tag.span(STATUS_LABELS.fetch(key, key.humanize), class: "status-badge status-#{key.dasherize}")
  end

  def admin_money(amount, currency = "NZD")
    return "Not priced" if amount.nil?

    number_to_currency(amount, unit: "#{currency} ", precision: 2)
  end

  def admin_date(value)
    return "Not set" if value.blank?

    value.to_date.strftime("%a %d %b %Y")
  end

  def admin_datetime(value)
    return "Not set" if value.blank?

    value.in_time_zone.strftime("%d %b %Y, %H:%M")
  end

  def admin_nights(first, last)
    return "Not set" if first.blank? || last.blank?

    "#{first.to_date.strftime("%d %b")} to #{(last.to_date - 1).strftime("%d %b %Y")}"
  end

  def admin_person(admin)
    admin&.name.presence || "System"
  end

  def admin_event_label(event)
    event.event_type.to_s.humanize
  end

  def admin_diff_value(value)
    case value
    when Hash
      if value.key?("fingerprint")
        "changed (fingerprint only)"
      elsif value.key?("old") || value.key?("new")
        "#{value["old"].inspect} to #{value["new"].inspect}"
      else
        value.inspect
      end
    else
      value.inspect
    end
  end

  # Renders a panel that reads a stored snapshot. A failure to read or render
  # the snapshot, including a reader that does not exist, is reported and
  # replaced with a notice, so one bad record cannot take down the rest of the
  # booking page. The error log is the signal that a bug still exists; this is
  # not a silent fallback.
  def render_snapshot_panel(name, partial)
    render(partial)
  rescue StandardError => e
    Rails.logger.error(
      "admin_snapshot_render_failed booking_id=#{@booking&.id} snapshot=#{name} " \
      "error=#{e.class}: #{e.message}"
    )
    tag.p(
      "This booking's pricing details could not be read. The server log has the details.",
      class: "muted"
    )
  end
end
