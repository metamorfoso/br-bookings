import { Controller } from "@hotwired/stimulus"

// Submits the date form when a complete range changes. The first page is
// rendered by the server with today -> tomorrow, so this only runs after
// the member edits a date.
export default class extends Controller {
  static values = { delay: { type: Number, default: 300 } }

  connect() {
    this.onChange = this.onChange.bind(this)
    this.element.addEventListener("change", this.onChange)
  }

  disconnect() {
    clearTimeout(this.timer)
    this.element.removeEventListener("change", this.onChange)
  }

  onChange(event) {
    if (!event.target.matches("input[type='date']")) return

    clearTimeout(this.timer)
    this.timer = setTimeout(() => {
      if (this.element.checkValidity()) this.element.requestSubmit()
    }, this.delayValue)
  }
}
