import Foundation

// Checks the lines a `.dfy` proof adds to its `.dfy.gen` companion (and any
// standalone `proofFiles`) for constructs that bypass verification, weaken
// generated contracts, or neutralize generated bodies.
//
// Inspired by LemmaScript's `dafny-proof-additions.ts`, extended for LemmaSwift
// with body-wrapping, early-exit, bare-assignment, shadowing, `include`, and
// bodyless-authored-declaration checks (backed by `dafny audit` in workspace
// verification).

struct DafnyToken: Equatable {
  let text: String
  let line: Int // 0-based line index
}

enum ProofAdditions {
  private static let multiCharOperators: [String] = [
    "<==>", "==>", "<==", "==", "!=", "<=", ">=", ":=", ":|", "::", "->", "=>", "&&", "||", "..",
  ]

  private static let callableKeywords: Set<String> = [
    "method", "lemma", "function", "predicate", "constructor",
  ]
  private static let declModifiers: Set<String> = [
    "ghost", "twostate", "least", "greatest", "static", "opaque", "protected", "abstract",
  ]
  private static let containerKeywords: Set<String> = [
    "class", "trait", "module",
  ]
  private static let nonCallableDecls: Set<String> = [
    "datatype", "codatatype", "type", "newtype", "class", "trait", "module",
    "const", "import", "include", "export",
  ]
  private static let specClauseKeywords: Set<String> = [
    "requires", "ensures", "reads", "modifies", "decreases",
  ]
  private static let allowedAddedHeaderClauses: Set<String> = [
    "ensures", "reads", "modifies", "decreases",
  ]
  private static let headerContinuationAfterBrace: Set<String> = [
    "requires", "ensures", "reads", "modifies", "decreases", "{",
    "==", "!=", "<", "<=", ">", ">=", "+", "-", "*", "/", "%",
    "&&", "||", "==>", "<==", "<==>", "in", "!", ".", "[", "(", ")", "]", ",", "?", ":", "::", "|", ";",
    "then", "else", "as", "is",
  ]
  private static let exprBeforeBrace: Set<String> = [
    "requires", "ensures", "reads", "modifies", "decreases",
    "==", "!=", "<=", ">=", "<", "+", "-", "/", "%",
    "&&", "||", "==>", "<==", "<==>", "!", "in", "::", ":=",
    "then", "else", "iset", "multiset", "set",
  ]
  private static let bodyExitKeywords: Set<String> = [
    "return", "break", "continue",
  ]

  private enum CallableKind {
    case method
    case lemma
    case function
  }

  private enum BraceKind {
    case container
    case genMethodBody
    case genLemmaBody
    case genFunctionBody
    case addedBody
    case attr
    case expr

    var isGenBody: Bool {
      switch self {
      case .genMethodBody, .genLemmaBody, .genFunctionBody: return true
      case .container, .addedBody, .attr, .expr: return false
      }
    }
  }

  /// Split source into raw `\n`-delimited lines, stripping at most one final `\n`.
  /// Does NOT normalize `\r` so bare `\r` inside a line remains detectable.
  static func splitLines(_ text: String) -> [String] {
    if text.isEmpty { return [] }
    var trimmed = text
    if trimmed.hasSuffix("\n") { trimmed.removeLast() }
    return trimmed.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
  }

  private static func isWordScalar(_ s: UnicodeScalar) -> Bool {
    let v = s.value
    return (v >= 0x41 && v <= 0x5A) // A-Z
      || (v >= 0x61 && v <= 0x7A)   // a-z
      || (v >= 0x30 && v <= 0x39)   // 0-9
      || v == 0x5F                  // _
      || v == 0x27                  // '
      || v == 0x3F                  // ?
  }

  private static func isHexScalar(_ s: UnicodeScalar) -> Bool {
    let v = s.value
    return (v >= 0x30 && v <= 0x39)
      || (v >= 0x41 && v <= 0x46)
      || (v >= 0x61 && v <= 0x66)
  }

  private static func isWhitespaceScalar(_ s: UnicodeScalar) -> Bool {
    switch s.value {
    case 0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0xFEFF: return true
    default: return s.properties.isWhitespace
    }
  }

  /// Match a Dafny character literal at `scalars[start]` (starting with `'`).
  /// Returns the index just after the closing `'`, or nil if not a char literal.
  private static func matchCharLiteral(_ scalars: [UnicodeScalar], at start: Int) -> Int? {
    let n = scalars.count
    guard start + 2 < n, scalars[start] == "'" else { return nil }
    let c1 = scalars[start + 1]
    if c1 == "\n" || c1 == "'" { return nil }
    if c1 != "\\" {
      return scalars[start + 2] == "'" ? start + 3 : nil
    }
    // Escaped character literal
    let escIdx = start + 2
    guard escIdx < n else { return nil }
    let esc = scalars[escIdx]
    if (esc == "u" || esc == "U"), escIdx + 1 < n, scalars[escIdx + 1] == "{" {
      var j = escIdx + 2
      var count = 0
      while j < n && (isHexScalar(scalars[j]) || scalars[j] == "_") {
        count += 1
        j += 1
      }
      guard count > 0, j + 1 < n, scalars[j] == "}", scalars[j + 1] == "'" else { return nil }
      return j + 2
    }
    if esc == "u", escIdx + 5 < n,
      isHexScalar(scalars[escIdx + 1]), isHexScalar(scalars[escIdx + 2]),
      isHexScalar(scalars[escIdx + 3]), isHexScalar(scalars[escIdx + 4]),
      scalars[escIdx + 5] == "'" {
      return escIdx + 6
    }
    // Generic single-character escape `\.` (other than newline)
    if esc != "\n", escIdx + 1 < n, scalars[escIdx + 1] == "'" {
      return escIdx + 2
    }
    return nil
  }

  /// Tokenize Dafny source, dropping comments and collapsing string/char literals.
  static func lex(_ text: String) -> [DafnyToken] {
    let scalars = Array(text.unicodeScalars)
    let n = scalars.count
    var tokens: [DafnyToken] = []
    var line = 0
    var i = 0

    func advance(to target: Int) {
      let limit = min(target, n)
      while i < limit {
        if scalars[i] == "\n" { line += 1 }
        i += 1
      }
    }

    while i < n {
      let ch = scalars[i]
      let next: UnicodeScalar? = (i + 1 < n) ? scalars[i + 1] : nil

      if isWhitespaceScalar(ch) {
        advance(to: i + 1)
        continue
      }
      // Line comment `// ...` up to `\n`
      if ch == "/", next == "/" {
        var j = i + 2
        while j < n && scalars[j] != "\n" { j += 1 }
        advance(to: j)
        continue
      }
      // Nested block comment `/* ... */`
      if ch == "/", next == "*" {
        var depth = 0
        var j = i
        while j < n {
          if scalars[j] == "/", j + 1 < n, scalars[j + 1] == "*" {
            depth += 1
            j += 2
          } else if scalars[j] == "*", j + 1 < n, scalars[j + 1] == "/" {
            depth -= 1
            j += 2
            if depth == 0 { break }
          } else {
            j += 1
          }
        }
        advance(to: j)
        continue
      }

      let startLine = line

      // Verbatim string `@"..."` with `""` escapes
      if ch == "@", next == "\"" {
        var j = i + 2
        while j < n {
          if scalars[j] == "\"", j + 1 < n, scalars[j + 1] == "\"" {
            j += 2
          } else if scalars[j] == "\"" {
            j += 1
            break
          } else {
            j += 1
          }
        }
        tokens.append(DafnyToken(text: "\"\"", line: startLine))
        advance(to: j)
        continue
      }

      // Regular string `"..."`
      if ch == "\"" {
        var j = i + 1
        while j < n && scalars[j] != "\"" && scalars[j] != "\n" {
          if scalars[j] == "\\", j + 1 < n, scalars[j + 1] != "\n" {
            j += 2
          } else {
            j += 1
          }
        }
        if j < n && scalars[j] == "\"" { j += 1 }
        tokens.append(DafnyToken(text: "\"\"", line: startLine))
        advance(to: j)
        continue
      }

      // Character literal `'...'`
      if ch == "'", let endIdx = matchCharLiteral(scalars, at: i) {
        tokens.append(DafnyToken(text: "''", line: startLine))
        advance(to: endIdx)
        continue
      }

      // Identifier or keyword (including Dafny `'` and `?` identifier chars)
      if isWordScalar(ch) {
        var j = i + 1
        while j < n && isWordScalar(scalars[j]) { j += 1 }
        let word = String(String.UnicodeScalarView(scalars[i..<j]))
        tokens.append(DafnyToken(text: word, line: startLine))
        advance(to: j)
        continue
      }

      // Attribute opener `{:`
      if ch == "{", next == ":" {
        tokens.append(DafnyToken(text: "{:", line: startLine))
        advance(to: i + 2)
        continue
      }

      // Multi-character operators
      var matchedOp: String?
      for op in multiCharOperators {
        let opScalars = Array(op.unicodeScalars)
        if i + opScalars.count <= n {
          var same = true
          for offset in 0..<opScalars.count {
            if scalars[i + offset] != opScalars[offset] { same = false; break }
          }
          if same { matchedOp = op; break }
        }
      }
      if let op = matchedOp {
        tokens.append(DafnyToken(text: op, line: startLine))
        advance(to: i + op.unicodeScalars.count)
        continue
      }

      tokens.append(DafnyToken(text: String(ch), line: startLine))
      advance(to: i + 1)
    }

    return tokens
  }

  /// Map each proof line to the generated line index it matches, or -1 if added.
  /// Returns nil when the generated lines do not all appear in order.
  static func matchGeneratedLines(genLines: [String], proofLines: [String]) -> [Int]? {
    var matched: [Int] = []
    matched.reserveCapacity(proofLines.count)
    var g = 0
    for line in proofLines {
      if g < genLines.count && line == genLines[g] {
        matched.append(g)
        g += 1
      } else {
        matched.append(-1)
      }
    }
    return g == genLines.count ? matched : nil
  }

  private static func tokensByLine(_ tokens: [DafnyToken], lineCount: Int) -> [String] {
    var lines = Array(repeating: [String](), count: lineCount)
    for t in tokens where t.line >= 0 && t.line < lineCount {
      lines[t.line].append(t.text)
    }
    return lines.map { $0.joined(separator: "\u{0000}") }
  }

  private static func findMatchingBrace(_ tokens: [DafnyToken], from openIdx: Int) -> Int? {
    var depth = 0
    for i in openIdx..<tokens.count {
      let text = tokens[i].text
      if text == "{" || text == "{:" { depth += 1 }
      else if text == "}" {
        depth -= 1
        if depth == 0 { return i }
      }
    }
    return nil
  }

  private static func trustsFact(_ tokens: [DafnyToken], at k: Int) -> (reason: String, end: Int)? {
    let t = tokens[k].text
    let following = (k + 1 < tokens.count) ? tokens[k + 1].text : nil
    let prev = (k > 0) ? tokens[k - 1].text : nil

    if t == "assume", prev != "." {
      return ("assume statements are not allowed in proof additions; prove the fact instead", k)
    }
    if t == "expect", prev != "." {
      return ("expect statements are not allowed in proof additions; prove the fact instead", k)
    }
    if t == "decreases", prev != ".", following == "*" {
      return ("`decreases *` is not allowed in proof additions; provide a termination metric instead", k + 1)
    }
    if t == "{:", following == "axiom" {
      return ("{:axiom} attributes are not allowed in proof additions; give the declaration a proof or body", k + 1)
    }
    if t == "@", following == "Axiom" {
      return ("@Axiom attributes are not allowed in proof additions; give the declaration a proof or body", k + 1)
    }
    if t == "{:", following == "verify" {
      let isVerifyTrue = (k + 3 < tokens.count && tokens[k + 2].text == "true" && tokens[k + 3].text == "}")
      if !isVerifyTrue {
        let close = findMatchingBrace(tokens, from: k) ?? (k + 1)
        return ("{:verify ...} attributes that disable verification are not allowed in proof additions", close)
      }
    }
    if t == "{:", following == "only" {
      return ("{:only} attributes are not allowed in proof additions; they skip verification of other declarations", k + 1)
    }
    if t == "@", following == "VerifyOnly" {
      return ("@VerifyOnly attributes are not allowed in proof additions; they skip verification of other declarations", k + 1)
    }
    if t == "{:", following == "extern" {
      return ("{:extern} attributes are not allowed in proof additions; declare externs in Swift with //@ extern", k + 1)
    }
    if t == "{:", following == "termination" {
      let isTermTrue = (k + 3 < tokens.count && tokens[k + 2].text == "true" && tokens[k + 3].text == "}")
      if !isTermTrue {
        let close = findMatchingBrace(tokens, from: k) ?? (k + 1)
        return ("{:termination ...} attributes that disable termination checks are not allowed in proof additions", close)
      }
    }
    if t == "include", prev != ".", following == "\"\"" {
      return ("include directives are not allowed in proof additions or proofFiles; list proof files in lemmaswift.toml", k + 1)
    }
    return nil
  }

  private static func isDeclModifierAt(_ tokens: [DafnyToken], at k: Int) -> Bool {
    var i = k
    while i < tokens.count && declModifiers.contains(tokens[i].text) { i += 1 }
    if i == k || i >= tokens.count { return false }
    let next = tokens[i].text
    return callableKeywords.contains(next) || nonCallableDecls.contains(next) || next == "var"
  }

  private static func isHeaderExprBrace(_ tokens: [DafnyToken], openIdx: Int, inSpecClause: Bool) -> Bool {
    if let closeIdx = findMatchingBrace(tokens, from: openIdx), closeIdx + 1 < tokens.count {
      if headerContinuationAfterBrace.contains(tokens[closeIdx + 1].text) { return true }
    }
    if inSpecClause, openIdx > 0, exprBeforeBrace.contains(tokens[openIdx - 1].text) {
      return true
    }
    return false
  }

  private static func callableKind(for keyword: String) -> CallableKind? {
    switch keyword {
    case "method", "constructor": return .method
    case "lemma": return .lemma
    case "function", "predicate": return .function
    default: return nil
    }
  }

  private static func containsNonNewlineBreak(_ line: String) -> Bool {
    line.unicodeScalars.contains { $0.value == 0x0D || $0.value == 0x2028 || $0.value == 0x2029 }
  }

  private static func isIdentifierToken(_ text: String) -> Bool {
    guard let first = text.unicodeScalars.first else { return false }
    if first.value >= 0x30 && first.value <= 0x39 { return false }
    return isWordScalar(first)
  }

  private struct AddedRun {
    let startBrace: Int
    let startParen: Int
    let startBracket: Int
    let startLine: Int
    let sawGenExprBefore: Bool
    var dipped: Bool = false
    var firstTokenText: String
    var lastTokenText: String
  }

  private static func checkStructure(
    tokens: [DafnyToken],
    added: [Bool],
    generatedIdentifiers: Set<String>,
    report: (Int, String) -> Void
  ) {
    var parenDepth = 0
    var bracketDepth = 0
    var braceStack: [BraceKind] = []

    var pendingContainer = false
    var pendingByMethodGen = false
    var pendingByMethodAdded = false
    var inGenHeader = false
    var inAddedHeader = false
    var headerSawCallable = false
    var headerCallableKind: CallableKind? = nil
    var headerHasName = false
    var inSpecClause = false
    var inAddedClause = false
    var declContainerDepth = 0
    var addedCallableLine: Int? = nil
    var reportedExtendLines = Set<Int>()

    // Body integrity tracking for generated callable bodies.
    var activeAddedRun: AddedRun? = nil
    var genFuncBodySawGenToken: [Bool] = []
    var stmtHasVarOrConst = false
    var atStmtStart = true
    var collectingVarDeclNames = false
    var varDeclAtGenBlockLevel = false
    var varDeclTypeAngleDepth = 0
    var currentStmtFirstToken: String? = nil
    var reportedRunImbalanceLines = Set<Int>()

    func enclosingGenBody() -> BraceKind? {
      for kind in braceStack.reversed() {
        if kind == .addedBody { return nil }
        if kind.isGenBody { return kind }
      }
      return nil
    }

    func resetHeader(endedWithBody: Bool) {
      if !endedWithBody, let line = addedCallableLine {
        report(line, "authored declarations must provide a body; bodyless declarations act as unproved axioms")
      }
      inGenHeader = false
      inAddedHeader = false
      headerSawCallable = false
      headerCallableKind = nil
      headerHasName = false
      inSpecClause = false
      inAddedClause = false
      addedCallableLine = nil
    }

    func finishAddedRunBeforeGeneratedToken(_ nextGeneratedText: String) {
      guard let run = activeAddedRun else { return }
      activeAddedRun = nil
      let unbalanced = run.dipped
        || braceStack.count != run.startBrace
        || parenDepth != run.startParen
        || bracketDepth != run.startBracket
      if unbalanced && !reportedRunImbalanceLines.contains(run.startLine) {
        reportedRunImbalanceLines.insert(run.startLine)
        report(run.startLine, "added lines inside a generated body must have balanced braces, parentheses, and brackets and may not wrap or split generated statements")
      } else if enclosingGenBody() == .genFunctionBody {
        if run.sawGenExprBefore {
          report(run.startLine, "added lines inside a generated function body may not appear after or modify the generated expression")
        } else if run.lastTokenText != ";" && run.lastTokenText != "}" {
          report(run.startLine, "added proof statements before a generated function body expression must be complete statements ending in `;` or `}`")
        } else if run.lastTokenText == "}",
          !["assert", "calc", "forall", "reveal", "ghost"].contains(run.firstTokenText) {
          report(run.startLine, "added lines inside a generated function body may not alter the generated expression")
        }
      } else if nextGeneratedText == "{",
        run.lastTokenText != ";", run.lastTokenText != "}",
        !["invariant", "decreases", "modifies", "reads", "ensures"].contains(currentStmtFirstToken ?? "") {
        report(run.startLine, "added lines before a generated `{` block must be complete statements or loop clauses and may not attach control flow to the generated block")
      }
      stmtHasVarOrConst = false
      atStmtStart = true
      collectingVarDeclNames = false
      varDeclAtGenBlockLevel = false
      varDeclTypeAngleDepth = 0
      currentStmtFirstToken = nil
    }

    for k in 0..<tokens.count {
      let t = tokens[k]
      let text = t.text
      let isAdded = (t.line >= 0 && t.line < added.count) ? added[t.line] : true
      let prev: String? = (k > 0) ? tokens[k - 1].text : nil

      let currentGenBody = enclosingGenBody()

      // Manage transitions between added and generated tokens inside a generated body.
      if currentGenBody != nil {
        if !isAdded {
          finishAddedRunBeforeGeneratedToken(text)
        } else if activeAddedRun == nil {
          let sawGenBefore = (currentGenBody == .genFunctionBody) ? (genFuncBodySawGenToken.last ?? false) : false
          activeAddedRun = AddedRun(
            startBrace: braceStack.count,
            startParen: parenDepth,
            startBracket: bracketDepth,
            startLine: t.line,
            sawGenExprBefore: sawGenBefore,
            firstTokenText: text,
            lastTokenText: text
          )
          stmtHasVarOrConst = false
          atStmtStart = true
          collectingVarDeclNames = false
          varDeclAtGenBlockLevel = false
          varDeclTypeAngleDepth = 0
          currentStmtFirstToken = text
        } else {
          activeAddedRun?.lastTokenText = text
          if atStmtStart && currentStmtFirstToken == nil {
            currentStmtFirstToken = text
          }
        }
      } else if activeAddedRun != nil {
        // Exited the generated body while still inside an added run (e.g., an added `}` closed the generated body!).
        let run = activeAddedRun!
        activeAddedRun = nil
        if !reportedRunImbalanceLines.contains(run.startLine) {
          reportedRunImbalanceLines.insert(run.startLine)
          report(run.startLine, "added lines inside a generated body must have balanced braces, parentheses, and brackets and may not wrap or split generated statements")
        }
      }

      if text == "{:" {
        braceStack.append(.attr)
        continue
      }

      if text == "{" {
        let inNonContainer = braceStack.contains { $0 != .container }
        if parenDepth > 0 || bracketDepth > 0 || inNonContainer {
          braceStack.append(.expr)
          if currentGenBody != nil && isAdded {
            stmtHasVarOrConst = false
            atStmtStart = true
            collectingVarDeclNames = false
            varDeclAtGenBlockLevel = false
            varDeclTypeAngleDepth = 0
            currentStmtFirstToken = nil
          }
        } else if pendingContainer {
          pendingContainer = false
          pendingByMethodGen = false
          pendingByMethodAdded = false
          resetHeader(endedWithBody: true)
          braceStack.append(.container)
        } else if pendingByMethodGen || pendingByMethodAdded {
          let isGenByMethod = pendingByMethodGen && !isAdded
          pendingByMethodGen = false
          pendingByMethodAdded = false
          resetHeader(endedWithBody: true)
          braceStack.append(isGenByMethod ? .genMethodBody : .addedBody)
        } else if (inGenHeader || inAddedHeader) && isHeaderExprBrace(tokens, openIdx: k, inSpecClause: inSpecClause) {
          if inGenHeader && isAdded && !inAddedClause && !reportedExtendLines.contains(t.line) {
            reportedExtendLines.insert(t.line)
            report(t.line, "added lines in a generated declaration header must start a new ensures, modifies, reads, or decreases clause and may not extend a generated signature or clause")
          }
          braceStack.append(.expr)
        } else {
          let kind: BraceKind
          if inGenHeader && !isAdded {
            switch headerCallableKind {
            case .method, .none: kind = .genMethodBody
            case .lemma: kind = .genLemmaBody
            case .function:
              kind = .genFunctionBody
              genFuncBodySawGenToken.append(false)
            }
          } else {
            kind = .addedBody
          }
          resetHeader(endedWithBody: true)
          braceStack.append(kind)
        }
        continue
      }

      if text == "}" {
        let popped = braceStack.popLast()
        if popped == .genFunctionBody && !genFuncBodySawGenToken.isEmpty {
          genFuncBodySawGenToken.removeLast()
        }
        if var run = activeAddedRun {
          if braceStack.count < run.startBrace {
            run.dipped = true
            activeAddedRun = run
            if popped?.isGenBody == true && !reportedRunImbalanceLines.contains(run.startLine) {
              reportedRunImbalanceLines.insert(run.startLine)
              report(run.startLine, "added lines inside a generated body must have balanced braces, parentheses, and brackets and may not wrap or split generated statements")
              activeAddedRun = nil
            }
          }
        }
        if currentGenBody != nil && isAdded {
          stmtHasVarOrConst = false
          atStmtStart = true
          collectingVarDeclNames = false
          varDeclAtGenBlockLevel = false
          varDeclTypeAngleDepth = 0
          currentStmtFirstToken = nil
        }
        continue
      }

      if currentGenBody == .genFunctionBody && !isAdded && !genFuncBodySawGenToken.isEmpty {
        genFuncBodySawGenToken[genFuncBodySawGenToken.count - 1] = true
      }

      let inNonContainer = braceStack.contains { $0 != .container }
      let atDeclLevel = parenDepth == 0 && bracketDepth == 0 && !inNonContainer

      if text == "(" {
        if inGenHeader && isAdded && !inAddedClause && !reportedExtendLines.contains(t.line) {
          reportedExtendLines.insert(t.line)
          report(t.line, "added lines in a generated declaration header must start a new ensures, modifies, reads, or decreases clause and may not extend a generated signature or clause")
        }
        parenDepth += 1
        continue
      }
      if text == ")" {
        if parenDepth > 0 { parenDepth -= 1 }
        if var run = activeAddedRun, parenDepth < run.startParen {
          run.dipped = true
          activeAddedRun = run
        }
        if inGenHeader && isAdded && !inAddedClause && !reportedExtendLines.contains(t.line) {
          reportedExtendLines.insert(t.line)
          report(t.line, "added lines in a generated declaration header must start a new ensures, modifies, reads, or decreases clause and may not extend a generated signature or clause")
        }
        continue
      }
      if text == "[" {
        if inGenHeader && isAdded && !inAddedClause && !reportedExtendLines.contains(t.line) {
          reportedExtendLines.insert(t.line)
          report(t.line, "added lines in a generated declaration header must start a new ensures, modifies, reads, or decreases clause and may not extend a generated signature or clause")
        }
        bracketDepth += 1
        continue
      }
      if text == "]" {
        if bracketDepth > 0 { bracketDepth -= 1 }
        if var run = activeAddedRun, bracketDepth < run.startBracket {
          run.dipped = true
          activeAddedRun = run
        }
        if inGenHeader && isAdded && !inAddedClause && !reportedExtendLines.contains(t.line) {
          reportedExtendLines.insert(t.line)
          report(t.line, "added lines in a generated declaration header must start a new ensures, modifies, reads, or decreases clause and may not extend a generated signature or clause")
        }
        continue
      }

      // Inside a generated body: enforce exit, bare-assignment, and shadowing guards on added tokens.
      if let genBody = currentGenBody, isAdded {
        if prev != ".", bodyExitKeywords.contains(text) {
          report(t.line, "added `\(text)` statements are not allowed inside generated bodies")
        }
        if genBody == .genMethodBody && parenDepth == 0 && bracketDepth == 0 {
          if text == ";" {
            stmtHasVarOrConst = false
            atStmtStart = true
            collectingVarDeclNames = false
            varDeclAtGenBlockLevel = false
            varDeclTypeAngleDepth = 0
            currentStmtFirstToken = nil
          } else if prev != ".", (text == "var" || text == "const") {
            stmtHasVarOrConst = true
            if atStmtStart, let run = activeAddedRun, braceStack.count == run.startBrace {
              collectingVarDeclNames = true
              varDeclAtGenBlockLevel = true
              varDeclTypeAngleDepth = 0
            }
            atStmtStart = false
          } else if prev != ".", text == "ghost", atStmtStart {
            // `ghost var ...` stays at statement start for var-declaration tracking.
          } else if text == ":=" || text == ":|" {
            collectingVarDeclNames = false
            varDeclAtGenBlockLevel = false
            varDeclTypeAngleDepth = 0
            if !stmtHasVarOrConst {
              report(t.line, "added assignments to existing variables are not allowed inside generated method bodies; use `ghost var` for local proof bindings")
            }
            atStmtStart = false
          } else {
            if varDeclAtGenBlockLevel && !collectingVarDeclNames {
              if text == "<" { varDeclTypeAngleDepth += 1 }
              else if text == ">", varDeclTypeAngleDepth > 0 { varDeclTypeAngleDepth -= 1 }
              else if text == "," && varDeclTypeAngleDepth == 0 { collectingVarDeclNames = true }
            } else if collectingVarDeclNames && varDeclAtGenBlockLevel {
              if text == ":" {
                // Type annotation follows; skip until top-level `,` or `:=` / `:|` / `;`
                collectingVarDeclNames = false
                varDeclTypeAngleDepth = 0
              } else if text == "," {
                // Next variable in multi-var declaration `ghost var a, b := ...`
              } else if isIdentifierToken(text) {
                if generatedIdentifiers.contains(text) {
                  report(t.line, "added variable `\(text)` shadows a generated identifier inside a generated body; pick a fresh name")
                }
              }
            }
            atStmtStart = false
          }
        }
        continue
      }

      if atDeclLevel && prev != "." {
        // `by method {` follows a function body and is not a new method declaration.
        if text == "method" && prev == "by" {
          pendingByMethodGen = !isAdded
          pendingByMethodAdded = isAdded
          continue
        }

        if nonCallableDecls.contains(text) {
          resetHeader(endedWithBody: false)
          pendingContainer = containerKeywords.contains(text)
          pendingByMethodGen = false
          pendingByMethodAdded = false
          continue
        }

        if text == "var" && !headerSawCallable {
          resetHeader(endedWithBody: false)
          pendingContainer = false
          pendingByMethodGen = false
          pendingByMethodAdded = false
          continue
        }

        if callableKeywords.contains(text) || isDeclModifierAt(tokens, at: k) {
          pendingContainer = false
          pendingByMethodGen = false
          pendingByMethodAdded = false
          if (!inGenHeader && !inAddedHeader) || headerHasName {
            resetHeader(endedWithBody: false)
            inGenHeader = !isAdded
            inAddedHeader = isAdded
            headerSawCallable = callableKeywords.contains(text)
            if let ck = callableKind(for: text) { headerCallableKind = ck }
            if inAddedHeader && headerSawCallable { addedCallableLine = t.line }
            headerHasName = false
            inSpecClause = false
            inAddedClause = false
            declContainerDepth = braceStack.count
          } else {
            if callableKeywords.contains(text) {
              headerSawCallable = true
              if let ck = callableKind(for: text) { headerCallableKind = ck }
              if inAddedHeader && addedCallableLine == nil { addedCallableLine = t.line }
            }
            if !isAdded {
              inGenHeader = true
              inAddedHeader = false
              addedCallableLine = nil
            }
          }
          continue
        }

        if (inGenHeader || inAddedHeader) && headerSawCallable && !headerHasName {
          headerHasName = true
          if !inGenHeader { continue }
        }
      }

      if !inGenHeader { continue }

      let atHeaderClauseLevel = parenDepth == 0 && bracketDepth == 0 && braceStack.count == declContainerDepth

      if !isAdded {
        if atHeaderClauseLevel {
          if specClauseKeywords.contains(text) {
            inSpecClause = true
            inAddedClause = false
          } else if inAddedClause {
            report(t.line, "an added clause splits a generated header clause")
            inAddedClause = false
          }
        }
        continue
      }

      // Token is on an added line inside a generated declaration header.
      if atHeaderClauseLevel {
        if text == "requires" {
          report(t.line, "added requires clauses are not allowed in generated declaration headers; strengthen preconditions in Swift instead")
          inSpecClause = true
          inAddedClause = true
        } else if allowedAddedHeaderClauses.contains(text) {
          inSpecClause = true
          inAddedClause = true
        } else if !inAddedClause && !reportedExtendLines.contains(t.line) {
          reportedExtendLines.insert(t.line)
          report(t.line, "added lines in a generated declaration header must start a new ensures, modifies, reads, or decreases clause and may not extend a generated signature or clause")
        }
      } else if !inAddedClause && !reportedExtendLines.contains(t.line) {
        reportedExtendLines.insert(t.line)
        report(t.line, "added lines in a generated declaration header must start a new ensures, modifies, reads, or decreases clause and may not extend a generated signature or clause")
      }
    }

    // End-of-file cleanup checks
    if let run = activeAddedRun, !reportedRunImbalanceLines.contains(run.startLine) {
      report(run.startLine, "added lines inside a generated body must have balanced braces, parentheses, and brackets and may not wrap or split generated statements")
    }
    resetHeader(endedWithBody: false)
  }

  /// Check proof additions against `generated`, returning one diagnostic per violation.
  /// Pass `generated: ""` to validate standalone `proofFiles`.
  static func violations(generated: String, proof: String, proofName: String) -> [String] {
    let proofLines = splitLines(proof)
    let genLines = generated.isEmpty ? [] : splitLines(generated)
    guard let matched = matchGeneratedLines(genLines: genLines, proofLines: proofLines) else {
      return ["\(proofName): proof is not additions-only: generated lines were edited, deleted, or reordered"]
    }
    let added = matched.map { $0 < 0 }

    var diagnostics: [String] = []
    func report(_ line: Int, _ reason: String) {
      let text = (line >= 0 && line < proofLines.count) ? proofLines[line].trimmingCharacters(in: .whitespaces) : ""
      diagnostics.append("\(proofName):\(line + 1): \(reason): \(text)")
    }

    let tokens = lex(proof)
    for k in 0..<tokens.count {
      guard let match = trustsFact(tokens, at: k) else { continue }
      var addedLine: Int? = nil
      for j in k...min(match.end, tokens.count - 1) {
        let ln = tokens[j].line
        if ln >= 0 && ln < added.count && added[ln] {
          addedLine = ln
          break
        }
      }
      if let addedLine { report(addedLine, match.reason) }
    }

    let genTokens = lex(generated)
    var trustedGenLines = Set<String>()
    var generatedIdentifiers = Set<String>()
    for k in 0..<genTokens.count {
      let tok = genTokens[k]
      if isIdentifierToken(tok.text) { generatedIdentifiers.insert(tok.text) }
      if trustsFact(genTokens, at: k) != nil, tok.line >= 0 && tok.line < genLines.count {
        trustedGenLines.insert(genLines[tok.line])
      }
    }

    checkStructure(
      tokens: tokens,
      added: added,
      generatedIdentifiers: generatedIdentifiers,
      report: report
    )

    let proofLineTokens = tokensByLine(tokens, lineCount: proofLines.count)
    let genLineTokens = tokensByLine(genTokens, lineCount: genLines.count)

    for (line, text) in proofLines.enumerated() {
      let g = matched[line]
      if g >= 0 {
        if proofLineTokens[line] != genLineTokens[g] {
          report(line, "added text changes how this generated line is read (for example, by placing it inside a comment or string)")
        }
        continue
      }
      if containsNonNewlineBreak(text) {
        report(line, "added lines may only use `\\n` line breaks; Dafny ends a `//` comment at `\\r`")
      }
      if trustedGenLines.contains(text) {
        report(line, "added lines may not repeat a generated assume, axiom, or verification-bypass line; keep the generated line in place")
      }
    }

    return diagnostics
  }

  static func validate(generated: String, proof: String, proofName: String) throws {
    let found = violations(generated: generated, proof: proof, proofName: proofName)
    guard found.isEmpty else {
      throw TranslationError("Disallowed proof additions in \(proofName):\n" + found.joined(separator: "\n"))
    }
  }
}
