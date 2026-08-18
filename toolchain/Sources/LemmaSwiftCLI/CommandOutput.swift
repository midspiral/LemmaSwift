// How the CLI writes. Every subcommand's payload leaves as one JSON document plus a
// trailing newline on stdout; every failure leaves on stderr. The encoder flags are
// part of the tool's observable contract, not a formatting preference.

import Foundation

extension LemmaSwiftCommand {
  /// Sorted keys and unescaped slashes keep output byte-stable across runs and
  /// machines so it can be diffed and checked in; the explicit newline makes the
  /// document safe to pipe into line-oriented tools.
  static func writeJSON(_ value: some Encodable, pretty: Bool) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting =
      pretty
      ? [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      : [.sortedKeys, .withoutEscapingSlashes]
    let data = try encoder.encode(value)
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data([10]))
  }

  static func writeOutput(_ text: String) {
    FileHandle.standardOutput.write(Data(text.utf8))
  }

  static func writeError(_ text: String) {
    FileHandle.standardError.write(Data(text.utf8))
  }
}
