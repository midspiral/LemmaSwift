import Foundation
import SwiftParser
import SwiftSyntax

// Unit-level semantic evidence. A passing algorithm corpus never authorizes a
// mismatching host runtime; the grapheme profile's admission guard is separate.
@main struct TextModelTests {
  static func main() throws {
    let normalization = try UnicodeResources.normalizationConformance()
    precondition(normalization.cases == 19965)
    precondition(normalization.failures == 0 && normalization.hostFailures == 0)
    print("NFC: \(normalization.cases) corpus cases, \(normalization.fixedPoints) other scalar fixed points; Swift equality differential passed")

    let reports = try UnicodeResources.graphemeConformance()
    for report in reports {
      precondition(report.modelMismatches == 0)
      print("Grapheme \(report.version): \(report.cases) model cases passed; host disagreements \(report.hostMismatches)")
    }
    if reports.contains(where: { $0.hostMismatches == 0 }) {
      print("Supported grapheme host: \(try UnicodeResources.requireSupportedGraphemeHost())")
    } else {
      do {
        _ = try dafnyTextSupport(profile: "grapheme", literals: ["a"])
        preconditionFailure("a mismatching runtime was admitted")
      } catch {
        precondition(String(describing: error).contains("unsupported by this Swift runtime"))
        print("Grapheme admission: correctly refused incompatible host")
      }
    }
    let parsed = Parser.parse(source: #" "caf\u{E9}" "#)
    let node = parsed.statements.first!.item.as(StringLiteralExprSyntax.self)!
    let decoded = try decodeTextLiteral(node, profile: "unicodeNFC")
    precondition(decoded.unicodeScalars.map(\.value) == [99, 97, 102, 233])
    for value in ["\r", "\r\n", "é", "😀"] {
      do {
        try TextProfile.asciiNoCR.validate(value)
        preconditionFailure("out-of-domain literal admitted")
      } catch {}
    }
    for (profile, forbidden) in [
      (TextProfile.utf8Bytes, "text.equal"), (.utf8Bytes, "text.count"),
      (.unicodeNFC, "text.hasPrefix"), (.unicodeNFC, "text.count"),
      (.asciiNoCR, "text.characters"),
    ] {
      do {
        try profile.require(forbidden)
        preconditionFailure("unsupported semantics admitted")
      } catch {}
    }
    let directory = URL(fileURLWithPath: CommandLine.arguments[1])
    for profile in [TextProfile.asciiNoCR, .utf8Bytes, .unicodeNFC] {
      let values = profile == .asciiNoCR ? ["a"] : ["é", "e\u{301}", "😀"]
      let support = try dafnyTextSupport(profile: profile.rawValue, literals: values)
      // Differently spelled canonically equal strings must both retain evidence.
      if profile == .unicodeNFC {
        precondition(support.contains(#"s == "\U{E9}""#))
        precondition(support.contains(#"s == "e\U{301}""#))
      }
      try ("datatype Option<T> = None | Some(value:T)\n" + support).write(
        to: directory.appendingPathComponent("\(profile.rawValue).dfy"), atomically: true, encoding: .utf8)
    }
  }
}
