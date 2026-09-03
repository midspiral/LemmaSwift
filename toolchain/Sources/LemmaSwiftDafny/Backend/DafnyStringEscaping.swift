// Spells a text-domain string value as a Dafny string literal. The value arrives already
// decoded — escapes were resolved by the frontend — so what this owns is the reverse direction:
// every scalar a profile admits must reach the .dfy as source text Dafny reads back to the same
// character. Printable ASCII passes through; quote and backslash re-escape; everything else is
// spelled with Dafny's `\U{...}` form, one escape per scalar — never per UTF-8 byte, because a
// Dafny `char` under the pinned `unicode-char = true` is one scalar.

import LemmaSwiftCompiler

enum DafnyStringEscaping {
  static func literal(_ value: String) -> String {
    var output = "\""
    for scalar in value.unicodeScalars {
      switch scalar.value {
      case 34: output += "\\\""
      case 92: output += "\\\\"
      case 10: output += "\\n"
      case 9: output += "\\t"
      case 32...126: output.unicodeScalars.append(scalar)
      default: output += "\\U{\(String(scalar.value, radix: 16, uppercase: true))}"
      }
    }
    return output + "\""
  }
}
