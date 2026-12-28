import Foundation
import SwiftParser
import SwiftSyntax

@main struct TextModelTests {
  static func main() throws {
    let parsed = Parser.parse(source: #" "hello\nworld" "#)
    let node = parsed.statements.first!.item.as(StringLiteralExprSyntax.self)!
    let decoded = try decodeTextLiteral(node, profile: "asciiNoCR")
    precondition(decoded == "hello\nworld")
    for value in ["\r", "\r\n", "é", "😀"] {
      do {
        try TextProfile.asciiNoCR.validate(value)
        preconditionFailure("out-of-domain literal admitted by asciiNoCR")
      } catch {}
    }

    // `opaque` admits all valid Unicode scalar sequences and NFC-normalizes literals.
    let composed = try decodeTextLiteral(
      Parser.parse(source: #" "caf\u{00E9}" "#).statements.first!.item.as(StringLiteralExprSyntax.self)!,
      profile: "opaque"
    )
    let decomposed = try decodeTextLiteral(
      Parser.parse(source: #" "cafe\u{0301}" "#).statements.first!.item.as(StringLiteralExprSyntax.self)!,
      profile: "opaque"
    )
    precondition(composed == decomposed, "NFC literal normalization failed")
    precondition(dafnyTextLiteral(composed, profile: "opaque") == dafnyTextLiteral(decomposed, profile: "opaque"))

    for value in ["\r\n", "“We suffer more often…” — Seneca", "一期一会", "✨😀", "José"] {
      try TextProfile.opaque.validate(value)
    }
    for allowed: BuiltinOp in [.textEqual, .textIsEmpty, .textSequenceContains] {
      try TextProfile.opaque.require(allowed)
    }
    for disallowed: BuiltinOp in [.textCount, .textConcat, .textHasPrefix, .textHasSuffix] {
      do {
        try TextProfile.opaque.require(disallowed)
        preconditionFailure("opaque admitted unsupported operation \(disallowed.rawValue)")
      } catch {}
    }

    do {
      _ = try TextProfile(validating: "unknownProfile")
      preconditionFailure("unknown profile admitted")
    } catch {}

    let directory = URL(fileURLWithPath: CommandLine.arguments[1])
    let asciiSupport = try dafnyTextSupport(profile: "asciiNoCR", literals: ["a", "hello"])
    try asciiSupport.write(to: directory.appendingPathComponent("asciiNoCR.dfy"), atomically: true, encoding: .utf8)

    let litComposed = dafnyTextLiteral(composed, profile: "opaque")
    let litDecomposed = dafnyTextLiteral(decomposed, profile: "opaque")
    let litEmoji = dafnyTextLiteral("✨😀", profile: "opaque")
    let litSmart = dafnyTextLiteral("“Hello” — 一期一会\r\n", profile: "opaque")
    let litEmpty = dafnyTextLiteral("", profile: "opaque")
    let opaqueDafny = try dafnyTextSupport(profile: "opaque", literals: [composed, "✨😀", "“Hello” — 一期一会\r\n"])
      + """
      lemma OpaqueTextChecks()
        ensures \(litComposed) == \(litDecomposed)
        ensures \(litEmoji) != \(litEmpty)
        ensures \(litSmart) != \(litEmpty)
        ensures TextSequenceContains([\(litComposed), \(litEmoji)], \(litDecomposed))
      {}
      """
    try opaqueDafny.write(to: directory.appendingPathComponent("opaque.dfy"), atomically: true, encoding: .utf8)
    print("Text model tests passed (asciiNoCR + opaque canonical Unicode).")
  }
}
