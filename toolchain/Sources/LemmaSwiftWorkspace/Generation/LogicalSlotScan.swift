// Finds the `function ... { } by method` logical bodies a human has not written yet. A
// statement-shaped `//@ pure` implementation is emitted with an intentionally empty logical
// body — the definition is the author's to supply in the additions-only proof file — but an
// unfilled slot is not parseable Dafny, and letting Dafny discover that reports `invalid
// UnaryExpression` at a closing brace, naming nothing. This scan names every unfilled slot
// before Dafny runs, so the first failure of a fresh workspace is the worklist, not a parse
// error per slot.
//
// Detection is by the printer's own shape: the generated text spells an empty slot as the
// consecutive lines `{`, `}`, `by method {` at column zero, and the additions-only invariant
// preserves those generated lines verbatim while a hand-written definition is inserted between
// the braces. A filled slot therefore cannot match, and a matching shape — even one a human
// wrote — is exactly an unfilled slot.

public enum LogicalSlotScan {
  /// One unfilled logical body in a proof file.
  public struct UnfilledSlot: Equatable, Sendable {
    /// The Dafny function name, taken from the nearest `function` header above the slot.
    public let functionName: String
    /// Zero-based line of the empty `{` in the proof text, for a stable report order.
    public let line: Int

    public init(functionName: String, line: Int) {
      self.functionName = functionName
      self.line = line
    }
  }

  /// Every unfilled slot in one proof file, in source order.
  public static func unfilledSlots(inProofText text: String) -> [UnfilledSlot] {
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var slots: [UnfilledSlot] = []
    for index in lines.indices.dropLast(2)
    where lines[index] == "{" && lines[index + 1] == "}" && lines[index + 2] == "by method {" {
      slots.append(
        UnfilledSlot(functionName: functionName(above: index, in: lines), line: index)
      )
    }
    return slots
  }

  /// The name in the nearest `function` header above the slot. The printer always emits one;
  /// the fallback covers hand-assembled text so the report degrades to a location, not a crash.
  private static func functionName(above index: Int, in lines: [String]) -> String {
    for candidate in stride(from: index - 1, through: 0, by: -1) {
      let line = lines[candidate]
      guard line.hasPrefix("function ") else { continue }
      let afterKeyword = line.dropFirst("function ".count)
      let name = afterKeyword.prefix { $0 != "(" && $0 != "<" && $0 != " " }
      return name.isEmpty ? "<unnamed>" : String(name)
    }
    return "<unnamed>"
  }
}
