// `bind` is an inspection command for compiler-assisted resolution. It emits
// the semantic questions LemmaSwift would ask SourceKit/swiftc, without using
// the answers to change verification behavior yet.

import LemmaSwiftCompiler

extension LemmaSwiftCommand {
  static func runBind(_ inputs: CommandInputs) throws -> Int {
    let bundle = try inputs.extractRawBundle()
    let plan = CompilerBindingPlanner().plan(rawBundle: bundle)
    try writeJSON(plan, pretty: inputs.options.pretty)
    return bundle.files.contains(where: \.hasErrors) ? 1 : 0
  }
}
