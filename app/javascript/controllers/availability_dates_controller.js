import { Controller } from "@hotwired/stimulus"
import "@hotwired/turbo-rails"
import { pricingFieldValues } from "controllers/pricing_fields"

// Owns the single set of date inputs. Before a bookable range exists it
// submits the dates-only form. Inside the booking form it refreshes only the
// date-dependent regions with a Turbo Stream, so the guest's focus, typed
// details, and bed counts are never thrown away.
export default class extends Controller {
  static targets = [ "error", "pending", "free" ]
  static values = {
    delay: { type: Number, default: 300 },
    url: String
  }

  connect() {
    this.sequence = 0
    this.abortController = null
    this.onChange = this.onChange.bind(this)
    this.onSubmit = this.onSubmit.bind(this)

    this.element.addEventListener("change", this.onChange)
    this.element.addEventListener("submit", this.onSubmit)
    this.syncConstraints()
  }

  disconnect() {
    clearTimeout(this.timer)
    this.abortController?.abort()
    this.element.removeEventListener("change", this.onChange)
    this.element.removeEventListener("submit", this.onSubmit)
  }

  onChange(event) {
    if (!event.target.matches("input[type='date']")) return

    this.syncConstraints()
    clearTimeout(this.timer)
    this.abortController?.abort()

    if (!this.validRange()) {
      this.showError()
      return
    }

    this.hideError()
    this.timer = setTimeout(() => this.refresh(), this.delayValue)
  }

  // The disabled button is a hint. This guard is what stops an invalid range
  // from ever reaching the server, whatever the button's state.
  onSubmit(event) {
    if (this.validRange()) return

    event.preventDefault()
    this.showError()
  }

  async refresh() {
    if (!this.startInput.checkValidity() || !this.endInput.checkValidity()) {
      this.showError()
      return
    }

    if (!this.urlValue) {
      this.element.requestSubmit()
      return
    }

    const id = ++this.sequence
    this.abortController?.abort()
    this.abortController = new AbortController()

    const url = new URL(this.urlValue, window.location.origin)
    pricingFieldValues(this.element).forEach(([ name, value ]) => {
      url.searchParams.append(name, value)
    })

    this.setPending(true)

    try {
      const response = await fetch(url.toString(), {
        headers: { Accept: "text/vnd.turbo-stream.html" },
        signal: this.abortController.signal
      })

      if (id !== this.sequence) return
      if (!response.ok) throw new Error(`status ${response.status}`)

      const body = await response.text()
      if (id !== this.sequence) return

      window.Turbo.renderStreamMessage(body)
      this.setPending(false)
    } catch (error) {
      if (error.name === "AbortError") return
      if (id !== this.sequence) return

      this.setPending(false)
      this.showMessage("Could not update availability. Try again.")
    }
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
    this.abortController?.abort()
    this.setPending(false)
    this.showMessage(this.errorMessage())
    this.blockConfirm(true)
  }

  hideError() {
    if (this.hasErrorTarget) this.errorTarget.hidden = true
    this.setPending(false)
    this.blockConfirm(false)
  }

  showMessage(message) {
    if (!this.hasErrorTarget) return

    this.errorTarget.textContent = message
    this.errorTarget.hidden = false
  }

  errorMessage() {
    if (!this.startInput.value || !this.endInput.value) return "Choose both dates."
    if (this.startInput.validity.rangeUnderflow) return "Check-in cannot be in the past."

    return "Check-out must be after check-in."
  }

  // The free counts swap to a spinner in place, so the row keeps its size
  // and nothing below the dates moves while availability loads.
  setPending(pending) {
    if (pending) {
      this.element.setAttribute("aria-busy", "true")
    } else {
      this.element.removeAttribute("aria-busy")
    }

    this.freeTargets.forEach((element) => { element.hidden = pending })
    this.pendingTargets.forEach((element) => { element.hidden = !pending })
  }

  blockConfirm(blocked) {
    const button = this.element.querySelector("[data-booking-quote-target='confirm']")
    if (!button) return

    if (blocked) {
      if (this.originalConfirmDisabled === undefined) {
        this.originalConfirmDisabled = button.disabled
      }
      button.disabled = true
    } else if (this.originalConfirmDisabled !== undefined) {
      button.disabled = this.originalConfirmDisabled
      this.originalConfirmDisabled = undefined
    }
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
