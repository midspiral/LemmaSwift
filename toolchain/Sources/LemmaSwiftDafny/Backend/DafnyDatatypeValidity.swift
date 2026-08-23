// Plans the named validity predicates needed when a Swift value type recursively contains
// itself. A finite list of field-path obligations cannot describe every descendant of such a
// value, so recursive components with semantic restrictions receive a Dafny least predicate.

import LemmaSwiftCompiler

enum DafnyDatatypeValidity {
  /// Allocates a deterministic predicate name for every recursive datatype that can reach a
  /// generated type obligation. Names are freshened away from user declarations, shared support,
  /// and other generated declarations supplied by the caller.
  static func predicateNames(
    datatypes: [VerificationDatatype],
    integerModel: VerificationIntegerModel,
    additionalTaken: Set<String>
  ) throws -> [String: String] {
    let constrainedRecursiveNames = constrainedRecursiveNames(
      in: datatypes,
      integerModel: integerModel
    )
    var taken = additionalTaken
    taken.formUnion(
      datatypes.flatMap { [$0.qualifiedName] + $0.enumCases }.compactMap(DafnyIdentifier.mangled)
    )
    var result: [String: String] = [:]

    for datatype in datatypes.sorted(by: { $0.qualifiedName < $1.qualifiedName })
    where constrainedRecursiveNames.contains(datatype.qualifiedName) {
      guard let datatypeName = DafnyIdentifier.mangled(datatype.qualifiedName) else {
        throw DafnyBackendError.unrepresentableName(
          qualifiedName: datatype.qualifiedName,
          span: datatype.span
        )
      }
      var candidate = "Valid\(datatypeName)"
      while taken.contains(candidate) { candidate += "'" }
      taken.insert(candidate)
      result[datatype.qualifiedName] = candidate
    }
    return result
  }

  /// A recursive component only needs a predicate if some value reachable from it carries an
  /// actual proof obligation. This avoids narrowing mathematical mode with a recursively defined
  /// predicate that would otherwise mean `true` for every integer-only tree.
  static func constrainedRecursiveNames(
    in datatypes: [VerificationDatatype],
    integerModel: VerificationIntegerModel
  ) -> Set<String> {
    let knownNames = Set(datatypes.map(\.qualifiedName))
    let dependencies = Dictionary(
      uniqueKeysWithValues: datatypes.map { datatype in
        (
          datatype.qualifiedName,
          datatype.fields.reduce(into: Set<String>()) { names, field in
            names.formUnion(referencedDatatypeNames(in: field.type).intersection(knownNames))
          }
        )
      }
    )
    let recursiveNames = namesInCycles(dependencies)

    var constrained = Set(
      datatypes.lazy.filter { datatype in
        datatype.fields.contains {
          hasIntrinsicConstraint($0.type, integerModel: integerModel)
        }
      }.map(\.qualifiedName)
    )
    var changed = true
    while changed {
      changed = false
      for name in knownNames.sorted()
      where !constrained.contains(name)
        && !(dependencies[name] ?? []).isDisjoint(with: constrained)
      {
        constrained.insert(name)
        changed = true
      }
    }
    return recursiveNames.intersection(constrained)
  }

  /// A name is recursive exactly when following at least one datatype edge can reach that name
  /// again. Computing reachability per datatype is small, deterministic, and handles self and
  /// mutually recursive components without exposing the dependency graph's private SCC engine.
  private static func namesInCycles(
    _ dependencies: [String: Set<String>]
  ) -> Set<String> {
    var recursive = Set<String>()
    for origin in dependencies.keys.sorted() {
      var pending = Array(dependencies[origin] ?? []).sorted()
      var visited = Set<String>()
      while let candidate = pending.popLast() {
        if candidate == origin {
          recursive.insert(origin)
          break
        }
        guard visited.insert(candidate).inserted else { continue }
        pending.append(contentsOf: (dependencies[candidate] ?? []).sorted())
      }
    }
    return recursive
  }

  /// Named types are graph edges, not intrinsic restrictions. Containers recurse into their
  /// element types, while a checked sequence contributes its bounded Swift `count` immediately.
  private static func hasIntrinsicConstraint(
    _ type: VerificationType,
    integerModel: VerificationIntegerModel
  ) -> Bool {
    switch type {
    case .boundedInteger:
      integerModel == .swiftChecked
    case .sequence(let element):
      integerModel == .swiftChecked
        || hasIntrinsicConstraint(element, integerModel: integerModel)
    case .optional(let wrapped):
      hasIntrinsicConstraint(wrapped, integerModel: integerModel)
    case .string, .character:
      true
    case .void, .boolean, .dictionary, .set, .named:
      false
    }
  }

  private static func referencedDatatypeNames(
    in type: VerificationType
  ) -> Set<String> {
    switch type {
    case .named(let name):
      [name]
    case .optional(let wrapped), .sequence(let wrapped), .set(let wrapped):
      referencedDatatypeNames(in: wrapped)
    case .dictionary(let key, let value):
      referencedDatatypeNames(in: key).union(referencedDatatypeNames(in: value))
    case .void, .boolean, .boundedInteger, .string, .character:
      []
    }
  }
}
