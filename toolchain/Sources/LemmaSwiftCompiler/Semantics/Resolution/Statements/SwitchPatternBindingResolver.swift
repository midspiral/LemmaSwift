struct SwitchPatternBindingResolver {
  let sink: DiagnosticSink

  func resolve(
    _ bindings: [ParsedCaseBinding],
    parameters: [TypedParameter],
    bindingNames: inout Set<String>
  ) -> [TypedCaseBinding]? {
    var resolved: [TypedCaseBinding] = []
    var bindingsAreValid = true
    for (index, pair) in zip(bindings, parameters).enumerated() {
      let (binding, parameter) = pair
      guard
        let typedBinding = resolveBinding(
          binding,
          parameter: parameter,
          fieldIndex: index,
          bindingNames: &bindingNames
        )
      else {
        bindingsAreValid = false
        continue
      }
      resolved.append(typedBinding)
    }
    return bindingsAreValid ? resolved : nil
  }

  private func resolveBinding(
    _ binding: ParsedCaseBinding,
    parameter: TypedParameter,
    fieldIndex: Int,
    bindingNames: inout Set<String>
  ) -> TypedCaseBinding? {
    if let label = binding.label, label != parameter.externalName {
      return sink.reject(
        "semantic.switch.associated-label",
          "Associated-value label '\(label)' does not match "
          + "'\(parameter.externalName ?? "_")'.",
        at: binding.span
      )
    }
    if let name = binding.name {
      if ReservedNames.isReserved(name) {
        return sink.reject(
          "semantic.name.reserved", ReservedNames.message(for: name), at: binding.span)
      }
      guard bindingNames.insert(name).inserted else {
        return sink.reject(
          "semantic.switch.duplicate-binding",
          "Switch binding '\(name)' appears more than once in this pattern.", at: binding.span)
      }
    }
    return TypedCaseBinding(name: binding.name, fieldIndex: fieldIndex, type: parameter.type)
  }
}
