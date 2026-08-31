// Finds the logical-slot definitions a human has not written yet. A statement-shaped
// `//@ pure` implementation delegates its logical body to a generated `<name>_pure` slot
// function, emitted bodyless: the file parses, the by-method agreement and companion lemma
// are the located open obligations, and the definition is the author's to supply as
// additions below the slot's declaration.
//
// What counts as a slot is the generator's own testimony, not a marker: the slots of a proof
// are exactly the bodyless non-axiom functions of its `.dfy.gen`, and a slot is pending
// while the checked file still leaves that declaration bodyless. A bodyless helper a human
// adds is therefore never reported — it is not in the generated text — and generated
// `{:axiom}` trusted declarations are excluded by their attribute.

public enum LogicalSlotScan {
  /// One pending logical slot in a proof file.
  public struct UnfilledSlot: Equatable, Sendable {
    /// The Dafny name of the slot function to define.
    public let functionName: String
    /// Zero-based line of the slot's declaration in the checked proof text.
    public let line: Int

    public init(functionName: String, line: Int) {
      self.functionName = functionName
      self.line = line
    }
  }

  /// Every pending slot in one proof file, in source order. `generatedText` is the proof's
  /// `.dfy.gen`, whose bodyless declarations define what a slot is.
  public static func unfilledSlots(
    inProofText text: String,
    generatedText: String
  ) -> [UnfilledSlot] {
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    let generatedLines = generatedText.split(
      separator: "\n", omittingEmptySubsequences: false
    ).map(String.init)
    var slots: [UnfilledSlot] = []
    for slotName in bodylessFunctionNames(in: generatedLines) {
      if let pending = pendingDeclaration(of: slotName, in: lines) {
        slots.append(pending)
      }
    }
    return slots.sorted { $0.line < $1.line }
  }

  /// The names the generator declared without a body — its logical slots.
  private static func bodylessFunctionNames(in lines: [String]) -> [String] {
    var names: [String] = []
    for index in lines.indices where lines[index].hasPrefix("function ") {
      guard !lines[index].contains("{:axiom}") else { continue }
      if isBodyless(atHeader: index, in: lines) {
        names.append(name(ofHeader: lines[index]))
      }
    }
    return names
  }

  /// Whether the declaration under `slotName` in the checked text is still bodyless.
  /// A slot the checked file no longer declares is reported too: additions-only means it
  /// should always be present, and a missing declaration is certainly not a definition.
  private static func pendingDeclaration(
    of slotName: String,
    in lines: [String]
  ) -> UnfilledSlot? {
    for index in lines.indices where lines[index].hasPrefix("function ") {
      guard name(ofHeader: lines[index]) == slotName else { continue }
      guard isBodyless(atHeader: index, in: lines) else { return nil }
      return UnfilledSlot(functionName: slotName, line: index)
    }
    return UnfilledSlot(functionName: slotName, line: 0)
  }

  /// Clause lines are indented, so the first column-zero line after the header decides: a
  /// brace means the declaration has a body, anything else means it does not. A single blank
  /// line directly before a brace is treated as continuation, so a defined slot with spaced
  /// additions stays defined.
  private static func isBodyless(atHeader headerIndex: Int, in lines: [String]) -> Bool {
    var index = headerIndex + 1
    while index < lines.count, lines[index].hasPrefix(" ") || lines[index].isEmpty {
      if lines[index].isEmpty, index + 1 < lines.count, lines[index + 1].hasPrefix("{") {
        index += 1
        break
      }
      if lines[index].isEmpty { return true }
      index += 1
    }
    return !(index < lines.count && lines[index].hasPrefix("{"))
  }

  private static func name(ofHeader line: String) -> String {
    let afterKeyword = line.dropFirst("function ".count)
    let name = afterKeyword.prefix { $0 != "(" && $0 != "<" && $0 != " " }
    return name.isEmpty ? "<unnamed>" : String(name)
  }

}
