// The fields that determine a server-priced quote. `quote-field` inputs
// re-price when they change; `quote-include` inputs ride along with the
// request but do not trigger one. Contact details deliberately use neither.
export function pricingFields(element) {
  return Array.from(element.querySelectorAll("[data-quote-field]"))
    .filter((field) => !field.disabled)
}

export function pricingFieldValues(element) {
  return Array.from(element.querySelectorAll("[data-quote-field], [data-quote-include]"))
    .filter((field) => field.name)
    .filter((field) => !field.disabled)
    .filter((field) => field.type !== "radio" || field.checked)
    .filter((field) => field.type !== "checkbox" || field.checked)
    .map((field) => [ field.name, field.value ])
}

export function pricingFormData(element) {
  const data = new FormData()

  pricingFieldValues(element).forEach(([ name, value ]) => data.append(name, value))

  return data
}
