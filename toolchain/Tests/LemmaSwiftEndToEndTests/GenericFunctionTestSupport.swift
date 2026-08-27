import Foundation
import LemmaSwiftCompiler
import LemmaSwiftDafny
import LemmaSwiftSwiftFrontend

func genericPipeline(
  _ source: String,
  integerModel: VerificationIntegerModel = .mathematical,
  moduleName: String = "Core"
) -> (resolution: SemanticResolutionResult, dafny: String?) {
  let raw = SwiftSourceFrontend().parse(
    source: source,
    sourcePath: "Generic.swift",
    moduleName: moduleName
  )
  let resolution = SemanticResolver(defaultModuleName: moduleName)
    .resolve(RawExtractionBundle(files: [raw]))
  guard let typed = resolution.module,
    let verification = try? VerificationLowerer(integerModel: integerModel).lowerOrThrow(typed),
    let dafny = try? DafnyBackend().emit(verification)
  else { return (resolution, nil) }
  return (resolution, dafny)
}

func verifyGenericDafny(_ text: String) throws -> DafnyProcessResult {
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent("LemmaSwift-generics-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try text.write(
    to: root.appendingPathComponent("Generated.dfy"),
    atomically: true,
    encoding: .utf8
  )
  let configurationURL = root.appendingPathComponent("dfyconfig.toml")
  try """
  includes = ["Generated.dfy"]

  [options]
  allow-warnings = false
  unicode-char = true
  """.write(to: configurationURL, atomically: true, encoding: .utf8)
  return try DafnyRunner().verify(configurationURL: configurationURL)
}
