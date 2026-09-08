// `bind` exposes the SourceKit identities semantic resolution consumes. The same bound Raw bundle
// feeds `check`; this command exists so compiler evidence can be inspected independently.

import LemmaSwiftCompiler

extension LemmaSwiftCommand {
  static func runBind(_ inputs: CommandInputs) throws -> Int {
    let bundle = try inputs.extractRawBundle()
    try writeJSON(bundle, pretty: inputs.options.pretty)
    return bundle.files.contains(where: \.hasErrors) ? 1 : 0
  }
}
