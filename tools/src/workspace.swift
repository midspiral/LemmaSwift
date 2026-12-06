import Foundation
import CryptoKit

extension WorkspaceConfiguration {
  func sourceURLs(for module: ModuleConfiguration, compiling: Bool = false) throws -> [URL] {
    let root = absolute(module.sourceRoot).resolvingSymlinksInPath()
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
      throw TranslationError("Source root does not exist: \(root.path)")
    }
    var found = Set<URL>()
    for entry in (compiling ? module.compilationSources ?? module.sources : module.sources) ?? ["."] {
      let selected = root.appendingPathComponent(entry).standardizedFileURL.resolvingSymlinksInPath()
      guard selected.path == root.path || selected.path.hasPrefix(root.path + "/") else {
        throw TranslationError("Selected source escapes sourceRoot: \(entry)")
      }
      guard FileManager.default.fileExists(atPath: selected.path, isDirectory: &isDirectory) else {
        throw TranslationError("Selected source does not exist: \(entry)")
      }
      if !isDirectory.boolValue {
        guard selected.pathExtension == "swift" else { throw TranslationError("Selected source is not Swift: \(entry)") }
        found.insert(selected)
        continue
      }
      var enumerationError: Error?
      guard let enumerator = FileManager.default.enumerator(at: selected,
        includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
        options: [.skipsHiddenFiles, .skipsPackageDescendants],
        errorHandler: { _, error in enumerationError = error; return false }) else {
        throw TranslationError("Cannot enumerate source directory: \(selected.path)")
      }
      for case let file as URL in enumerator where file.pathExtension == "swift" {
        let resolved = file.resolvingSymlinksInPath()
        guard resolved.path.hasPrefix(root.path + "/"), try resolved.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
          throw TranslationError("Swift source is not a regular file inside sourceRoot: \(file.path)")
        }
        found.insert(resolved)
      }
      if let enumerationError { throw enumerationError }
    }
    guard !found.isEmpty else { throw TranslationError("Configured module '\(module.name)' contains no Swift source") }
    return found.sorted { $0.path < $1.path }
  }

  func stubModuleSpecs(for module: ModuleConfiguration) throws -> [(name: String, relativePath: String, url: URL)] {
    guard let entries = module.stubModules, !entries.isEmpty else { return [] }
    let root = absolute(module.sourceRoot).resolvingSymlinksInPath()
    return try entries.map { entry in
      let parsed = try parseStubModuleSpec(entry, ownerModule: module.name)
      let url = root.appendingPathComponent(parsed.path).standardizedFileURL.resolvingSymlinksInPath()
      guard url.path.hasPrefix(root.path + "/") else {
        throw TranslationError("Stub module escapes sourceRoot: \(entry)")
      }
      var isDirectory: ObjCBool = false
      guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else {
        throw TranslationError("Stub module source does not exist: \(parsed.path)")
      }
      return (parsed.name, parsed.path, url)
    }
  }

  func compilerContext(for module: ModuleConfiguration) -> SwiftCompilationContext {
    SwiftCompilationContext(arguments: module.compilerArguments ?? [], workingDirectory: base.path)
  }

  // Search paths can change which module wins an import. Track their contents,
  // not just the path spelling. Additional transitive/generated inputs belong in
  // dependencies; caches and compiler outputs are not compilation inputs.
  func dependencyURLs(for module: ModuleConfiguration, arguments: [String]) -> [URL] {
    var paths = module.dependencies ?? []
    let pathFlags = ["-I", "-F", "-Fsystem", "-import-objc-header", "-vfsoverlay", "-isystem", "-iquote", "-ivfsoverlay"]
    var sdkPath: String?
    for index in arguments.indices {
      let argument = arguments[index]
      if argument == "-sdk", index + 1 < arguments.count,
        index == 0 || arguments[index - 1] != "-Xcc" { sdkPath = arguments[index + 1] }
      if pathFlags.contains(argument), index + 1 < arguments.count {
        let next = arguments[index + 1] == "-Xcc" ? index + 2 : index + 1
        if next < arguments.count { paths.append(arguments[next]) }
      } else if let flag = ["-I", "-F", "-fmodule-map-file=", "-fmodule-file="].first(where: {
        argument.hasPrefix($0) && argument.count > $0.count
      }) {
        var path = String(argument.dropFirst(flag.count))
        if flag == "-fmodule-file=", let separator = path.firstIndex(of: "=") {
          path = String(path[path.index(after: separator)...])
        }
        paths.append(path)
      }
    }
    if let sdkPath {
      let sdk = absolute(sdkPath)
      for name in ["SDKSettings.json", "SDKSettings.plist"] {
        let file = sdk.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: file.path) { paths.append(file.path) }
      }
    }
    // Keep the configured alias. Re-resolve it during preflight so a retargeted
    // symlink cannot silently change the compiler's inputs after planning.
    return Set(paths.map { absolute($0) }).sorted { $0.path < $1.path }
  }
}


// Three-way regeneration: authored lines are insertions over a recorded baseline.
// A changed or ambiguous anchor is a conflict, never permission to drop a proof.
enum ProofMerge {
  static func lines(_ text: String) -> [String] {
    var value = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    if value.hasSuffix("\n") { value.removeLast() }
    return value.components(separatedBy: "\n")
  }

  static func stripDafnyLine(_ line: String) -> String {
    var out = ""
    var inString = false
    var inChar = false
    var escaped = false
    let chars = Array(line)
    var i = 0
    while i < chars.count {
      let c = chars[i]
      if inString {
        if escaped { escaped = false }
        else if c == "\\" { escaped = true }
        else if c == "\"" { inString = false }
      } else if inChar {
        if escaped { escaped = false }
        else if c == "\\" { escaped = true }
        else if c == "'" { inChar = false }
      } else {
        if c == "\"" { inString = true; out.append(" ") }
        else if c == "'" { inChar = true; out.append(" ") }
        else if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" { break }
        else { out.append(c) }
      }
      i += 1
    }
    return out
  }

  static func stripDafnyCommentsAndStrings(_ text: String) -> String {
    var out = ""
    var inString = false
    var inChar = false
    var escaped = false
    var blockDepth = 0
    let chars = Array(text)
    var i = 0
    while i < chars.count {
      let c = chars[i]
      if blockDepth > 0 {
        if c == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
          blockDepth += 1; i += 2; continue
        }
        if c == "*" && i + 1 < chars.count && chars[i + 1] == "/" {
          blockDepth -= 1; out.append(" "); i += 2; continue
        }
        if c == "\n" { out.append("\n") }
        i += 1; continue
      }
      if inString {
        if escaped { escaped = false }
        else if c == "\\" { escaped = true }
        else if c == "\"" { inString = false }
        i += 1; continue
      }
      if inChar {
        if escaped { escaped = false }
        else if c == "\\" { escaped = true }
        else if c == "'" { inChar = false }
        i += 1; continue
      }
      if c == "/" && i + 1 < chars.count && chars[i + 1] == "*" {
        blockDepth += 1; i += 2; continue
      }
      if c == "/" && i + 1 < chars.count && chars[i + 1] == "/" {
        while i < chars.count && chars[i] != "\n" { i += 1 }
        continue
      }
      if c == "\"" { inString = true; out.append(" "); i += 1; continue }
      if c == "'" { inChar = true; out.append(" "); i += 1; continue }
      out.append(c)
      i += 1
    }
    return out
  }

  private static func isIdentChar(_ c: Character) -> Bool {
    c.isASCII && (c.isLetter || c.isNumber || c == "_")
  }

  private static func containsWord(_ word: String, in text: String) -> Bool {
    var search = text.startIndex
    while let range = text.range(of: word, range: search..<text.endIndex) {
      let beforeOK = range.lowerBound == text.startIndex || !isIdentChar(text[text.index(before: range.lowerBound)])
      let afterOK = range.upperBound == text.endIndex || !isIdentChar(text[range.upperBound])
      if beforeOK && afterOK { return true }
      search = range.upperBound
    }
    return false
  }

  private static func forbiddenAttribute(in text: String) -> String? {
    let forbidden = ["axiom", "verify", "extern", "only"]
    let chars = Array(text)
    var i = 0
    while i < chars.count {
      if chars[i] == "{" {
        var j = i + 1
        while j < chars.count && chars[j].isWhitespace { j += 1 }
        if j < chars.count && chars[j] == ":" {
          j += 1
          while j < chars.count && chars[j].isWhitespace { j += 1 }
          let start = j
          while j < chars.count && isIdentChar(chars[j]) { j += 1 }
          let name = String(chars[start..<j])
          if forbidden.contains(name) { return ":\(name)" }
        }
      }
      i += 1
    }
    return nil
  }

  private static func containsWitnessStar(in text: String) -> Bool {
    var search = text.startIndex
    while let range = text.range(of: "witness", range: search..<text.endIndex) {
      let beforeOK = range.lowerBound == text.startIndex || !isIdentChar(text[text.index(before: range.lowerBound)])
      let afterOK = range.upperBound == text.endIndex || !isIdentChar(text[range.upperBound])
      if beforeOK && afterOK {
        var idx = range.upperBound
        while idx < text.endIndex && text[idx].isWhitespace { idx = text.index(after: idx) }
        if idx < text.endIndex && text[idx] == "*" { return true }
      }
      search = range.upperBound
    }
    return false
  }

  private static func braceDelta(_ strippedLine: String) -> Int {
    var delta = 0
    for c in strippedLine {
      if c == "{" { delta += 1 }
      else if c == "}" { delta -= 1 }
    }
    return delta
  }

  private static func containsBareAssignment(_ strippedLine: String) -> Bool {
    guard strippedLine.contains(":=") else { return false }
    let segments = strippedLine.split(whereSeparator: { $0 == ";" || $0 == "{" || $0 == "}" })
    let allowedPrefixes = [
      "var ", "ghost ", "assert ", "ensures ", "invariant ", "requires ", "decreases ",
      "forall ", "exists ", "if ", "else ", "while ", "calc ", "case ", "match ",
    ]
    for rawSeg in segments {
      let seg = String(rawSeg)
      guard let assignRange = seg.range(of: ":=") else { continue }
      let lhs = seg[..<assignRange.lowerBound].trimmingCharacters(in: .whitespaces)
      if lhs.isEmpty { continue }
      if allowedPrefixes.contains(where: { lhs.hasPrefix($0) }) { continue }
      if lhs.contains("(") || lhs.contains("var ") { continue }
      // Distinguish sequence/map update expression `s[i := v]` (unclosed `[` before `:=`)
      // from array/variable assignment `res0 := v` or `a[i] := v`.
      let openBrackets = lhs.filter { $0 == "[" }.count
      let closeBrackets = lhs.filter { $0 == "]" }.count
      if openBrackets != closeBrackets { continue }
      if lhs.first.map(isIdentChar) == true { return true }
    }
    return false
  }

  static func validateStandaloneProofFile(_ text: String, path: String) throws {
    let code = stripDafnyCommentsAndStrings(text)
    if containsWord("include", in: code) {
      throw TranslationError("Standalone proof file '\(path)' cannot use 'include' directives")
    }
    if containsWord("assume", in: code) {
      throw TranslationError("Standalone proof file '\(path)' cannot use 'assume' statements")
    }
    if let attr = forbiddenAttribute(in: code) {
      throw TranslationError("Standalone proof file '\(path)' cannot use '{\(attr)}' attributes")
    }
    if containsWitnessStar(in: code) {
      throw TranslationError("Standalone proof file '\(path)' cannot use 'witness *'")
    }
  }

  static func additions(generated: String, proof: String) throws -> [[String]] {
    let baseline = lines(generated)
    var baselineDepths: [Int] = []
    baselineDepths.reserveCapacity(baseline.count)
    var depth = 0
    for line in baseline {
      baselineDepths.append(depth)
      depth += braceDelta(stripDafnyLine(line))
    }
    var blocks = Array(repeating: [String](), count: baseline.count + 1)
    var index = 0
    var currentDepth = 0
    for line in lines(proof) {
      if index < baseline.count, line == baseline[index], currentDepth == baselineDepths[index] {
        index += 1
      } else {
        blocks[index].append(line)
      }
      currentDepth += braceDelta(stripDafnyLine(line))
    }
    guard index == baseline.count else {
      throw TranslationError("Proof is not additions-only: generated lines were edited, deleted, reordered, or wrapped in an authored block")
    }
    guard !blocks.joined().contains(where: { $0.contains("/*") || $0.contains("*/") }) else {
      throw TranslationError("Proof additions cannot use block comments that may hide generated obligations")
    }
    let headerPrefixes = ["method ", "function ", "predicate ", "lemma ", "ghost ", "requires ", "ensures ", "decreases ", "reads ", "modifies "]
    let topDeclPrefixes = ["method ", "function ", "predicate ", "lemma ", "ghost ", "datatype ", "codatatype ", "type ", "newtype ", "const ", "trait ", "class ", "module ", "import ", "export "]
    for (gap, block) in blocks.enumerated() where !block.isEmpty {
      let strippedLines = block.map(stripDafnyLine)
      var blockDepth = 0
      for s in strippedLines {
        blockDepth += braceDelta(s)
        guard blockDepth >= 0 else {
          throw TranslationError("Proof additions near generated line \(gap + 1) have unbalanced braces")
        }
      }
      guard blockDepth == 0 else {
        throw TranslationError("Proof additions near generated line \(gap + 1) have unbalanced braces")
      }
      let joined = strippedLines.joined(separator: "\n")
      if containsWord("include", in: joined) {
        throw TranslationError("Proof additions cannot use 'include' directives")
      }
      if containsWord("assume", in: joined) {
        throw TranslationError("Proof additions cannot use 'assume' statements")
      }
      if let attr = forbiddenAttribute(in: joined) {
        throw TranslationError("Proof additions cannot use '{\(attr)}' attributes")
      }
      if containsWitnessStar(in: joined) {
        throw TranslationError("Proof additions cannot use 'witness *'")
      }
      let inGeneratedBody = gap < baseline.count && baselineDepths[gap] > 0
      if !inGeneratedBody && gap > 0 {
        var inGeneratedHeader = false
        for k in stride(from: gap - 1, through: 0, by: -1) {
          let trimmed = stripDafnyLine(baseline[k]).trimmingCharacters(in: .whitespaces)
          if trimmed.isEmpty { continue }
          if headerPrefixes.contains(where: { trimmed.hasPrefix($0) }) && !trimmed.contains("{") && !trimmed.contains("}") {
            inGeneratedHeader = true
          }
          break
        }
        if inGeneratedHeader {
          var headerPortion: [String] = []
          for s in strippedLines {
            let trimmed = s.trimmingCharacters(in: .whitespaces)
            if trimmed.contains("{") || topDeclPrefixes.contains(where: { trimmed.hasPrefix($0) }) { break }
            headerPortion.append(s)
          }
          let headerCode = headerPortion.joined(separator: "\n")
          if containsWord("requires", in: headerCode) || containsWord("reads", in: headerCode) || containsWord("modifies", in: headerCode) {
            throw TranslationError("Proof additions cannot inject 'requires', 'reads', or 'modifies' into generated declarations")
          }
        }
      }
      if inGeneratedBody {
        var isGeneratedMethod = false
        var declStart = 0
        for k in stride(from: gap - 1, through: 0, by: -1) {
          if baselineDepths[k] == 0 {
            let trimmed = baseline[k].trimmingCharacters(in: .whitespaces)
            if ["method ", "lemma ", "function ", "predicate ", "ghost "].contains(where: { trimmed.hasPrefix($0) }) {
              declStart = k
              isGeneratedMethod = trimmed.hasPrefix("method ")
              break
            }
          }
        }
        if !isGeneratedMethod {
          for k in declStart..<gap {
            if stripDafnyLine(baseline[k]).contains("by method") {
              isGeneratedMethod = true
              break
            }
          }
        }
        if isGeneratedMethod {
          if containsWord("return", in: joined) || containsWord("break", in: joined) || containsWord("continue", in: joined) {
            throw TranslationError("Proof additions inside generated method bodies cannot alter control flow with return/break/continue")
          }
          for s in strippedLines where containsBareAssignment(s) {
            throw TranslationError("Proof additions inside generated method bodies cannot reassign variables")
          }
        }
      }
    }
    return blocks
  }

  static func merge(generated old: String, proof: String, replacing new: String) throws -> String {
    let blocks = try additions(generated: old, proof: proof)
    if old == new { return proof }
    let oldLines = lines(old), newLines = lines(new)
    let mapping = matches(old: oldLines, new: newLines)
    var insertions = Array(repeating: [String](), count: newLines.count + 1)
    for (gap, block) in blocks.enumerated() where !block.isEmpty {
      let target: Int
      if gap == 0 { target = 0 }
      else if gap == oldLines.count { target = newLines.count }
      else if let before = mapping[gap - 1], specific(oldLines[gap - 1]),
        unique(oldLines[gap - 1], in: oldLines), unique(newLines[before], in: newLines) {
        target = before + 1
      } else if let after = mapping[gap], specific(oldLines[gap]),
        unique(oldLines[gap], in: oldLines), unique(newLines[after], in: newLines) {
        target = after
      } else if let slot = emptyBody(gap: gap, old: oldLines, new: newLines) {
        target = slot
      } else if let slot = bodylessSlotAnchor(gap: gap, old: oldLines, new: newLines) {
        target = slot
      } else {
        throw TranslationError("Proof merge conflict near generated line \(gap + 1): manual additions need an explicit port")
      }
      insertions[target].append(contentsOf: block)
    }
    var result: [String] = []
    for gap in 0...newLines.count {
      result += insertions[gap]
      if gap < newLines.count { result.append(newLines[gap]) }
    }
    return result.joined(separator: "\n") + "\n"
  }

  private static func matches(old: [String], new: [String]) -> [Int: Int] {
    var removed = Set<Int>(), inserted = Set<Int>()
    for change in new.difference(from: old) {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, _, _): inserted.insert(offset)
      }
    }
    var result: [Int: Int] = [:]
    var before = 0, after = 0
    while before < old.count && after < new.count {
      if removed.contains(before) { before += 1 }
      else if inserted.contains(after) { after += 1 }
      else {
        if old[before] == new[after] { result[before] = after }
        before += 1
        after += 1
      }
    }
    return result
  }

  private static func specific(_ line: String) -> Bool {
    !["", "{", "}", "by method {"].contains(line.trimmingCharacters(in: .whitespaces))
  }

  private static func unique(_ line: String, in lines: [String]) -> Bool {
    lines.filter { $0 == line }.count == 1
  }

  private static func declarationKey(_ line: String) -> String? {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    let prefixes = ["function ", "lemma ", "method ", "predicate ", "least predicate ", "ghost predicate "]
    guard let prefix = prefixes.first(where: { trimmed.hasPrefix($0) }) else { return nil }
    var remainder = trimmed.dropFirst(prefix.count)
    while remainder.hasPrefix("{:") {
      guard let close = remainder.firstIndex(of: "}") else { return nil }
      remainder = remainder[remainder.index(after: close)...].drop(while: \.isWhitespace)
    }
    let name = remainder.prefix { $0.isLetter || $0.isNumber || $0 == "_" }
    guard !name.isEmpty else { return nil }
    return prefix + String(name)
  }

  private static func emptyBody(gap: Int, old: [String], new: [String]) -> Int? {
    guard old[gap - 1].trimmingCharacters(in: .whitespaces) == "{",
      old[gap].trimmingCharacters(in: .whitespaces) == "}", gap > 1 else { return nil }
    var start = gap - 2
    while true {
      let line = old[start].trimmingCharacters(in: .whitespaces)
      if declarationKey(line) != nil { break }
      if start == 0 || line.isEmpty || line.contains("{") || line.contains("}") { return nil }
      start -= 1
    }
    let declaration = Array(old[start...gap])
    if declaration.count <= new.count {
      let positions = (0...(new.count - declaration.count)).filter {
        Array(new[$0..<($0 + declaration.count)]) == declaration
      }
      if positions.count == 1 { return positions[0] + gap - start }
    }
    // Fall back to unique declaration-name anchor when signature formatting or
    // parameter names changed across regeneration.
    guard let key = declarationKey(old[start]) else { return nil }
    let headers = new.indices.filter { declarationKey(new[$0]) == key }
    guard headers.count == 1, let header = headers.first else { return nil }
    var cursor = header + 1
    while cursor + 1 < new.count {
      let line = new[cursor].trimmingCharacters(in: .whitespaces)
      if line == "{" && new[cursor + 1].trimmingCharacters(in: .whitespaces) == "}" {
        return cursor + 1
      }
      if line.isEmpty || line.contains("{") || line.contains("}") { return nil }
      cursor += 1
    }
    return nil
  }

  // Anchor additions attached to a bodyless declaration (such as a `_pure` slot
  // with `requires` clauses whose clause text repeats on `_ensures`).
  private static func bodylessSlotAnchor(gap: Int, old: [String], new: [String]) -> Int? {
    guard gap > 0 else { return nil }
    var start = gap - 1
    while start > 0 && old[start].trimmingCharacters(in: .whitespaces).isEmpty { start -= 1 }
    while true {
      let line = old[start].trimmingCharacters(in: .whitespaces)
      if declarationKey(line) != nil { break }
      if start == 0 || line.isEmpty || line.contains("{") || line.contains("}") { return nil }
      start -= 1
    }
    guard let key = declarationKey(old[start]) else { return nil }
    let headers = new.indices.filter { declarationKey(new[$0]) == key }
    guard headers.count == 1, let header = headers.first else { return nil }
    var cursor = header + 1
    while cursor < new.count {
      let line = new[cursor].trimmingCharacters(in: .whitespaces)
      if line.isEmpty || line.contains("{") || line.contains("}") || declarationKey(line) != nil { break }
      cursor += 1
    }
    return cursor
  }
}


struct WorkspaceManifest: Codable, Equatable {
  var schemaVersion = 1
  var generator = "lemmaswift-flat-workspace-v1"
  var configurationHash: String
  var modules: [WorkspaceModuleRecord]

  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self) + Data("\n".utf8)
  }
}

struct WorkspaceModuleRecord: Codable, Equatable {
  let configuration: ModuleConfiguration
  let sourceHashes: [String: String]
  let generatedHashes: [String: String]
  let proofHashes: [String: String]
  let projectHash: String
  let compilation: WorkspaceCompilationRecord?
}

struct WorkspaceCompilationRecord: Codable, Equatable {
  let arguments: [String]
  let toolchain: String
  let dependencyHashes: [String: String]
}

func workspaceHash(_ data: Data) -> String {
  SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

// Include relative entry names as well as bytes so additions, removals, and
// renames in a dependency directory invalidate the recorded compilation input.
func workspaceDependencyHash(_ url: URL) throws -> String {
  let identity = url.resolvingSymlinksInPath().path
  let contents = try workspaceDependencyHash(url, ancestors: [])
  return workspaceHash(Data((identity + "\0" + contents).utf8))
}

private func workspaceDependencyHash(_ input: URL, ancestors: Set<String>) throws -> String {
  let url = input.resolvingSymlinksInPath()
  guard !ancestors.contains(url.path) else {
    throw TranslationError("Compilation dependency has a cyclic directory symlink: \(input.path)")
  }
  let ancestors = ancestors.union([url.path])
  var isDirectory: ObjCBool = false
  guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
    throw TranslationError("Compilation dependency does not exist: \(url.path)")
  }
  if !isDirectory.boolValue { return workspaceHash(try Data(contentsOf: url)) }
  var failure: Error?
  guard let enumerator = FileManager.default.enumerator(at: url,
    includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
    errorHandler: { _, error in failure = error; return false }) else {
    throw TranslationError("Cannot enumerate compilation dependency: \(url.path)")
  }
  var entries: [String: String] = [:]
  for case let file as URL in enumerator {
    let properties = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    if properties.isSymbolicLink == true {
      // Resolve a symlinked artifact rather than hashing only the link text.
      let contents = try workspaceDependencyHash(file, ancestors: ancestors)
      entries[String(file.path.dropFirst(url.path.count + 1))] = file.resolvingSymlinksInPath().path + "\0" + contents
    } else if properties.isRegularFile == true {
      entries[String(file.path.dropFirst(url.path.count + 1))] = workspaceHash(try Data(contentsOf: file))
    }
  }
  if let failure { throw failure }
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
  return workspaceHash(try encoder.encode(entries))
}

func workspaceRead(_ url: URL) throws -> Data? {
  guard FileManager.default.fileExists(atPath: url.path) else { return nil }
  return try Data(contentsOf: url)
}

struct WorkspaceWrite {
  let url: URL
  let old: Data?
  let data: Data

  var changed: Bool { old != data }
  func unchangedSincePlanning() throws -> Bool { try workspaceRead(url) == old }
}

// The manifest is the final write. A filesystem failure before it leaves the
// workspace detectably stale. Preflight prevents concurrent edits being lost.
func commitWorkspace(_ writes: [WorkspaceWrite], sourceSnapshots: [URL: Data], dependencySnapshots: [URL: String] = [:]) throws {
  try validateDependencies(dependencySnapshots)
  for (url, original) in sourceSnapshots where try Data(contentsOf: url) != original {
    throw TranslationError("Source or configuration changed during generation: \(url.path)")
  }
  for write in writes where try !write.unchangedSincePlanning() {
    throw TranslationError("Proof file changed during generation: \(write.url.path)")
  }
  for write in writes where write.changed {
    try FileManager.default.createDirectory(at: write.url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try write.data.write(to: write.url, options: .atomic)
  }
}

private func validateDependencies(_ snapshots: [URL: String]) throws {
  for (url, hash) in snapshots where try workspaceDependencyHash(url) != hash {
    throw TranslationError("Compilation dependency changed during generation: \(url.path)")
  }
}


struct WorkspaceModulePlan {
  let module: ModuleConfiguration
  let artifacts: [String: String]
  let project: String
  let record: WorkspaceModuleRecord
  let writes: [WorkspaceWrite]
}

struct WorkspacePlan {
  let modules: [WorkspaceModulePlan]
  let writes: [WorkspaceWrite]
  let snapshots: [URL: Data]
  let dependencySnapshots: [URL: String]
  var stalePaths: [String] { writes.filter(\.changed).map { $0.url.path } }
}

func planWorkspace(_ config: WorkspaceConfiguration, selecting selected: Set<String>? = nil) throws -> WorkspacePlan {
  let oldManifestData = try workspaceRead(config.manifestURL)
  let oldManifest = oldManifestData.flatMap { try? JSONDecoder().decode(WorkspaceManifest.self, from: $0) }
  var snapshots = [config.url: config.contents]
  var dependencySnapshots: [URL: String] = [:]
  var plans: [WorkspaceModulePlan] = []
  for module in config.modules where selected == nil || selected!.contains(module.name) {
    let root = config.absolute(module.sourceRoot).resolvingSymlinksInPath()
    let selected = Set(try config.sourceURLs(for: module))
    let files = try config.sourceURLs(for: module, compiling: true)
    guard selected.isSubset(of: Set(files)) else {
      throw TranslationError("Module '\(module.name)' compilationSources must include every selected source")
    }
    let context = try SwiftCompiler.resolvedContext(config.compilerContext(for: module))
    let arguments = try SwiftCompiler.resolvedContextArguments(context)
    let stubSpecs = try config.stubModuleSpecs(for: module)
    var dependencyURLList = config.dependencyURLs(for: module, arguments: arguments)
    for stub in stubSpecs where !dependencyURLList.contains(stub.url) { dependencyURLList.append(stub.url) }
    let dependencies = try Dictionary(uniqueKeysWithValues: dependencyURLList.map {
      ($0, try workspaceDependencyHash($0))
    })
    dependencySnapshots.merge(dependencies) { previous, _ in previous }
    let stubInputs = try stubSpecs.map { spec -> StubModuleInput in
      let bytes = try Data(contentsOf: spec.url)
      guard let text = String(data: bytes, encoding: .utf8) else {
        throw TranslationError("Stub module source must be UTF-8: \(spec.relativePath)")
      }
      snapshots[spec.url] = bytes
      return StubModuleInput(name: spec.name, path: spec.relativePath, source: text)
    }
    // The configuration directory is the meaning of this base, not its checkout
    // location. Keep actual compiler arguments and external input identities intact.
    var recordedArguments = arguments
    if let index = recordedArguments.lastIndex(of: "-working-directory") {
      recordedArguments[index + 1] = "."
    }
    let compilation = WorkspaceCompilationRecord(arguments: recordedArguments,
      toolchain: try SwiftCompiler.executable().path + "\n" + SwiftCompiler.version(),
      dependencyHashes: Dictionary(uniqueKeysWithValues: dependencies.map { ($0.key.path, $0.value) }))
    var hashes: [String: String] = [:]
    let inputs = try files.map { file -> TranslationInput in
      let bytes = try Data(contentsOf: file)
      guard let text = String(data: bytes, encoding: .utf8) else {
        throw TranslationError("Swift source must be UTF-8: \(file.path)")
      }
      snapshots[file] = bytes
      let relative = String(file.path.dropFirst(root.path.count + 1))
      hashes[relative] = workspaceHash(bytes)
      return TranslationInput(path: relative, source: text)
    }
    let rendered = try translateModule(sources: inputs, moduleName: module.name,
      integerModel: module.integerModel, textProfile: module.textProfile, context: context,
      verificationPaths: Set(selected.map { String($0.path.dropFirst(root.path.count + 1)) }),
      stubModules: stubInputs)
    guard rendered.keys.contains(where: { $0 != "__LemmaSwiftSupport.dfy" }) else {
      throw TranslationError("Module '\(module.name)' has no verified declarations")
    }
    plans.append(try planModule(module, rendered: rendered, hashes: hashes, config: config,
      oldManifestData: oldManifestData, compilation: compilation))
  }
  var records = oldManifest?.modules ?? []
  let refreshed = Set(plans.map { $0.module.name })
  records.removeAll { refreshed.contains($0.configuration.name) || !config.modules.map(\.name).contains($0.configuration.name) }
  records += plans.map(\.record)
  records.sort { $0.configuration.name < $1.configuration.name }
  let manifest = WorkspaceManifest(configurationHash: workspaceHash(config.contents), modules: records)
  var writes = plans.flatMap(\.writes)
  writes.append(WorkspaceWrite(url: config.manifestURL, old: oldManifestData, data: try manifest.encoded()))
  guard Set(writes.map { $0.url.resolvingSymlinksInPath().path }).count == writes.count else {
    throw TranslationError("Configured proof outputs collide")
  }
  try validateDependencies(dependencySnapshots)
  return WorkspacePlan(modules: plans, writes: writes, snapshots: snapshots, dependencySnapshots: dependencySnapshots)
}

private func planModule(_ module: ModuleConfiguration, rendered: [String: String], hashes: [String: String],
  config: WorkspaceConfiguration, oldManifestData: Data?, compilation: WorkspaceCompilationRecord) throws -> WorkspaceModulePlan {
  let root = config.absolute(module.proofRoot).resolvingSymlinksInPath()
  var writes: [WorkspaceWrite] = []
  var artifacts: [String: String] = [:]
  var generatedHashes: [String: String] = [:]
  var proofHashes: [String: String] = [:]
  for path in rendered.keys.sorted() {
    guard safeRelativePath(path), path.hasSuffix(".dfy") else {
      throw TranslationError("Backend produced an unsafe artifact path: \(path)")
    }
    let proofURL = root.appendingPathComponent(path)
    guard proofURL.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else {
      throw TranslationError("Proof artifact escapes its configured root: \(path)")
    }
    let generatedURL = proofURL.appendingPathExtension("gen")
    let oldGenerated = try workspaceRead(generatedURL), oldProof = try workspaceRead(proofURL)
    let generated = rendered[path]!
    guard !generated.contains("\0") else { throw TranslationError("Backend artifact contains NUL: \(path)") }
    let proof: String
    if let oldProof {
      let previous = String(decoding: oldProof, as: UTF8.self)
      if let oldGenerated {
        proof = try ProofMerge.merge(generated: String(decoding: oldGenerated, as: UTF8.self), proof: previous, replacing: generated)
      } else if path == "__LemmaSwiftSupport.dfy",
        previous == generated || legacyManagedHash(oldManifestData, module: module.name, key: "supportHash") == workspaceHash(oldProof) {
        proof = generated
      } else {
        throw TranslationError("Missing generated baseline for existing proof: \(generatedURL.path)")
      }
    } else { proof = generated }
    generatedHashes[path] = workspaceHash(Data(generated.utf8))
    proofHashes[path] = workspaceHash(Data(proof.utf8))
    artifacts[path] = proof
    writes += [WorkspaceWrite(url: generatedURL, old: oldGenerated, data: Data(generated.utf8)),
      WorkspaceWrite(url: proofURL, old: oldProof, data: Data(proof.utf8))]
  }
  for extra in module.proofFiles ?? [] {
    guard safeRelativePath(extra), extra.hasSuffix(".dfy") else {
      throw TranslationError("Module '\(module.name)' proofFiles entry must be a safe relative .dfy path: \(extra)")
    }
    guard artifacts[extra] == nil else {
      throw TranslationError("Module '\(module.name)' proofFiles collides with generated artifact: \(extra)")
    }
    let extraURL = root.appendingPathComponent(extra)
    guard extraURL.resolvingSymlinksInPath().path.hasPrefix(root.path + "/") else {
      throw TranslationError("Module '\(module.name)' proofFiles entry escapes proofRoot: \(extra)")
    }
    guard let extraData = try workspaceRead(extraURL),
      let extraText = String(data: extraData, encoding: .utf8) else {
      throw TranslationError("Module '\(module.name)' proofFiles entry not found or not UTF-8: \(extraURL.path)")
    }
    try ProofMerge.validateStandaloneProofFile(extraText, path: extra)
    artifacts[extra] = extraText
    proofHashes[extra] = workspaceHash(extraData)
  }
  let project = try workspaceProject(paths: artifacts.keys.sorted())
  let projectURL = root.appendingPathComponent("dfyconfig.toml")
  writes.append(WorkspaceWrite(url: projectURL, old: try workspaceRead(projectURL), data: Data(project.utf8)))
  let record = WorkspaceModuleRecord(configuration: module, sourceHashes: hashes, generatedHashes: generatedHashes,
    proofHashes: proofHashes, projectHash: workspaceHash(Data(project.utf8)), compilation: compilation)
  return WorkspaceModulePlan(module: module, artifacts: artifacts, project: project, record: record, writes: writes)
}

private func legacyManagedHash(_ manifest: Data?, module: String, key: String) -> String? {
  guard let manifest, let object = try? JSONSerialization.jsonObject(with: manifest) as? [String: Any],
    let records = object["modules"] as? [[String: Any]] else { return nil }
  return records.first(where: { $0["moduleName"] as? String == module })?[key] as? String
}

func workspaceProject(paths: [String]) throws -> String {
  // TOML basic strings share JSON escapes except \/; TOML also forbids raw DEL.
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.withoutEscapingSlashes]
  let encoded = String(decoding: try encoder.encode(paths), as: UTF8.self)
    .replacingOccurrences(of: "\u{007f}", with: "\\u007f")
  return "# Generated by LemmaSwift; explicit module proof inputs.\nincludes = "
    + encoded + "\n\n[options]\nallow-warnings = false\nunicode-char = true\n"
}


func verifyWorkspaceModule(_ plan: WorkspaceModulePlan, timeout: Int) throws -> String {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent("LemmaSwift-proof-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  for (path, text) in plan.artifacts {
    let destination = directory.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: destination)
  }
  let project = directory.appendingPathComponent("dfyconfig.toml")
  try Data(plan.project.utf8).write(to: project)
  let process = Process()
  let binary = ProcessInfo.processInfo.environment["LEMMASWIFT_DAFNY"]
  process.executableURL = URL(fileURLWithPath: binary ?? "/usr/bin/env")
  process.arguments = (binary == nil ? ["dafny"] : [])
    + ["verify", "--verification-time-limit", String(timeout), project.path]
  process.currentDirectoryURL = directory
  let output = Pipe()
  process.standardOutput = output
  process.standardError = output
  try process.run()
  let data = output.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  let transcript = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  guard process.terminationReason == .exit, process.terminationStatus == 0 else {
    let rewritten = annotateDafnyFailure(transcript, stagingDirectory: directory.path,
      proofRoot: plan.module.proofRoot, artifacts: plan.artifacts)
    throw TranslationError("Dafny rejected module '\(plan.module.name)':\n\(rewritten)")
  }
  return transcript
}

private func annotateDafnyFailure(_ transcript: String, stagingDirectory: String,
  proofRoot: String, artifacts: [String: String]) -> String {
  let prefix = stagingDirectory.hasSuffix("/") ? stagingDirectory : stagingDirectory + "/"
  let displayPrefix = proofRoot.hasSuffix("/") ? proofRoot : proofRoot + "/"
  var lines: [String] = []
  for rawLine in transcript.components(separatedBy: .newlines) {
    let line = rawLine.replacingOccurrences(of: prefix, with: displayPrefix)
    if let range = line.range(of: ".dfy("),
       let close = line[range.upperBound...].firstIndex(of: ")"),
       let lineNum = Int(line[range.upperBound..<close].split(separator: ",").first ?? "") {
      let filePart = String(line[..<range.upperBound].dropLast(1))
      let relPath = filePart.hasPrefix(displayPrefix) ? String(filePart.dropFirst(displayPrefix.count)) : filePart
      if let text = artifacts[relPath], let owner = enclosingSwiftFunction(in: text, atLine: lineNum) {
        lines.append("\(line) [Swift: \(owner)]")
        continue
      }
    }
    lines.append(line)
  }
  return lines.joined(separator: "\n")
}

private func enclosingSwiftFunction(in dafnyText: String, atLine targetLine: Int) -> String? {
  var current: String?
  for (index, line) in dafnyText.components(separatedBy: .newlines).enumerated() {
    if index + 1 > targetLine { break }
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    if trimmed.hasPrefix("// Swift: ") {
      current = String(trimmed.dropFirst("// Swift: ".count))
    }
  }
  return current
}


struct WorkspaceOptions {
  var configuration: URL?
  var paths: [URL] = []
  var emitOnly = false
  var timeout = 120

  init(_ arguments: [String]) throws {
    var index = 0
    while index < arguments.count {
      let argument = arguments[index]
      if argument == "--config" || argument == "--timeout" {
        guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("-") else {
          throw TranslationError("\(argument) requires a value")
        }
        let value = arguments[index + 1]
        if argument == "--config" {
          guard configuration == nil else { throw TranslationError("Duplicate --config") }
          configuration = URL(fileURLWithPath: value).standardizedFileURL
        } else {
          guard let seconds = Int(value), seconds > 0 else { throw TranslationError("--timeout must be positive seconds") }
          timeout = seconds
        }
        index += 2
      } else if argument == "--emit-only" {
        emitOnly = true
        index += 1
      } else if argument.hasPrefix("-") {
        throw TranslationError("Unsupported workspace option '\(argument)'")
      } else {
        paths.append(URL(fileURLWithPath: argument).standardizedFileURL)
        index += 1
      }
    }
  }

  func loadedConfiguration() throws -> WorkspaceConfiguration {
    let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    guard let url = configuration ?? WorkspaceConfiguration.discover(from: cwd) else {
      throw TranslationError("Workspace command requires lemmaswift.toml or --config <path>")
    }
    return try WorkspaceConfiguration(url: url)
  }

  func selection(in config: WorkspaceConfiguration) throws -> Set<String>? {
    guard !paths.isEmpty else { return nil }
    var names = Set<String>()
    for path in paths {
      guard FileManager.default.fileExists(atPath: path.path) else {
        throw TranslationError("Selected source path does not exist: \(path.path)")
      }
      let matching = config.modules.filter { module in
        let root = config.absolute(module.sourceRoot)
        return root.path == path.path || root.path.hasPrefix(path.path + "/")
      }
      if let owner = config.owner(of: path) { names.insert(owner.name) }
      names.formUnion(matching.map(\.name))
      guard config.owner(of: path) != nil || !matching.isEmpty else {
        throw TranslationError("Source path is outside configured module selections: \(path.path)")
      }
    }
    return names
  }
}

func shouldUseWorkspace(command: String, arguments: [String]) throws -> Bool {
  if ["regen", "freshness", "proof-paths"].contains(command) || arguments.contains("--config") || arguments.isEmpty { return true }
  guard !arguments.contains("--output"), let path = arguments.first, !path.hasPrefix("-") else { return false }
  let source = URL(fileURLWithPath: path).standardizedFileURL
  let directory = source.pathExtension == "swift" ? source.deletingLastPathComponent() : source
  guard let url = WorkspaceConfiguration.discover(from: directory) else { return false }
  return try WorkspaceConfiguration(url: url).owner(of: source) != nil
}


func runWorkspace(command: String, arguments: [String]) throws {
  var options = try WorkspaceOptions(arguments)
  if options.configuration == nil, let path = options.paths.first {
    let directory = path.pathExtension == "swift" ? path.deletingLastPathComponent() : path
    options.configuration = WorkspaceConfiguration.discover(from: directory)
  }
  let config = try options.loadedConfiguration()
  let selected = try options.selection(in: config)
  if command == "proof-paths" {
    var result: [[String: String]] = []
    for module in config.modules where selected == nil || selected!.contains(module.name) {
      let root = config.absolute(module.sourceRoot).resolvingSymlinksInPath()
      for file in try config.sourceURLs(for: module) {
        let relative = String(file.path.dropFirst(root.path.count + 1))
        let proof = config.absolute(module.proofRoot).appendingPathComponent(relative).deletingPathExtension().appendingPathExtension("dfy")
        result.append(["module": module.name, "source": file.path, "proof": proof.path, "generated": proof.path + ".gen"])
      }
    }
    let encoded = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: encoded, as: UTF8.self))
    return
  }
  let plan = try planWorkspace(config, selecting: selected)
  if command == "freshness" {
    guard plan.stalePaths.isEmpty else {
      throw TranslationError("Proof workspace is stale:\n" + plan.stalePaths.joined(separator: "\n"))
    }
    print("Proof workspace is fresh (fresh Swift rendering matches recorded artifacts).")
    return
  }
  var proofs: [String] = []
  if command == "check", !options.emitOnly {
    for module in plan.modules { proofs.append(try verifyWorkspaceModule(module, timeout: options.timeout)) }
  }
  try commitWorkspace(plan.writes, sourceSnapshots: plan.snapshots, dependencySnapshots: plan.dependencySnapshots)
  for module in plan.modules {
    let stubs = (module.module.stubModules ?? []).compactMap { try? parseStubModuleSpec($0, ownerModule: module.module.name).name }
    let stubSuffix = stubs.isEmpty ? "" : " (stubModules: \(stubs.joined(separator: ", ")))"
    print("\(command): \(module.module.name) [\(module.module.integerModel), \(module.module.textProfile)]\(stubSuffix)")
  }
  for proof in proofs { print(proof) }
  print("\(command): \(plan.stalePaths.count) artifact(s) updated; manifest \(config.manifestURL.path)")
}
