import { Controller } from "@hotwired/stimulus"

// The work-party code picker (domain §3.14).
//
// Default is one code for the whole booking. The toggle reveals one select
// per bed, so a family whose members worked different numbers of days can
// claim a code each without splitting the booking.
//
// The per-bed selects are named `per_bunk_codes[<kind>-<index>]`. When the
// single-code mode is active the per-bed selects are disabled, so they do
// not submit and the server reads the single code instead. The bed rows
// are rebuilt whenever the bed counts change, keeping the codes already
// chosen and defaulting a new bed to the last code.
export default class extends Controller {
  static targets = [ "single", "split", "rows", "toggle", "singleSelect" ]

  connect() {
    this.onBedCountChange = this.onBedCountChange.bind(this)
    this.form = this.element.closest("form")
    this.form?.addEventListener("input", this.onBedCountChange)
    this.form?.addEventListener("change", this.onBedCountChange)

    this.syncBedCount()
    this.applySplit(this.isSplit())
  }

  disconnect() {
    this.form?.removeEventListener("input", this.onBedCountChange)
    this.form?.removeEventListener("change", this.onBedCountChange)
  }

  onBedCountChange(event) {
    if (!event.target.matches("input[name^='bed_counts[']")) return

    this.syncBedCount()
    this.rebuild()
  }

  toggle() {
    this.applySplit(!this.isSplit())
    this.requestQuote()
  }

  isSplit() {
    return !this.splitTarget.hidden
  }

  // A split only makes sense for more than one bed. The toggle is hidden
  // for zero or one bed, and a booking that drops to one bed while split
  // falls back to the single code, keeping the bed's current choice.
  syncBedCount() {
    const multi = this.bedTotal() > 1

    if (this.hasToggleTarget) this.toggleTarget.hidden = !multi
    if (!multi && this.isSplit()) this.collapseToSingle()
  }

  collapseToSingle() {
    const [first] = this.perBedSelects()
    if (first) this.singleSelectTarget.value = first.value

    this.applySplit(false)
  }

  bedTotal() {
    return this.bedCountInputs().reduce((total, input) => {
      return total + Math.max(0, parseInt(input.value, 10) || 0)
    }, 0)
  }

  // Shows or hides the two modes without re-pricing. The per-bed selects
  // are disabled while the single-code mode is active so they do not
  // submit, and the single select is disabled in split mode for the same
  // reason.
  applySplit(split) {
    this.splitTarget.hidden = !split
    this.singleTarget.hidden = split
    this.singleSelectTarget.disabled = split

    if (split) {
      this.rebuild()
    } else {
      this.perBedSelects().forEach((select) => { select.disabled = true })
    }

    if (this.hasToggleTarget) {
      this.toggleTarget.textContent = split
        ? "Use the same code for all beds"
        : "Use a specific code for each bed"
    }
  }

  // Rebuilds one row per bed from the current bed counts. Called on connect
  // and whenever a bed count changes while the split is open.
  rebuild() {
    if (!this.isSplit()) return

    const previous = this.selectedCodes()
    const fallback = this.lastCode(previous)
    const rows = this.bedRows()

    this.rowsTarget.replaceChildren()

    rows.forEach(({ key, label }) => {
      this.rowsTarget.appendChild(
        this.buildRow(key, label, previous[key] || fallback)
      )
    })
  }

  buildRow(key, label, code) {
    const row = document.createElement("label")
    row.className = "credit-bed-row"

    const name = document.createElement("span")
    name.className = "credit-bed-label"
    name.textContent = label

    const select = document.createElement("select")
    select.name = `per_bunk_codes[${key}]`
    select.dataset.quoteField = "true"
    select.innerHTML = this.singleSelectTarget.innerHTML
    select.value = code || ""

    row.append(name, select)
    return row
  }

  // One entry per bed, from the bed-count inputs, e.g.
  // [{ key: "bunk-0", label: "Bunk 1 of 2" }, ...].
  bedRows() {
    return this.bedCountInputs().flatMap((input) => {
      const kind = input.name.match(/bed_counts\[(.+)\]/)?.[1]
      const count = Math.max(0, parseInt(input.value, 10) || 0)
      if (!kind || count === 0) return []

      const label = input.closest("label")?.querySelector("span")?.textContent.trim() || kind

      return Array.from({ length: count }, (_, index) => ({
        key: `${kind}-${index}`,
        label: count > 1 ? `${label} ${index + 1} of ${count}` : label
      }))
    })
  }

  bedCountInputs() {
    return Array.from(
      this.element.closest("form").querySelectorAll("input[name^='bed_counts[']")
    )
  }

  perBedSelects() {
    return Array.from(this.rowsTarget.querySelectorAll("select"))
  }

  selectedCodes() {
    return this.perBedSelects().reduce((codes, select) => {
      const key = select.name.match(/per_bunk_codes\[(.+)\]/)?.[1]
      if (key) codes[key] = select.value
      return codes
    }, {})
  }

  lastCode(selection) {
    const values = Object.values(selection).filter((code) => code)
    return values[values.length - 1] || this.singleSelectTarget.value || ""
  }

  // A code change has to re-price, and the form's quote controller only
  // listens for events from quote fields.
  requestQuote() {
    const field = this.isSplit() ? this.perBedSelects()[0] : this.singleSelectTarget
    field?.dispatchEvent(new Event("change", { bubbles: true }))
  }
}
