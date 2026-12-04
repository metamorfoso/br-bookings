import { Controller } from "@hotwired/stimulus"

// Submits the date form when a complete, ordered range changes. A start date
// moved past the current end date is a normal intermediate state while the
// guest edits the two inputs, so it is held locally instead of reloading the
// panel and wiping the rest of the form.
export default class extends Controller {
  static targets = [ "error" ]
  static values = { delay: { type: Number, default: 300 } }

  connect() {
    this.onChange = this.onChange.bind(this)
    this.element.addEventListener("change", this.onChange)
    this.syncConstraints()
  }

  disconnect() {
    clearTimeout(this.timer)
    this.element.removeEventListener("change", this.onChange)
  }

  onChange(event) {
    if (!event.target.matches("input[type='date']")) return

    this.syncConstraints()
    clearTimeout(this.timer)

    if (!this.validRange()) {
      this.showError()
      return
    }

    this.hideError()
    this.timer = setTimeout(() => {
      if (this.element.checkValidity()) this.element.requestSubmit()
    }, this.delayValue)
  }

  validRange() {
    const start = this.startInput.value
    const end = this.endInput.value

    return Boolean(start && end && end > start)
  }

  syncConstraints() {
    const start = this.startInput.value

    if (start) {
      this.endInput.min = this.nextDay(start)
    } else {
      this.endInput.removeAttribute("min")
    }
  }

  showError() {
    if (!this.hasErrorTarget) return

    const missing = !this.startInput.value || !this.endInput.value
    this.errorTarget.textContent = missing
      ? "Choose both dates."
      : "Check-out must be after check-in."
    this.errorTarget.hidden = false
  }

  hideError() {
    if (!this.hasErrorTarget) return

    this.errorTarget.hidden = true
  }

  nextDay(value) {
    const date = new Date(`${value}T00:00:00Z`)
    date.setUTCDate(date.getUTCDate() + 1)

    return date.toISOString().slice(0, 10)
  }

  get startInput() {
    return this.element.querySelector("input[name='start_date']")
  }

  get endInput() {
    return this.element.querySelector("input[name='end_date']")
  }
}
