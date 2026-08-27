// Resolves all associated-value bindings in one case pattern. Every position is visited even
// after an earlier failure so one malformed pattern reports all independent binding problems.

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
      sink.diagnostic(
        code: "semantic.switch.associated-label",
        message:
          "Associated-value label '\(label)' does not match "
          + "'\(parameter.externalName ?? "_")'.",
        span: binding.span
      )
      return nil
    }
    if let name = binding.name {
      if ReservedNames.isReserved(name) {
        sink.diagnostic(
          code: "semantic.name.reserved",
          message: ReservedNames.message(for: name),
          span: binding.span
        )
        return nil
      }
      guard bindingNames.insert(name).inserted else {
        sink.diagnostic(
          code: "semantic.switch.duplicate-binding",
          message: "Switch binding '\(name)' appears more than once in this pattern.",
          span: binding.span
        )
        return nil
      }
    }
    return TypedCaseBinding(name: binding.name, fieldIndex: fieldIndex, type: parameter.type)
  }
}
