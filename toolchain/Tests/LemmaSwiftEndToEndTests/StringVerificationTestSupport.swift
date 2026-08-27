import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend

func resolveStringTestSource(_ source: String) -> SemanticResolutionResult {
  let raw = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "StringProfile.swift",
    moduleName: "Core"
  )
  return SemanticResolver(defaultModuleName: "Core")
    .resolve(RawExtractionBundle(files: [raw]))
}

func emitStringTestDafny(
  _ source: String,
  integerModel: VerificationIntegerModel = .mathematical
) throws -> String {
  let typed = try SemanticResolver(defaultModuleName: "Core")
    .resolveOrThrow(
      RawExtractionBundle(files: [
        SwiftSourceFrontend().parse(
          source: source,
          sourcePath: "StringProfile.swift",
          moduleName: "Core"
        )
      ])
    )
  let lowered = try VerificationLowerer(integerModel: integerModel).lowerOrThrow(typed)
  return try DafnyBackend().emit(lowered)
}

func verifyStringTestDafny(_ text: String) throws -> DafnyProcessResult {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-string-profile-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }

  try text.write(
    to: root.appendingPathComponent("Generated.dfy"),
    atomically: true,
    encoding: .utf8
  )
  let configURL = root.appendingPathComponent("dfyconfig.toml")
  try """
  includes = ["Generated.dfy"]

  [options]
  allow-warnings = false
  unicode-char = true
  """.write(to: configURL, atomically: true, encoding: .utf8)
  return try DafnyRunner().verify(configurationURL: configURL)
}

func addingStringTestDeclaration(_ declaration: String, to module: String) -> String {
  guard let closingBrace = module.lastIndex(of: "}") else { return module }
  return String(module[..<closingBrace]) + "\n" + declaration + "\n}\n"
}
