// Spells a text-domain string value as a Dafny string literal. The value arrives already
// decoded — escapes were resolved by the frontend — so what this owns is the reverse direction:
// every byte the domain admits must reach the .dfy as source text Dafny reads back to the same
// character. Printable ASCII passes through; quote and backslash re-escape; the control
// characters the domain admits are spelled with Dafny's `\U{...}` form, which is the escape
// grammar under the pinned `unicode-char = true`.

import LemmaSwiftCompiler

enum DafnyStringEscaping {
  static func literal(_ value: String) -> String {
    var output = "\""
    for byte in value.utf8 {
      switch byte {
      case 34: output += "\\\""
      case 92: output += "\\\\"
      case 10: output += "\\n"
      case 9: output += "\\t"
      case 32...126: output.unicodeScalars.append(Unicode.Scalar(byte))
      default: output += "\\U{\(String(byte, radix: 16, uppercase: true))}"
      }
    }
    return output + "\""
  }
}
