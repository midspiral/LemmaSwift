import Foundation

func runTranslation(command: String, arguments: [String]) throws {
  guard let file = arguments.first, !file.hasPrefix("-"),
    arguments.count == 1 || (arguments.count == 3 && arguments[1] == "--output" && command != "extract") else {
    throw TranslationError("Expected a source path followed by optional --output <generated.dfy>")
  }
  let sourceURL = URL(fileURLWithPath: file).standardizedFileURL
  let output = arguments.count == 3 ? URL(fileURLWithPath: arguments[2]).standardizedFileURL : nil
  if let output {
    guard output.pathExtension == "dfy", output != sourceURL,
      output.resolvingSymlinksInPath() != sourceURL.resolvingSymlinksInPath() else {
      throw TranslationError("Output must be a separate .dfy file")
    }
    guard !FileManager.default.fileExists(atPath: output.path) else {
      throw TranslationError("Output already exists; choose a new .dfy path to preserve proof additions")
    }
  }
  let source = try String(contentsOf: sourceURL, encoding: .utf8)
  if command == "extract" {
    let module = try extractModule(source: source)
    let declarations = module.functions.map { function -> [String: Any] in
      ["name": function.syntax.name.text, "syntax": function.syntax.trimmedDescription,
       "contracts": function.contracts.map { ["kind": $0.kind, "expression": $0.text] }]
    }
    let data = try JSONSerialization.data(withJSONObject: ["functions": declarations], options: [.prettyPrinted, .sortedKeys])
    FileHandle.standardOutput.write(data)
    print("")
    return
  }
  let functions = try translateSource(source, moduleName: "LemmaSwiftInput")
  let dafny = try emitDafny(functions)
  let proof = command == "check" ? try verifyDafny(dafny) : nil
  if let output {
    // Exclusive creation also protects a proof file created after preflight.
    try Data(dafny.utf8).write(to: output, options: .withoutOverwriting)
  } else if command == "gen" {
    print(dafny, terminator: "")
  }
  if let proof { print(proof) }
}
