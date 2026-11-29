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
        preconditionFailure("out-of-domain literal admitted")
      } catch {}
    }
    do {
      _ = try TextProfile(validating: "unknownProfile")
      preconditionFailure("unknown profile admitted")
    } catch {}
    let directory = URL(fileURLWithPath: CommandLine.arguments[1])
    let support = try dafnyTextSupport(profile: "asciiNoCR", literals: ["a", "hello"])
    try support.write(to: directory.appendingPathComponent("asciiNoCR.dfy"), atomically: true, encoding: .utf8)
    print("Text model tests passed (asciiNoCR).")
  }
}
