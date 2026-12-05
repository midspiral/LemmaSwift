import Foundation

struct ModuleConfiguration: Codable, Equatable {
  let name: String
  let sourceRoot: String
  let proofRoot: String
  let integerModel: String
  let textProfile: String
  let sources: [String]?
  let compilationSources: [String]?
  let stubModules: [String]?
  let compilerArguments: [String]?
  let dependencies: [String]?
  let proofFiles: [String]?
}

struct WorkspaceConfiguration {
  let url: URL
  let contents: Data
  let modules: [ModuleConfiguration]
  var base: URL { url.deletingLastPathComponent() }

  init(url: URL) throws {
    self.url = url.standardizedFileURL
    contents = try Data(contentsOf: url)
    guard let text = String(data: contents, encoding: .utf8) else {
      throw TranslationError("Configuration must be UTF-8")
    }
    modules = try parseWorkspaceConfiguration(text)
    let sourceRoots = modules.map { absolute($0.sourceRoot).resolvingSymlinksInPath().path }
    let proofRoots = modules.map { absolute($0.proofRoot).resolvingSymlinksInPath().path }
    guard Set(proofRoots).count == modules.count else {
      throw TranslationError("Module proof roots must be unique")
    }
    for i in modules.indices {
      for j in (i + 1)..<modules.count where sourceRoots[i] == sourceRoots[j] {
        guard let leftSources = modules[i].sources, let rightSources = modules[j].sources else {
          throw TranslationError("Modules sharing source root '\(modules[i].sourceRoot)' must specify disjoint sources")
        }
        let leftPaths = leftSources.map { absolute(modules[i].sourceRoot).appendingPathComponent($0).standardizedFileURL.resolvingSymlinksInPath().path }
        let rightPaths = rightSources.map { absolute(modules[j].sourceRoot).appendingPathComponent($0).standardizedFileURL.resolvingSymlinksInPath().path }
        for lp in leftPaths {
          for rp in rightPaths where lp == rp || lp.hasPrefix(rp + "/") || rp.hasPrefix(lp + "/") {
            throw TranslationError("Modules sharing source root '\(modules[i].sourceRoot)' have overlapping sources")
          }
        }
      }
    }
    for proof in proofRoots {
      for (index, module) in modules.enumerated() {
        let scopes: [String]
        let stubPaths = try (module.stubModules ?? []).map { try parseStubModuleSpec($0, ownerModule: module.name).path }
        if let selected = module.sources {
          let compiled = module.compilationSources ?? []
          scopes = (selected + compiled + stubPaths).map {
            absolute(module.sourceRoot).appendingPathComponent($0).standardizedFileURL.resolvingSymlinksInPath().path
          }
        } else {
          scopes = [sourceRoots[index]] + stubPaths.map {
            absolute(module.sourceRoot).appendingPathComponent($0).standardizedFileURL.resolvingSymlinksInPath().path
          }
        }
        if scopes.contains(where: { proof == $0 || proof.hasPrefix($0 + "/") || $0.hasPrefix(proof + "/") }) {
          throw TranslationError("Proof root must not overlap configured sources: \(proof)")
        }
        if let selected = module.sources, !stubPaths.isEmpty {
          let selectedAbs = selected.map { absolute(module.sourceRoot).appendingPathComponent($0).standardizedFileURL.resolvingSymlinksInPath().path }
          for sp in stubPaths {
            let stubAbs = absolute(module.sourceRoot).appendingPathComponent(sp).standardizedFileURL.resolvingSymlinksInPath().path
            if selectedAbs.contains(where: { stubAbs == $0 || stubAbs.hasPrefix($0 + "/") || $0.hasPrefix(stubAbs + "/") }) {
              throw TranslationError("Stub module '\(sp)' must not overlap selected sources in module '\(module.name)'")
            }
          }
        }
      }
    }
  }

  func absolute(_ path: String) -> URL {
    (path.hasPrefix("/") ? URL(fileURLWithPath: path) : base.appendingPathComponent(path)).standardizedFileURL
  }

  var manifestURL: URL {
    let roots = modules.map { absolute($0.proofRoot) }
    var common = roots[0]
    if roots.count == 1 { common.deleteLastPathComponent() }
    for root in roots.dropFirst() {
      while root.path != common.path && !root.path.hasPrefix(common.path + "/") && common.path != "/" {
        common.deleteLastPathComponent()
      }
    }
    if !common.path.hasPrefix(base.path + "/") { common = base }
    return common.appendingPathComponent("proof-manifest.json")
  }

  func owner(of source: URL) -> ModuleConfiguration? {
    modules.filter { module in
      let root = absolute(module.sourceRoot).path
      let path = source.standardizedFileURL.path
      guard path == root || path.hasPrefix(root + "/") else { return false }
      return module.sources?.contains(where: {
        let selected = absolute(module.sourceRoot).appendingPathComponent($0).standardizedFileURL.path
        return path == selected || path.hasPrefix(selected + "/")
      }) ?? true
    }.max { absolute($0.sourceRoot).path.count < absolute($1.sourceRoot).path.count }
  }

  static func discover(from directory: URL) -> URL? {
    var current = directory.standardizedFileURL
    while true {
      let candidate = current.appendingPathComponent("lemmaswift.toml")
      if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
      guard current.path != "/" else { return nil }
      current.deleteLastPathComponent()
    }
  }
}

func safeRelativePath(_ path: String) -> Bool {
  !path.isEmpty && !path.hasPrefix("/") && !path.contains("\\") && !path.contains("\0")
    && !path.split(separator: "/", omittingEmptySubsequences: false).contains(where: { $0 == ".." || $0.isEmpty })
}

func parseStubModuleSpec(_ entry: String, ownerModule: String) throws -> (name: String, path: String) {
  guard let colon = entry.firstIndex(of: ":") else {
    throw TranslationError("stubModules entry must have form 'ModuleName:relative/path/Stub.swift': \(entry)")
  }
  let name = String(entry[..<colon])
  let path = String(entry[entry.index(after: colon)...])
  let isIdentStart: (Character) -> Bool = { $0.isASCII && ($0.isLetter || $0 == "_") }
  let isIdentBody: (Character) -> Bool = { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
  guard let first = name.first, isIdentStart(first), name.allSatisfy(isIdentBody) else {
    throw TranslationError("Invalid stub module name '\(name)' in '\(entry)'")
  }
  let reserved: Set<String> = ["Swift", "Foundation", "Darwin", "Glibc", "Dispatch", "CoreFoundation"]
  guard !reserved.contains(name), name != ownerModule else {
    throw TranslationError("Stub module name '\(name)' cannot shadow system or current module")
  }
  guard safeRelativePath(path), path.hasSuffix(".swift") else {
    throw TranslationError("Stub module path must be a relative .swift path inside sourceRoot: \(path)")
  }
  return (name, path)
}


// Supported TOML surface: version and [[modules]], quoted values, single- and multi-line arrays.
// JSONDecoder supplies quoted-string escaping; unsupported TOML syntax fails closed.
func parseWorkspaceConfiguration(_ source: String) throws -> [ModuleConfiguration] {
  var tables: [[String: String]] = []
  var version: Int?
  var pendingArray: (key: String, buffer: String, startLine: Int)?
  let allowed = Set(["name", "sourceRoot", "proofRoot", "integerModel", "textProfile", "sources",
    "compilationSources", "stubModules", "compilerArguments", "dependencies", "proofFiles"])
  for (index, original) in source.components(separatedBy: .newlines).enumerated() {
    let line = configurationLine(original).trimmingCharacters(in: .whitespaces)
    if line.isEmpty { continue }
    if var pending = pendingArray {
      pending.buffer += " " + line
      let balance = unquotedBracketBalance(pending.buffer)
      if balance < 0 {
        throw TranslationError("Invalid array syntax for configuration key '\(pending.key)' on line \(index + 1)")
      }
      if balance == 0 {
        tables[tables.count - 1][pending.key] = stripTrailingArrayComma(pending.buffer)
        pendingArray = nil
      } else {
        pendingArray = pending
      }
      continue
    }
    if line == "[[modules]]" { tables.append([:]); continue }
    guard let equals = line.firstIndex(of: "=") else {
      throw TranslationError("Invalid configuration line \(index + 1)")
    }
    let key = String(line[..<equals].trimmingCharacters(in: .whitespaces))
    let value = String(line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces))
    if tables.isEmpty {
      guard key == "version", version == nil, let parsed = Int(value) else {
        throw TranslationError("Unknown or duplicate top-level configuration key '\(key)'")
      }
      version = parsed
    } else {
      guard allowed.contains(key), tables[tables.count - 1][key] == nil else {
        throw TranslationError("Unknown or duplicate module configuration key '\(key)'")
      }
      if value.hasPrefix("[") {
        let balance = unquotedBracketBalance(value)
        if balance < 0 {
          throw TranslationError("Invalid array syntax for configuration key '\(key)' on line \(index + 1)")
        } else if balance > 0 {
          pendingArray = (key: key, buffer: value, startLine: index + 1)
        } else {
          tables[tables.count - 1][key] = stripTrailingArrayComma(value)
        }
      } else {
        tables[tables.count - 1][key] = value
      }
    }
  }
  if let pending = pendingArray {
    throw TranslationError("Unterminated array for configuration key '\(pending.key)' starting on line \(pending.startLine)")
  }
  guard version == 1, !tables.isEmpty else {
    throw TranslationError("Configuration requires version = 1 and at least one [[modules]] table")
  }
  let modules = try tables.map { table -> ModuleConfiguration in
    func string(_ key: String, default fallback: String? = nil) throws -> String {
      guard let encoded = table[key] else {
        if let fallback { return fallback }
        throw TranslationError("Module configuration is missing '\(key)'")
      }
      guard let value = try? JSONDecoder().decode(String.self, from: Data(encoded.utf8)),
        !value.isEmpty, !value.contains("\0") else {
        throw TranslationError("Module '\(key)' must be a nonempty quoted string")
      }
      return value
    }
    let name = try string("name")
    let integer = try string("integerModel", default: "mathematical")
    let text = try string("textProfile", default: "asciiNoCR")
    guard ["mathematical", "swiftChecked"].contains(integer) else {
      throw TranslationError("Unsupported integerModel '\(integer)'")
    }
    guard ["asciiNoCR", "opaque"].contains(text) else {
      throw TranslationError("Unsupported textProfile '\(text)' (supported: asciiNoCR, opaque)")
    }
    func strings(_ key: String, insideSourceRoot: Bool = false) throws -> [String]? {
      guard let raw = table[key] else { return nil }
      guard let entries = try? JSONDecoder().decode([String].self, from: Data(raw.utf8)),
        entries.allSatisfy({ !$0.isEmpty && !$0.contains("\0") }),
        !insideSourceRoot || (!entries.isEmpty && entries.allSatisfy(safeRelativePath)) else {
        throw TranslationError("Module '\(name)' \(key) must be an array of nonempty strings"
          + (insideSourceRoot ? " with paths inside sourceRoot" : ""))
      }
      return entries
    }
    let stubModules = try strings("stubModules")
    if let stubModules {
      var seenStubs = Set<String>()
      for entry in stubModules {
        let parsed = try parseStubModuleSpec(entry, ownerModule: name)
        guard seenStubs.insert(parsed.name).inserted else {
          throw TranslationError("Module '\(name)' declares duplicate stub module '\(parsed.name)'")
        }
      }
    }
    return ModuleConfiguration(name: name, sourceRoot: try string("sourceRoot"), proofRoot: try string("proofRoot"),
      integerModel: integer, textProfile: text, sources: try strings("sources", insideSourceRoot: true),
      compilationSources: try strings("compilationSources", insideSourceRoot: true),
      stubModules: stubModules,
      compilerArguments: try strings("compilerArguments"), dependencies: try strings("dependencies"),
      proofFiles: try strings("proofFiles", insideSourceRoot: true))
  }
  guard Set(modules.map(\.name)).count == modules.count else {
    throw TranslationError("Module names must be unique")
  }
  return modules
}

private func configurationLine(_ line: String) -> String {
  var quoted = false
  var escaped = false
  for index in line.indices {
    if escaped { escaped = false }
    else if line[index] == "\\" && quoted { escaped = true }
    else if line[index] == "\"" { quoted.toggle() }
    else if line[index] == "#" && !quoted { return String(line[..<index]) }
  }
  return line
}

private func unquotedBracketBalance(_ text: String) -> Int {
  var quoted = false
  var escaped = false
  var depth = 0
  for ch in text {
    if escaped { escaped = false }
    else if ch == "\\" && quoted { escaped = true }
    else if ch == "\"" { quoted.toggle() }
    else if !quoted {
      if ch == "[" { depth += 1 }
      else if ch == "]" {
        depth -= 1
        if depth < 0 { return depth }
      }
    }
  }
  return depth
}

private func stripTrailingArrayComma(_ text: String) -> String {
  let trimmed = text.trimmingCharacters(in: .whitespaces)
  guard trimmed.hasSuffix("]") else { return trimmed }
  var inner = trimmed.dropLast().trimmingCharacters(in: .whitespaces)
  if inner.hasSuffix(",") {
    inner = inner.dropLast().trimmingCharacters(in: .whitespaces)
  }
  return String(inner) + "]"
}
