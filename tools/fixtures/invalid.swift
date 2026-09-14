// SourceKit must reject this program rather than publishing partial bindings.

func invalidBinding(_ value: Int) -> Int {
  let text: String = value
  return text
}
