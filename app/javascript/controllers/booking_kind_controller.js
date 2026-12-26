import { Controller } from "@hotwired/stimulus"

// Shows the bed-count or room controls for the selected booking kind.
// The server still validates the shape; this is presentation only.
export default class extends Controller {
  static targets = ["beds", "rooms"]

  connect() {
    this.onChange = this.toggle.bind(this)
    this.element.addEventListener("change", this.onChange)
    this.toggle()
  }

  disconnect() {
    this.element.removeEventListener("change", this.onChange)
  }

  toggle() {
    const kind = this.#selectedKind()

    this.bedsTargets.forEach((element) => {
      element.hidden = kind !== "bed"
    })

    this.roomsTargets.forEach((element) => {
      element.hidden = kind !== "room"
    })
  }

  #selectedKind() {
    const checked = this.element.querySelector("input[name='booking_kind']:checked")
    if (checked) return checked.value

    const hidden = this.element.querySelector("input[type='hidden'][name='booking_kind']")
    return hidden ? hidden.value : "bed"
  }
}
