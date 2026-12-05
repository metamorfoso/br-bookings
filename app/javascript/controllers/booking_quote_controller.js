import { Controller } from "@hotwired/stimulus"
import "@hotwired/turbo-rails"
import { pricingFields as quoteFields, pricingFormData } from "controllers/pricing_fields"

// Debounced, abortable, server-priced quote
// (architecture/09-public-booking-flow-plan.md §6.3).
//
// Events are delegated from the form so the pricing controls can be
// replaced by a Turbo Stream (a date change) without rebinding. Only the
// summary region is replaced, never the field the guest is editing.
export default class extends Controller {
  static targets = [ "confirm", "pending" ]
  static values = { url: String, delay: { type: Number, default: 300 } }

  connect() {
    this.sequence = 0
    this.abortController = null
    this.timer = null
    this.onInput = this.onInput.bind(this)

    this.element.addEventListener("input", this.onInput)
    this.element.addEventListener("change", this.onInput)
  }

  disconnect() {
    clearTimeout(this.timer)
    this.abortController?.abort()
    this.element.removeEventListener("input", this.onInput)
    this.element.removeEventListener("change", this.onInput)
  }

  onInput(event) {
    if (!event.target.matches("[data-quote-field]")) return
    if (!this.datesChosen()) return

    if (!this.pricingFieldsValid()) {
      clearTimeout(this.timer)
      this.showValidationError()
      return
    }

    this.setPending(true)
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.refresh(), this.delayValue)
  }

  async refresh() {
    const id = ++this.sequence
    this.abortController?.abort()
    this.abortController = new AbortController()

    try {
      const response = await fetch(this.urlValue, {
        method: "POST",
        body: pricingFormData(this.element),
        headers: {
          Accept: "text/vnd.turbo-stream.html",
          "X-CSRF-Token": this.csrfToken()
        },
        signal: this.abortController.signal
      })

      if (id !== this.sequence) return

      const body = await response.text()
      if (id !== this.sequence) return

      window.Turbo.renderStreamMessage(body)
    } catch (error) {
      if (error.name === "AbortError") return

      this.showError()
    }
  }

  datesChosen() {
    const start = this.element.querySelector("input[name='start_date']")
    const end = this.element.querySelector("input[name='end_date']")

    return Boolean(start?.value && end?.value)
  }

  pricingFields() {
    return quoteFields(this.element)
  }

  pricingFieldsValid() {
    return this.pricingFields().every((field) => field.checkValidity())
  }

  csrfToken() {
    const meta = document.querySelector("meta[name='csrf-token']")
    return meta ? meta.content : ""
  }

  setPending(pending) {
    this.confirmTargets.forEach((button) => {
      button.disabled = pending
    })
    this.pendingTargets.forEach((element) => {
      if (pending) element.textContent = "Updating price…"
      element.hidden = !pending
    })
  }

  showValidationError() {
    this.abortController?.abort()
    const invalid = this.pricingFields().find((field) => !field.checkValidity())

    this.confirmTargets.forEach((button) => {
      button.disabled = true
    })
    this.pendingTargets.forEach((element) => {
      element.hidden = false
      element.textContent = invalid?.validationMessage || "Check the values above."
    })
  }

  showError() {
    this.setPending(true)
    this.pendingTargets.forEach((element) => {
      element.hidden = false
      element.textContent = "Could not update the price. Try again."
    })
  }
}
