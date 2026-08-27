// The lower stage: turns a resolved TypedModule into backend-neutral verification IR.
// This file holds the module and function level of the descent; statements and expressions,
// and the leaf type/operator maps, live in the neighbouring VerificationLowerer files.

/// Lowers resolved Swift semantics to the IR every verification backend consumes.
///
/// Lowering never invents diagnostics of its own today — the resolver has already rejected
/// anything unrepresentable — but each step threads `diagnostics` so a step that later
/// learns to refuse something does not force six signatures to change.
public struct VerificationLowerer: Sendable {
  /// Symbol ID to qualified name for the module being lowered, filled in before the descent
  /// starts so a nominal type can be lowered to a name rather than to an identifier nothing
  /// downstream could print.
  var nominalNames: [String: String] = [:]
  let integerModel: VerificationIntegerModel
  let textProfile: VerificationTextProfile

  public init(
    integerModel: VerificationIntegerModel = .mathematical,
    textProfile: VerificationTextProfile = .current
  ) {
    self.integerModel = integerModel
    self.textProfile = textProfile
  }

  /// Lowers every function in the module, keeping the module only when no error survived.
  public func lower(_ typedModule: TypedModule) -> VerificationLoweringResult {
    guard nominalNames.isEmpty, !typedModule.datatypes.isEmpty else {
      return lowerConfigured(typedModule)
    }
    var configured = self
    configured.nominalNames = Dictionary(
      typedModule.datatypes.map { ($0.symbolID, $0.qualifiedName) },
      uniquingKeysWith: { first, _ in first }
    )
    return configured.lowerConfigured(typedModule)
  }

  private func lowerConfigured(_ typedModule: TypedModule) -> VerificationLoweringResult {
    textProfile.requireImplementedSemantics()
    var diagnostics: [CompilerDiagnostic] = []
    var declarations: [VerificationDeclaration] = []
    for declaration in typedModule.declarations {
      switch declaration {
      case .datatype(let datatype):
        declarations.append(
          .datatype(
            VerificationDatatype(
              symbolID: datatype.symbolID,
              qualifiedName: datatype.qualifiedName,
              fields: datatype.fields.map {
                VerificationParameter(
                  name: $0.localName,
                  type: lower($0.type),
                  integerType: $0.integerType,
                  span: $0.span
                )
              },
              enumCases: datatype.enumCases.enumerated().map { caseIndex, enumCase in
                VerificationEnumCase(
                  qualifiedName: enumCase.qualifiedName,
                  parameters: enumCase.parameters.enumerated().map { index, parameter in
                    VerificationParameter(
                      // Dafny constructor parameter names are datatype destructors. Keep them
                      // unique across cases even when two Swift payload positions have different
                      // types; switch binders remain the author's local names and are positional.
                      name: "case\(caseIndex)Value\(index)",
                      type: lower(parameter.type),
                      integerType: parameter.integerType,
                      span: parameter.span
                    )
                  },
                  rawValue: enumCase.rawValue,
                  span: enumCase.span
                )
              },
              rawType: datatype.rawType.map(lower),
              span: datatype.span
            )
          )
        )
      case .function(let function):
        guard let lowered = lower(function, diagnostics: &diagnostics) else { continue }
        declarations.append(.function(lowered))
      }
    }
    let orderedDiagnostics = diagnostics.sortedForDeterminism()
    guard !orderedDiagnostics.contains(where: { $0.severity == .error }) else {
      return VerificationLoweringResult(module: nil, diagnostics: orderedDiagnostics)
    }
    return VerificationLoweringResult(
      module: VerificationModule(
        name: typedModule.name,
        integerModel: integerModel,
        textProfile: textProfile,
        sourceFiles: typedModule.sourceFiles.map {
          VerificationSourceFile(sourcePath: $0.sourcePath, sourceHash: $0.sourceHash)
        },
        declarations: declarations
      ),
      diagnostics: orderedDiagnostics
    )
  }

  /// Same descent as `lower`, for callers that want the IR or an error and nothing else.
  public func lowerOrThrow(_ typedModule: TypedModule) throws -> VerificationModule {
    let result = lower(typedModule)
    guard let module = result.module, result.succeeded else {
      throw VerificationLoweringError(diagnostics: result.diagnostics)
    }
    return module
  }

  private func lower(
    _ function: TypedFunction,
    diagnostics: inout [CompilerDiagnostic]
  ) -> VerificationFunction? {
    let decreases: VerificationExpression?
    if let typedDecreases = function.contract.decreases {
      guard let loweredDecreases = lower(typedDecreases, diagnostics: &diagnostics) else {
        return nil
      }
      decreases = loweredDecreases
    } else {
      decreases = nil
    }
    guard let requires = lowerExpressions(function.contract.requires, diagnostics: &diagnostics),
      let ensures = lowerExpressions(function.contract.ensures, diagnostics: &diagnostics),
      let body = lowerStatements(function.body, diagnostics: &diagnostics)
    else { return nil }
    return VerificationFunction(
      symbolID: function.symbolID,
      qualifiedName: function.qualifiedName,
      genericParameters: function.genericParameters,
      parameters: function.parameters.map {
        VerificationParameter(
          name: $0.localName,
          type: lower($0.type),
          integerType: $0.integerType,
          span: $0.span
        )
      },
      returnType: lower(function.returnType),
      returnIntegerType: function.returnIntegerType,
      contract: VerificationContract(
        requires: requires,
        ensures: ensures,
        decreases: decreases
      ),
      body: body,
      forcePure: function.forcePure,
      isTrusted: function.isTrusted,
      sourcePath: function.sourcePath,
      sourceHash: function.sourceHash,
      span: function.span
    )
  }
}
