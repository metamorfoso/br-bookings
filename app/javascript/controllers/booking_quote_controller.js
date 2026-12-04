import { Controller } from "@hotwired/stimulus"
import "@hotwired/turbo-rails"

// Debounced, abortable, server-priced quote
// (architecture/09-public-booking-flow-plan.md §6.3).
export default class extends Controller {
  static targets = ["confirm", "pending"]
  static values = { url: String, delay: { type: Number, default: 300 } }

  connect() {
    this.sequence = 0
    this.abortController = null
    this.timer = null
    this.onInput = this.onInput.bind(this)

    this.pricingFields().forEach((el) => {
      el.addEventListener("input", this.onInput)
      el.addEventListener("change", this.onInput)
    })
  }

  disconnect() {
    clearTimeout(this.timer)
    this.abortController?.abort()
  }

  onInput() {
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
        body: this.pricingFormData(),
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

  pricingFields() {
    return Array.from(this.element.querySelectorAll("[data-quote-field]"))
  }

  pricingFieldsValid() {
    return this.pricingFields().every((field) => field.checkValidity())
  }

  pricingFormData() {
    const data = new FormData()

    this.fieldValues("[data-quote-field]").forEach(([name, value]) => data.append(name, value))
    this.fieldValues("[data-quote-include]").forEach(([name, value]) => data.append(name, value))

    return data
  }

  fieldValues(selector) {
    return Array.from(this.element.querySelectorAll(selector))
      .filter((field) => field.name)
      .filter((field) => field.type !== "radio" || field.checked)
      .filter((field) => field.type !== "checkbox" || field.checked)
      .map((field) => [field.name, field.value])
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
