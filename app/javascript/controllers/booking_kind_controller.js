import { Controller } from "@hotwired/stimulus"

// Shows the bed-count controls only for a bed booking
// (architecture/09-public-booking-flow-plan.md §6.3). The server still
// validates the shape; this is presentation only.
export default class extends Controller {
  static targets = ["beds"]

  connect() {
    this.onChange = this.toggle.bind(this)
    this.element.addEventListener("change", this.onChange)
    this.toggle()
  }

  disconnect() {
    this.element.removeEventListener("change", this.onChange)
  }

  toggle() {
    const wholeLodge = this.#selectedKind() === "lodge"

    this.bedsTargets.forEach((element) => {
      element.hidden = wholeLodge
    })
  }

  #selectedKind() {
    const checked = this.element.querySelector("input[name='booking_kind']:checked")
    return checked ? checked.value : "bed"
  }
}
