// Finds the logical-slot definitions a human has not written yet. A statement-shaped
// `//@ pure` implementation delegates its logical body to a generated `<name>_pure` slot
// function, emitted bodyless under a marker comment: the file parses, the by-method
// agreement and companion lemma are the located open obligations, and the definition is
// the author's to supply as additions below the slot's declaration. This scan names every
// pending slot so check can print the worklist above Dafny's errors.
//
// Detection is by the printer's own shape: the marker line, then the slot's `function`
// header, then indented clause lines; the slot is defined exactly when a `{` follows at
// column zero. The older emission spelled an empty slot as the consecutive lines `{`, `}`,
// `by method {` — unparseable Dafny — and files generated before the slot emission may
// still carry it, so that shape is still reported, marked unparseable.

public enum LogicalSlotScan {
  /// One pending logical slot in a proof file.
  public struct UnfilledSlot: Equatable, Sendable {
    /// The Dafny name to define: the slot function for the current emission, the owning
    /// function for the legacy empty-braces shape.
    public let functionName: String
    /// Zero-based line of the slot's declaration (or of the legacy empty `{`).
    public let line: Int
    /// False for the legacy empty-braces shape, which Dafny cannot even parse; true for a
    /// bodyless slot, which parses and fails only its own obligations.
    public let parseable: Bool

    public init(functionName: String, line: Int, parseable: Bool = true) {
      self.functionName = functionName
      self.line = line
      self.parseable = parseable
    }
  }

  private static let marker = "// lemmaswift: logical slot for "

  /// Every pending slot in one proof file, in source order.
  public static func unfilledSlots(inProofText text: String) -> [UnfilledSlot] {
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    var slots: [UnfilledSlot] = []
    for index in lines.indices {
      if lines[index].hasPrefix(marker), let slot = pendingSlot(at: index, in: lines) {
        slots.append(slot)
      }
      if index + 2 < lines.count, lines[index] == "{", lines[index + 1] == "}",
        lines[index + 2] == "by method {"
      {
        slots.append(
          UnfilledSlot(
            functionName: functionName(above: index, in: lines), line: index, parseable: false
          )
        )
      }
    }
    return slots
  }

  /// The declaration under a marker line, reported only while it has no body. Clause lines
  /// are indented, so the first column-zero line after the header decides: a brace means the
  /// author has defined the slot, anything else means the slot is still pending.
  private static func pendingSlot(at markerIndex: Int, in lines: [String]) -> UnfilledSlot? {
    let headerIndex = markerIndex + 1
    guard headerIndex < lines.count, lines[headerIndex].hasPrefix("function ") else {
      return nil
    }
    let afterKeyword = lines[headerIndex].dropFirst("function ".count)
    let name = afterKeyword.prefix { $0 != "(" && $0 != "<" && $0 != " " }
    var index = headerIndex + 1
    while index < lines.count, lines[index].hasPrefix(" ") || lines[index].isEmpty {
      // An empty line inside the clause block would end the declaration in Dafny's eyes
      // too, but the printer never emits one, and additions keep generated lines intact —
      // treat it as continuation so a defined slot with spaced additions stays defined.
      if lines[index].isEmpty, index + 1 < lines.count, lines[index + 1].hasPrefix("{") {
        index += 1
        break
      }
      index += 1
    }
    if index < lines.count, lines[index].hasPrefix("{") { return nil }
    return UnfilledSlot(
      functionName: name.isEmpty ? "<unnamed>" : String(name),
      line: headerIndex,
      parseable: true
    )
  }

  /// The name in the nearest `function` header above a legacy empty slot.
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
