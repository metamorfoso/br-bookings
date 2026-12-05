import { Controller } from "@hotwired/stimulus"

// Polls the database-only status endpoint and replaces the status panel in
// place. A confirmed state revisits the return URL, which redirects to the
// token-bearing page when this browser still holds the token.
export default class extends Controller {
  static values = {
    url: String,
    state: String,
    returnUrl: String,
    slowAfter: Number
  }

  static terminals = [
    "confirmed", "finished", "refunded", "paid_unapplied",
    "cancelled", "payment_failed", "expired", "invalid", "unknown"
  ]

  connect() {
    this.startedAt = Date.now()

    if (this.constructor.terminals.includes(this.stateValue)) return

    this.schedule()
  }

  disconnect() {
    clearTimeout(this.timer)
  }

  schedule() {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => this.poll(), this.interval())
  }

  interval() {
    return this.elapsed() > this.slowAfterValue ? 5000 : 2000
  }

  elapsed() {
    return Date.now() - this.startedAt
  }

  async poll() {
    try {
      const response = await fetch(this.urlValue, {
        headers: { Accept: "text/html" },
        credentials: "same-origin"
      })

      if (!response.ok) throw new Error(`status ${response.status}`)

      const body = await response.text()
      const next = new DOMParser()
        .parseFromString(body, "text/html")
        .getElementById("payment-status")

      if (!next) throw new Error("missing status panel")

      // Replace only the panel inside the stable live region, and only when
      // the state actually changed, so assistive tech is not re-read the same
      // status on every poll.
      if (next.dataset.paymentState !== this.stateValue) {
        document.getElementById("payment-status").outerHTML = body
        this.stateValue = next.dataset.paymentState
      }

      if (this.stateValue === "confirmed") {
        window.location.href = this.returnUrlValue
        return
      }

      if (this.constructor.terminals.includes(this.stateValue)) return

      this.showSlowCopy()
      this.schedule()
    } catch (_error) {
      this.showSlowCopy()
      this.schedule()
    }
  }

  showSlowCopy() {
    if (this.elapsed() <= this.slowAfterValue) return

    const slow = this.element.querySelector("[data-payment-status-target='slow']")
    if (slow) slow.hidden = false
  }
}
