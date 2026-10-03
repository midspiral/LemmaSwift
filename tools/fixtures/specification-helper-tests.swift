import Foundation

@main
enum SpecificationHelperTests {
  static func main() throws {
    let source = try String(contentsOfFile: CommandLine.arguments[1], encoding: .utf8)
    let specifications = try SpecificationSource(raw: extractModule(source: source))
    let bodyHelpers = specifications.helpers.filter { $0.marker != nil }
    precondition(Set(bodyHelpers.map { $0.annotation.kind }) == ["invariant", "decreases", "assert", "assume"])
    for helper in bodyHelpers {
      let marker = helper.marker!
      let type = helper.annotation.kind == "decreases" ? "Swift.Int" : "Swift.Bool"
      precondition(helper.edited.text.contains("let \(marker): \(type) = "))
      precondition(helper.edited.text.contains("\n_ = \(marker)\n"))
    }
    precondition(specifications.source.hasPrefix(source))
    let input = URL(fileURLWithPath: CommandLine.arguments[2]).appendingPathComponent("HelperInput.swift")
    try specifications.source.write(to: input, atomically: true, encoding: .utf8)
    let context = SwiftCompilationContext(arguments: ["-warnings-as-errors"])
    try SwiftCompiler.typecheck(arguments: SwiftCompiler.arguments(sourcePath: input.path,
      moduleName: "SpecificationHelpers", context: context))

    // Consuming generated markers must not suppress warnings in original code,
    // including a companion source that is not selected for verification.
    do {
      _ = try translateModule(sources: [
        TranslationInput(path: "Selected.swift", source: source),
        TranslationInput(path: "Warning.swift", source:
          "func warning(_ value: Int) -> Int { let unusedOriginal = value; return value }\n"),
      ], moduleName: "OriginalWarnings", integerModel: "swiftChecked", textProfile: "asciiNoCR",
        context: context, verificationPaths: ["Selected.swift"])
      throw TranslationError("Original source warning was suppressed")
    } catch let error as SwiftCompilerError {
      precondition(error.description.contains("unusedOriginal"), error.description)
    }
    print("Specification helper checks passed: Bool/Int marker consumption and original source warnings.")
  }
}
